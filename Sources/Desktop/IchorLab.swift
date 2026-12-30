#if ICHOR
import AppKit
import LabTerm

// This entry point runs before Host or welcome initialization. It has one
// disposable PTY and never reads the NEKYIA workspace or attaches a session.
@MainActor
final class IchorLab: NSObject, NSApplicationDelegate, NSWindowDelegate,
                      @preconcurrency LocalProcessDelegate, TerminalViewDelegate {
    let checking: Bool
    private let terminal = InputTerminal(frame: NSRect(x: 16, y: 12, width: 1048, height: 580))
    private var window: NSWindow!
    private var mirror: IchorMirror!
    private lazy var process = LocalProcess(delegate: self, dispatchQueue: .main)
    private lazy var control = NSSegmentedControl(labels: ["SwiftTerm", "ICHOR"], trackingMode: .selectOne,
                                                  target: self, action: #selector(change))
    private var sent = false
    private var originalPID: pid_t = 0

    init(checking: Bool) { self.checking = checking }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 604),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "NEKYIA  /  Terminal Lab"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.backgroundColor = .black
        window.contentMinSize = NSSize(width: 420, height: 180)
        terminal.autoresizingMask = [.width, .height]
        terminal.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        terminal.nativeBackgroundColor = .black
        terminal.nativeForegroundColor = .white
        window.contentView?.addSubview(terminal)
        guard let preview = IchorMirror(terminal, history: 1200) else { fail("Metal initialization") }
        mirror = preview
        terminal.terminalDelegate = self
        let panel = NSTitlebarAccessoryViewController()
        control.frame.size = NSSize(width: 196, height: 24)
        panel.view = control
        panel.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(panel)
        window.center()
        mirror.onStop = { [weak self] in
            self?.control.selectedSegment = 0
            self?.control.isEnabled = false
        }
        mirror.toggle()
        control.selectedSegment = mirror.visible ? 1 : 0
        if !checking {
            let menu = NSMenu()
            let app = NSMenuItem()
            let edit = NSMenuItem()
            menu.addItem(app)
            menu.addItem(edit)
            let application = NSMenu(title: "NEKYIA")
            application.addItem(withTitle: "Close Lab", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
            let quit = application.addItem(withTitle: "Quit", action: #selector(closeLab), keyEquivalent: "q")
            quit.target = self
            app.submenu = application
            let commands = NSMenu(title: "Edit")
            commands.addItem(withTitle: "Copy", action: #selector(InputTerminal.copy(_:)), keyEquivalent: "c")
            commands.addItem(withTitle: "Paste", action: #selector(InputTerminal.paste(_:)), keyEquivalent: "v")
            let all = commands.addItem(withTitle: "Select All", action: #selector(selectVisible), keyEquivalent: "a")
            all.target = self
            edit.submenu = commands
            NSApp.mainMenu = menu
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(terminal)
            NSApp.activate()
        }
        let script = "stty -echo; printf 'ICHOR_READY\\r\\n'; IFS= read -r line; " +
                     "test \"$line\" = 'one-key' || exit 9; printf 'ICHOR_OK Привет 京都 👩🏽‍💻\\r\\n'"
        let result = process.startProcessChecked(executable: checking ? "/bin/sh" : "/bin/zsh",
            args: checking ? ["-c", script] : ["-f", "-i"],
            environment: checking ? ["PATH=/usr/bin:/bin", "TERM=xterm-256color", "LANG=en_US.UTF-8"] : nil,
            currentDirectory: checking ? "/tmp" : NSHomeDirectory())
        if case .failure = result { fail("PTY launch") }
        originalPID = process.shellPid
        if checking {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.fail("echo timeout") }
        }
    }

    @objc private func selectVisible() {
        if mirror.visible { mirror.surface.selectAll(nil) }
        else { terminal.selectAll(nil) }
    }
    @objc private func closeLab() { window.close() }
    @objc private func change() {
        if (control.selectedSegment == 1) != mirror.visible { mirror.toggle() }
        control.selectedSegment = mirror.visible ? 1 : 0
    }
    func windowDidResize(_ notification: Notification) { mirror?.fit() }
    func windowWillClose(_ notification: Notification) {
        mirror?.stop()
        if process.running { process.terminate() }
        else { NSApp.terminate(nil) }
    }
    func getWindowSize() -> winsize {
        let d = terminal.terminalDimensions
        return winsize(ws_row: UInt16(clamping: d.rows), ws_col: UInt16(clamping: d.cols), ws_xpixel: 0, ws_ypixel: 0)
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        mirror?.fit()
        if process.running {
            var size = getWindowSize()
            _ = process.updateWindowSize(&size)
        }
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        process.send(data: data)
    }
    func dataReceived(slice: ArraySlice<UInt8>) {
        mirror.mailbox.submit(slice)
        if checking { mirror.mailbox.drain() }
        if checking && !sent && terminal.activeFooter.joined().contains("ICHOR_READY") {
            guard !terminal.agentFooterRows().joined().contains("ICHOR_READY") else { fail("duplicate parser") }
            sent = true
            guard mirror.visible, originalPID > 0 else { fail("start") }
            // Exercise the embedded AppKit route without posting global input.
            for (dx, dy): (Int32, Int32) in [(64, 0), (-40, 3), (27, -12), (1, 32)] {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                       wheel1: dy, wheel2: dx, wheel3: 0),
                      let wheel = NSEvent(cgEvent: cg) else { fail("wheel event") }
                terminal.scrollWheel(with: wheel)
            }
            guard mirror.visible, process.shellPid == originalPID else { fail("trackpad routing") }
            print("PASS: horizontal, diagonal and vertical scroll on an embedded terminal")
            mirror.toggle()
            guard !mirror.visible, process.shellPid == originalPID,
                  terminal.agentFooterRows().joined().contains("ICHOR_READY") else { fail("SwiftTerm switch") }
            mirror.toggle()
            guard mirror.visible, process.shellPid == originalPID else { fail("ICHOR switch") }
            guard let first = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "o",
                charactersIgnoringModifiers: "o", isARepeat: false, keyCode: 31) else { fail("printable key") }
            terminal.keyDown(with: first)
            terminal.insertText("ne-key", replacementRange: NSRange(location: NSNotFound, length: 0))
            guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { fail("key") }
            terminal.keyDown(with: enter)
        }
    }
    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        if !checking { NSApp.terminate(nil); return }
        mirror.mailbox.drain()
        mirror.surface.selectAll(nil)
        let text = mirror.surface.selectedText
        guard sent, exitCode == 0, !terminal.agentFooterRows().joined().contains("ICHOR_OK"),
              text.contains("ICHOR_READY"), text.contains("ICHOR_OK Привет 京都 👩🏽‍💻") else { fail("single parser") }
        mirror.mailbox.submit([UInt8](repeating: 0, count: 1_048_577)[...])
        mirror.mailbox.submit(Array("AFTER_BURST".utf8)[...])
        mirror.mailbox.drain()
        guard terminal.activeFooter.joined().contains("AFTER_BURST") else { fail("burst delivery") }
        mirror.surface.renderFailed?()
        mirror.mailbox.submit(Array("AFTER_FAILURE".utf8)[...])
        mirror.mailbox.drain()
        let recovered = terminal.agentFooterRows().joined()
        guard mirror.failed, !mirror.visible, terminal.ichor == nil, control.selectedSegment == 0,
              recovered.contains("AFTER_BURST"), recovered.contains("AFTER_FAILURE") else { fail("fallback") }
        print("PASS: one parser, same PID, two switches, native input, Unicode, burst and renderer failure recovery")
        exit(0)
    }
    private func fail(_ step: String) -> Never {
        if process.running { process.terminate() }
        print("FAIL: ICHOR lab \(step)")
        exit(1)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif
