#if ICHOR && NEKYIA_TERMINAL_BENCH
import AppKit
import QuartzCore
import LabTerm
import Darwin

/// Runs before workspace initialization. This process owns one temporary
/// window and one fresh holder. It never attaches to an existing session.
@MainActor
final class TerminalBench: NSObject, NSApplicationDelegate, TerminalViewDelegate {
    // Kernel canonical echo on line one. A single PTY write per update
    // keeps the work below it, with the cursor restored between updates.
    static func produce(busy: Bool) -> Never {
        var attrs = termios()
        guard tcgetattr(0, &attrs) == 0 else { exit(2) }
        attrs.c_lflag |= tcflag_t(ECHO | ICANON)
        guard tcsetattr(0, TCSANOW, &attrs) == 0 else { exit(3) }
        let started = CACurrentMediaTime()
        var seq = 0
        var input = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        guard write(1, "R", 1) == 1 else { exit(4) }
        while CACurrentMediaTime() - started < 14 {
            if poll(&input, 1, busy ? 4 : 100) > 0 { exit(0) }
            if busy {
                seq += 1
                let row = "\u{1b}7\u{1b}[\(2 + seq % 12);1H\u{1b}[36mupdate \(seq) ✓ working\u{1b}[0m\u{1b}8"
                guard row.withCString({ write(1, $0, row.utf8.count) }) == row.utf8.count else { exit(5) }
            }
        }
        exit(6)
    }

    let useIchor = CommandLine.arguments.contains("ichor")
    let busy = CommandLine.arguments.last == "busy"
    private var panel: NSPanel!
    private let term = InputTerminal(frame: NSRect(x:0, y:0, width:760, height:360))
    private let child = Process()
    private var pipe: SessionChannel!
    private var display: IchorMirror!
    private var sent = 0, echoed = 0, dropped = 0
    private var ready = false, finishing = false
    private var start = 0.0, echo = 0.0
    private var measurementStart = 0.0
    private var cpuStart: clock_t = 0
    private var latency = [Double](), delivery = [Double]()
    // Times relative to the same injected key. Preserve paired samples so
    // stage durations can be computed before taking percentiles.
    private var stages = [[Double]]()
    private let warmup = 5, count = 36

    func applicationDidFinishLaunching(_ note: Notification) {
        panel = NSPanel(contentRect:term.frame, styleMask:[.nonactivatingPanel,.borderless],
                        backing:.buffered, defer:false)
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .black
        panel.contentView?.addSubview(term)
        term.font = .monospacedSystemFont(ofSize:14, weight:.regular)
        term.nativeBackgroundColor = .black
        term.nativeForegroundColor = .white
        term.terminalDelegate = self
        panel.center()
        panel.orderFrontRegardless()
        panel.makeFirstResponder(term)
        do {
            if !useIchor { try term.setUseMetal(true) }
            guard let driver = IchorMirror(term,history:1200) else { fail("mirror") }
            display = driver
            driver.onStop = { [weak self] in self?.fail("renderer switched") }
            driver.measurePacket = { [weak self] data in self?.packet(data) }
            driver.setEnabled(useIchor)
            guard driver.visible == useIchor else { fail("renderer") }
            if !useIchor {
                TerminalBenchFrame.listen { [weak self] column, time in
                    DispatchQueue.main.async { [weak self] in self?.presented(column - 1, time) }
                }
            }
            let grid = term.terminalDimensions
            guard grid.cols > count + warmup + 1, grid.rows >= 13 else { fail("grid") }
            let size = TerminalSize(rows:grid.rows, columns:grid.cols, width:760, height:360)
            let (stream, existing) = try SessionSocket(id: UUID()).openChannel(size:size) {
                guard let binary = Bundle.main.executablePath else { throw SessionSocket.Issue.unavailable }
                self.child.arguments = [binary, "--bench-producer",self.busy ? "busy" : "quiet"]
                self.child.environment = ["PATH":"/usr/bin:/bin","TERM":"xterm-256color","LANG":"en_US.UTF-8"]
                self.child.currentDirectoryURL = URL(fileURLWithPath:"/tmp")
                return self.child
            }
            guard !existing else { fail("unexpected existing session") }
            pipe = SessionChannel(stream)
            pipe.display = driver.mailbox
            pipe.start(feed:term.feedSender,redraw:{},pid:{ _ in },ended:{ [weak self] code in
                guard let self else { return }
                guard finishing, code == 0 else { fail("holder exit") }
                report()
            })
        } catch { fail("launch \(error)") }
        DispatchQueue.main.asyncAfter(deadline:.now() + 12) { self.fail("timeout") }
    }

    private func packet(_ data: Data) {
        if !ready, data.contains(82) {
            ready = true
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.35) { self.typeKey() }
        }
        guard start > 0 else { return }
        if data.contains(120) {
            echoed += 1
            echo = CACurrentMediaTime()
        }
        if useIchor && echoed == sent {
            // A coalesced frame still contains this echo. Do not attribute a
            // frame submitted before the echo or a dropped frame to this key.
            let key = echoed
            display.surface.nextFrameTiming = { [weak self] draw, acquired, submitted, gpuEnd, time in
                self?.presented(key, time, stages: [draw, acquired, submitted, gpuEnd])
            }
        }
    }

    private func typeKey() {
        guard panel.occlusionState.contains(.visible), let key = NSEvent.keyEvent(
            with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
            windowNumber:panel.windowNumber,context:nil,characters:"x",charactersIgnoringModifiers:"x",
            isARepeat:false,keyCode:7) else { fail("window covered or key unavailable") }
        sent += 1
        start = CACurrentMediaTime()
        if sent == warmup + 1 {
            cpuStart = clock()
            measurementStart = CACurrentMediaTime()
        }
        term.keyDown(with:key)
    }

    private func presented(_ index: Int, _ time: Double, stages timestamps: [Double] = []) {
        guard index == sent, echoed == sent, start > 0 else { return }
        guard time > 0 else { dropped += 1; return }
        guard time >= echo, echo >= start else { return }
        if sent > warmup {
            latency.append((time - start) * 1000)
            delivery.append((echo - start) * 1000)
            if useIchor {
                guard timestamps.count == 4, timestamps[0] >= echo, timestamps[1] >= timestamps[0],
                      timestamps[2] >= timestamps[1] else { fail("invalid frame timing") }
                stages.append(timestamps.map { $0 > 0 ? ($0 - start) * 1000 : 0 })
            }
        }
        start = 0
        if latency.count < count {
            DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(22 + sent % 13)) { self.typeKey() }
        } else {
            let first = useIchor ? display.surface.liveRows.first : term.terminalStateSnapshot().visibleRows.first?.text
            guard first?.hasPrefix("R" + String(repeating:"x",count:sent)) == true else { fail("echo mismatch") }
            finishing = true
            pipe.send([13][...])
        }
    }

    private func report() {
        func stats(_ numbers:[Double]) -> [Double] {
            let samples = numbers.sorted()
            return [0.5,0.95].map { (samples[Int(ceil($0 * Double(count))) - 1] * 100).rounded()/100 }
        }
        var result: [String:Any] = ["renderer":useIchor ? "ichor" : "swiftterm",
            "load":busy ? "busy" : "quiet","samples":count,"dropped":dropped,
            "key_to_present_ms":stats(latency),"key_to_mailbox_ms":stats(delivery),
            "max_hz":panel.screen?.maximumFramesPerSecond ?? 0]
        if let compiler = Bundle.main.object(forInfoDictionaryKey:"NEKYIAIchorCompiler") as? String {
            result["compiler"] = compiler
            result["frame_stages"] = ["draw", "drawable", "submission_returned", "gpu_end"]
            result["frame_stages_ms"] = stages
            result["present_samples_ms"] = latency
            result["mailbox_samples_ms"] = delivery
            result["desktop_cpu_ms"] = Double(clock() - cpuStart) * 1000 / Double(CLOCKS_PER_SEC)
            result["elapsed_ms"] = (CACurrentMediaTime() - measurementStart) * 1000
        }
        let data = try! JSONSerialization.data(withJSONObject:result,options:.sortedKeys)
        print(String(decoding:data,as:UTF8.self))
        exit(0)
    }
    private func fail(_ detail:String) -> Never {
        if child.isRunning { child.terminate() }
        fputs("Terminal bench failed at \(detail) (sent \(sent), echoed \(echoed))\n",stderr)
        exit(1)
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { pipe?.send(data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif
