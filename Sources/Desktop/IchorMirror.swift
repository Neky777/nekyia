#if ICHOR
import AppKit
import IchorMetal
import LabTerm
import os

// The socket has one serial reader. Each packet is parsed by the selected
// desktop engine exactly once. No per-packet dispatch for coalesced bursts.
final class IchorMailbox: @unchecked Sendable {
    // Bound one main-thread feed even when the reader outruns the parser.
    private static let capacity = 64 * 1024
    private struct State {
        var data = Data()
        var cancelled = false
    }
    private let queue = OSAllocatedUnfairLock(initialState: State())
    @MainActor private var deferred: DispatchWorkItem?
    @MainActor private var pendingActivity: (@MainActor @Sendable () -> Void)?
    private let isHidden: @MainActor () -> Bool
    private let consume: @MainActor (Data) -> Void

    init(isHidden: @escaping @MainActor () -> Bool = { false },
         _ consume: @escaping @MainActor (Data) -> Void) {
        self.isHidden = isHidden
        self.consume = consume
    }

    func cancel() {
        queue.withLock { $0.cancelled = true; $0.data = Data() }
    }

    func submit<Bytes: RandomAccessCollection & Sendable>(_ bytes: Bytes)
        where Bytes.Element == UInt8, Bytes.SubSequence == Bytes {
        // Backpressure only this reader on a burst. The holder keeps draining
        // its PTY. Never discard the beginning of a split UTF-8 or VT sequence.
        var rest = bytes
        while !rest.isEmpty {
            let (count, wake) = queue.withLock { [rest] state -> (Int, Bool) in
                if state.cancelled { return (rest.count, false) }
                let wake = state.data.isEmpty
                let count = min(rest.count, Self.capacity - state.data.count)
                state.data.append(contentsOf: rest.prefix(count))
                return (count, wake)
            }
            rest = rest.dropFirst(count)
            if !rest.isEmpty {
                if Thread.isMainThread { MainActor.assumeIsolated { drain() } }
                else { DispatchQueue.main.sync { self.drain() } }
            } else if wake { DispatchQueue.main.async { [weak self] in self?.deliver() } }
        }
    }

    @MainActor private func deliver() {
        // Decide once per burst, never on the socket queue. Further submissions
        // append to the same nonempty buffer without pushing back the deadline.
        guard deferred == nil else { return }
        if isHidden() {
            let count = queue.withLock { $0.data.count }
            guard count > 0 else { return }
            if count < Self.capacity {
                let work = DispatchWorkItem { [weak self] in self?.drain() }
                deferred = work
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(24), execute: work)
                return
            }
        }
        drain()
    }

    // A gated footer read can overtake the last hidden burst, even before
    // deliver() installs its deadline. Keep one read for the normal drain.
    @MainActor func sampleActivity(_ read: @escaping @MainActor @Sendable () -> Void) {
        if deferred != nil || (isHidden() && queue.withLock({ !$0.data.isEmpty })) {
            pendingActivity = read
        } else {
            read()
        }
    }

    @MainActor func flushDeferred() {
        if deferred != nil { drain() }
    }

    @MainActor func drain() {
        deferred?.cancel()
        deferred = nil
        let packet = queue.withLock { state -> Data in
            defer { state.data = Data() }
            return state.data
        }
        guard !packet.isEmpty else { return }
        consume(packet)
        if let read = pendingActivity {
            pendingActivity = nil
            // A full buffer may be draining synchronously on behalf of the reader.
            DispatchQueue.main.async(execute: read)
        }
    }
}

@MainActor final class IchorMirror {
    private static let log = Logger(subsystem: "art.nekyia.PrismStudio", category: "Terminal")
    private weak var terminal: InputTerminal?
    private(set) var active = false
    private var started = false
    private var columns = 0, rows = 0
    let surface: IchorView
    private(set) var presentedFrame = false
    private(set) var failed = false
    var onStop: (() -> Void)?
    var visible: Bool { active && !surface.isHidden }
#if NEKYIA_TERMINAL_BENCH
    var measurePacket: ((Data) -> Void)?
#endif
    lazy var mailbox = IchorMailbox(isHidden: { [weak self] in
        guard let self, self.active else { return false }
        return self.surface.window == nil || self.surface.isHiddenOrHasHiddenAncestor
    }) { [weak self] packet in
        guard let self, let terminal = self.terminal else { return }
#if NEKYIA_TERMINAL_BENCH
        self.measurePacket?(packet)
#endif
        if self.active {
            if self.surface.feed(packet) { return }
            self.stop()
        }
        terminal.feed(byteArray: Array(packet)[...])
    }

    init?(_ terminal: InputTerminal, history: Int) {
        let size = terminal.terminalDimensions
        guard let surface = IchorView(columns: UInt(max(1,size.cols)), rows: UInt(max(1,size.rows)),
                                      history: UInt(max(0,min(100_000,history)))) else { return nil }
        self.terminal = terminal
        self.surface = surface
        surface.isHidden = true
        surface.inputTarget = terminal
        surface.sendInput = { [weak self, weak terminal] data in
            guard self?.active == true, let terminal else { return }
            terminal.terminalDelegate?.send(source: terminal, data: Array(data)[...])
        }
        surface.titleChanged = { [weak terminal] title in
            guard let terminal else { return }
            terminal.terminalDelegate?.setTerminalTitle(source: terminal, title: title)
        }
        surface.firstFrame = { [weak self] in
            self?.presentedFrame = true
            Self.log.notice("ICHOR rendered first frame")
        }
        surface.renderFailed = { [weak self] in self?.stop() }
        terminal.ichor = self
    }

    func applyInk(_ paint: Paint) {
        let palette = paint.ansiRGB.map { UInt32($0) }
        let mode = terminal?.agentInkMode ?? 0
        let themed = isPrism && !isCanvasLab && !isBarLab
        let paper = UInt32(Quartet.current.theme.screenRGB)
        if themed {surface.layer?.backgroundColor = Quartet.current.theme.screen.cgColor}
        surface.projectColor = { code, resolved, background in
            if code == 0 { return themed ? (background ? paper : 0xd8d8dc) : resolved }
            let index = Int(code & 255)
            let rgb = code >> 24 == 1 && index < palette.count ? palette[index] : resolved
            return agentRGB(rgb, ink: mode, background: background)
        }
    }

    func fit() {
        guard let terminal, active else { return }
        let grid = terminal.terminalDimensions
        guard grid.cols > 0, grid.rows > 0 else { return }
        if grid.cols != columns || grid.rows != rows {
            mailbox.drain()
            guard !failed, surface.setColumns(UInt(grid.cols), rows: UInt(grid.rows)) else { stop(); return }
            columns = grid.cols
            rows = grid.rows
        }
        // Art mode moves the input control to another parent. Follow that
        // same view so a renderer change never changes first responder.
        if surface.superview !== terminal.superview {
            surface.removeFromSuperview()
            terminal.superview?.addSubview(surface, positioned: .above, relativeTo: terminal)
        }
        if surface.frame != terminal.frame { surface.frame = terminal.frame }
        guard !terminal.isHiddenOrHasHiddenAncestor, terminal.window != nil else {
            surface.isHidden = true
            return
        }
        let cell = terminal.rendererCellSize
        guard cell.width > 0, cell.height > 0 else { return }
        guard surface.configureFont(terminal.font, cellSize: cell) else { stop(); return }
        // viewDidUnhide also calls fit() when only an ancestor was hidden.
        guard !visible else { mailbox.flushDeferred(); return }
        mailbox.drain()
        guard !failed, surface.prepareDisplay() else { stop(); return }
        surface.isHidden = false
        surface.updateFocus()
        surface.needsLayout = true
    }

    private func returnToSwiftTerm(_ terminal: InputTerminal, detaching: Bool = false) {
        guard active else { return }
        let checkpoint = surface.checkpoint
        active = false
        surface.isHidden = true
        surface.unmarkText()
        terminal.startSwiftTermMetal(on: detaching ? .historyScroll : .visible)
        terminal.feed(byteArray: Array(checkpoint)[...])
        terminal.setRendererCovered(false)
        mailbox.flushDeferred()
    }

    func setEnabled(_ enabled: Bool) {
        guard let terminal, !failed else { return }
        mailbox.drain()
        guard !failed else { return }
        defer { started = true }
        guard enabled != active else { fit(); return }
        if !enabled {
            returnToSwiftTerm(terminal)
            return
        }
        if started {
            // Restore before publishing the new parser. fit() can drain a
            // packet which arrived while SwiftTerm was copying its screen.
            guard let checkpoint = terminal.ichorCheckpoint() else { return }
            let size = terminal.terminalDimensions
            guard size.cols > 0, size.rows > 0,
                  surface.setColumns(UInt(size.cols), rows: UInt(size.rows)),
                  surface.feed(checkpoint) else { stop(); return }
            columns = size.cols
            rows = size.rows
        }
        active = true
        terminal.cancelSwiftTermStart()
        terminal.setRendererCovered(true)
        fit()
    }

    func toggle() {
        guard let terminal, !failed else { return }
        setEnabled(!active)
        terminal.window?.makeFirstResponder(terminal)
    }

    func stop(detaching: Bool = false) {
        if detaching {
            mailbox.drain()
            mailbox.cancel()
        }
        guard !failed else { return }
        if !detaching { Self.log.error("Pane fell back to SwiftTerm") }
        failed = true
        if let terminal { returnToSwiftTerm(terminal, detaching: detaching) }
        surface.removeFromSuperview()
        if terminal?.ichor === self { terminal?.ichor = nil }
        onStop?()
    }
}
#endif
