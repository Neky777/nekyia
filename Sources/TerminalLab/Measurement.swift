import AppKit
import LabTerm

enum Renderer: String, Codable, CaseIterable {
    case metal = "Metal"
    case quartz = "Core Graphics"
    var metal: Bool { self == .metal }
}

struct Distribution: Codable {
    let count: Int
    let p50: Double
    let p95: Double
    let p99: Double
    let max: Double
    init(_ samples: [Double]) {
        let sorted = samples.sorted()
        func nearest(_ pct: Int) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[(sorted.count * pct + 99) / 100 - 1]
        }
        count = samples.count
        p50 = nearest(50)
        p95 = nearest(95)
        p99 = nearest(99)
        max = nearest(100)
    }
}

struct Resources {
    static var cpu: Double {
        var use = rusage()
        getrusage(RUSAGE_SELF, &use)
        return [use.ru_utime, use.ru_stime].reduce(0.0) {
            $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1_000_000
        }
    }
    static var rss: Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.resident_size) / 1048576 : -1
    }
}

struct Report: Codable {
    let version: Int
    let renderer: Renderer
    let panes: Int
    let stalledPasteBytes: Int
    let viewport: [String]
    let scale: Double
    let maximumFPS: Int
    let foreground: Bool
    let geometryStable: Bool
    let seconds: Double
    let echoMs: Distribution
    let scheduledToEchoMs: Distribution
    let mainDisplayCallbackGapMs: Distribution
    let drawCompletionGapMs: Distribution?
    let applicationCPUPercent: Double
    let finalRSSMiB: Double
    let bytesParsed: [Int]
    let renderCalls: [Int]
    let verified: Bool
    let errors: [String]
    var comparable: Bool {
        verified && foreground && geometryStable && mainDisplayCallbackGapMs.count > 0 &&
        renderCalls.count == panes && renderCalls.allSatisfy { $0 > 0 }
    }
    var summary: String {
        let state = verified ? "✓  \(echoMs.count) из \(Workload.probes)" : "Сбой · " + errors.joined(separator: ", ")
        let qualifier: String
        if renderCalls.contains(0) || mainDisplayCallbackGapMs.count == 0 { qualifier = "Без отрисовки   ·   " }
        else if !foreground { qualifier = "В фоне   ·   " }
        else if !geometryStable { qualifier = "Изменился размер   ·   " }
        else { qualifier = "" }
        return qualifier + state + String(format: "     Эхо p95  %.2f мс     CPU  %.0f%%     %.0f МБ", echoMs.p95, applicationCPUPercent, finalRSSMiB)
    }
    static func save(_ reports: [Report], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(reports).write(to: url, options: .atomic)
    }
}

/// SwiftTerm's diagnostics callback is global. Use it only with one visible view
/// and no other terminal windows in this process.
final class DrawClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stamps: [Double] = []
    func tick() { lock.withLock { stamps.append(Workload.now) } }
    func summary() -> Distribution {
        let times = lock.withLock { stamps }
        return Distribution(zip(times, times.dropFirst()).map { ($1 - $0) * 1000 })
    }
}

@MainActor
final class Measurement: NSObject {
    private let terminals: [LocalProcessTerminalView]
    let renderer: Renderer
    let stalled: Bool
    private let trackDrawing: Bool
    private let clock = DrawClock()
    private var link: CADisplayLink?
    private var pulse: Timer?
    private var observations: [TerminalOscObservation] = []
    private var ready = Set<Int>()
    private var done = Set<Int>()
    private var sent: [Double] = []
    private var echo: [Double] = []
    private var schedule: [Double] = []
    private var callbackTimes: [Double] = []
    private var started: Double = 0
    private var startCPU: Double = 0
    private var closed = false
    private var active = true
    private var stable = true
    private var originalFrames: [CGRect] = []
    private var lastProgress = -1
    var progress: ((String) -> Void)?
    var finished: ((Report) -> Void)?

    init(terminals: [LocalProcessTerminalView], renderer: Renderer, stalled: Bool, isolated: Bool) {
        self.terminals = terminals
        self.renderer = renderer
        self.stalled = stalled
        self.trackDrawing = isolated && terminals.count == 1
    }
    func start() {
        precondition(!terminals.isEmpty && (!stalled || terminals.count == 2))
        guard let executable = Bundle.main.executablePath else { finish(["executable"]); return }
        for (index, term) in terminals.enumerated() {
            let obs = term.observeOscEvents(codes: [Workload.osc]) { [weak self] event in
                let received = Workload.now
                let marker = String(decoding: event.payload, as: UTF8.self)
                DispatchQueue.main.async { self?.event(index, marker, received) }
            }
            observations.append(obs)
            term.startProcess(executable: executable,
                args: ["--worker", String(index), stalled && index == 1 ? "slow" : "normal"],
                environment: ["TERM=xterm-256color", "LANG=en_US.UTF-8"], currentDirectory: "/")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.closed else { return }
            self.finish(["timeout (\(self.ready.count) ready, \(self.done.count) done)"])
        }
    }

    private func event(_ index: Int, _ marker: String, _ stamp: Double) {
        guard !closed else { return }
        if marker == "ready" {
            guard ready.insert(index).inserted else { finish(["duplicate ready"]); return }
            if ready.count == terminals.count {
                progress?("Прогрев…")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.begin() }
            }
        } else if marker == "done" {
            guard done.insert(index).inserted else { finish(["duplicate end"]); return }
            if done.count == terminals.count { finish([]) }
        } else if index == 0, marker == "echo-\(echo.count)", sent.indices.contains(echo.count) {
            let i = echo.count
            echo.append(1000 * (stamp - sent[i]))
            schedule.append(1000 * (stamp - started - Double(i) * Workload.period))
        } else {
            finish(["input order"])
        }
    }
    private func begin() {
        guard !closed else { return }
        for term in terminals { term.resetDiagnostics() }
        if trackDrawing {
            TerminalView.onFramePresented = { [clock] in clock.tick() }
        }
        let display = terminals[0].displayLink(target: self, selector: #selector(frame))
        display.add(to: .main, forMode: .common)
        link = display
        originalFrames = terminals.map(\.frame)
        startCPU = Resources.cpu
        started = Workload.now
        for term in terminals { term.send([Workload.begin]) }
        if stalled { terminals[1].send(Workload.paste()) }
        sendProbe()
    }
    @objc private func frame() {
        callbackTimes.append(Workload.now)
    }
    private func sendProbe() {
        guard !closed && sent.count < Workload.probes else { return }
        let position = sent.count
        active = active && NSApp.isActive && terminals[0].window?.isKeyWindow == true &&
            terminals[0].window?.occlusionState.contains(.visible) == true
        stable = stable && terminals.map(\.frame) == originalFrames
        sent.append(Workload.now)
        terminals[0].send([Workload.probe(position)])
        if position / 10 != lastProgress {
            lastProgress = position / 10
            progress?("Замер   \(lastProgress * 10) %")
        }
        if sent.count < Workload.probes {
            let wait = started + Double(sent.count) * Workload.period - Workload.now
            let timer = Timer(timeInterval: max(wait, 0.0001), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.sendProbe() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pulse = timer
        }
    }
    func cancel() {
        guard !closed else { return }
        closed = true
        pulse?.invalidate()
        link?.invalidate()
        link = nil
        if trackDrawing { TerminalView.onFramePresented = nil }
        observations.removeAll()
    }
    private func finish(_ errors: [String]) {
        guard !closed else { return }
        let duration = started == 0 ? 0 : Workload.now - started
        let cpu = duration > 0 ? (Resources.cpu - startCPU) / duration * 100 : 0
        cancel()
        var issues = errors
        if sent.count != Workload.probes || echo.count != sent.count { issues.append("echo count") }
        let stats = terminals.map(\.diagnostics)
        var grids: [String] = []
        for (i, view) in terminals.enumerated() {
            if view.isUsingMetalRenderer != renderer.metal { issues.append("renderer \(i)") }
            let snapshot = view.terminalStateSnapshot()
            grids.append("\(snapshot.dimensions.cols)x\(snapshot.dimensions.rows)")
            if !snapshot.visibleRows.map(\.text).joined().contains(Workload.tail(i)) {
                issues.append("grid \(i)")
            }
        }
        let screen = terminals.first?.window?.screen
        let report = Report(
            version: 1, renderer: renderer, panes: terminals.count,
            stalledPasteBytes: stalled ? Workload.pasteSize : 0,
            viewport: grids, scale: Double(screen?.backingScaleFactor ?? 0), maximumFPS: screen?.maximumFramesPerSecond ?? 0,
            foreground: active, geometryStable: stable, seconds: duration,
            echoMs: Distribution(echo), scheduledToEchoMs: Distribution(schedule),
            mainDisplayCallbackGapMs: Distribution(zip(callbackTimes, callbackTimes.dropFirst()).map { ($1 - $0) * 1000 }),
            drawCompletionGapMs: trackDrawing ? clock.summary() : nil,
            applicationCPUPercent: cpu, finalRSSMiB: Resources.rss,
            bytesParsed: stats.map(\.bytesFed), renderCalls: stats.map(\.renders),
            verified: issues.isEmpty, errors: issues)
        finished?(report)
    }
}
