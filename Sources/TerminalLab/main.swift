import AppKit
import LabTerm

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--worker", args.count == 3, let slot = Int(args[1]), (0..<20).contains(slot) {
    Workload.run(slot: slot, slow: args[2] == "slow")
}
if args.first == "--replay" {
    Workload.stream(history: args.contains("--history"))
    exit(0)
}

@MainActor
final class Application: NSObject, NSApplicationDelegate {
    var windows: [LabController] = []
    var results: [Report] = []
    var suite: [(Scene, Renderer)] = []
    var batch: Bool { args.first == "--suite" }
    var probeMode: Bool { args.first == "--check" || args.first == "--check-motion" }
    var preferredMotion = TerminalMotion(rawValue: UserDefaults.standard.string(forKey: "Motion") ?? "") ?? .soft {
        didSet {
            if !isAutomated { UserDefaults.standard.set(preferredMotion.rawValue, forKey: "Motion") }
            updateMotion()
        }
    }

    @objc private func updateMotion() { windows.forEach { $0.updateMotion() } }
    var isAutomated: Bool { batch || probeMode || args.first == "--measure" || args.first == "--check-history" }
    var active: LabController? { windows.first { $0.window.isKeyWindow } }
    func applicationDidFinishLaunching(_ notification: Notification) {
        menu()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMotion),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        if !args.contains("--background") { NSApp.activate() }
        if batch {
            guard args.count == 2 else { exit(64) }
            let scenarios: [Scene] = [1,5,10,20].map { .run($0, slow: false) } + [.run(2, slow: true)]
            for pass in 0..<3 {
                for (i, scene) in scenarios.enumerated() {
                    let modes: [Renderer] = (i + pass).isMultiple(of: 2) ? [.metal, .quartz] : [.quartz, .metal]
                    for mode in modes { suite.append((scene, mode)) }
                }
            }
            next()
        } else if args.first == "--measure" {
            guard args.count == 4, ["1","5","10","20","paste"].contains(args[1]), ["metal","quartz"].contains(args[2]) else { exit(64) }
            let slow = args[1] == "paste"
            open(.run(Int(args[1]) ?? 2, slow: slow), renderer: args[2] == "metal" ? .metal : .quartz)
        } else if args.first == "--check-history" {
            open(.history, renderer: .metal)
        } else {
            open(.shells, renderer: args.contains("--quartz") ? .quartz : .metal)
            if args.first == "--check-motion" {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(650))
                    await self.verifyMotion()
                }
            } else if probeMode {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.verifyDesk() }
            }
        }
        if isAutomated {
            DispatchQueue.main.asyncAfter(deadline: .now() + (batch ? 540 : 35)) { self.failed("application timeout") }
        }
    }
    func next() {
        if suite.isEmpty {
            finish(results.allSatisfy(\.comparable) ? 0 : 1)
        } else {
            let (scene, mode) = suite.removeFirst()
            open(scene, renderer: mode)
        }
    }
    func open(_ scene: Scene, renderer: Renderer) {
        let controller = LabController(scene: scene, mode: renderer, app: self)
        windows.append(controller)
        controller.show()
    }
    func remove(_ controller: LabController) { windows.removeAll { $0 === controller } }
    func didMeasure(_ report: Report, from controller: LabController) {
        guard isAutomated else { return }
        do {
            results.append(report)
            try Report.save(results, to: URL(fileURLWithPath: args[batch ? 1 : 3]))
            print(report.renderer.rawValue, report.panes, report.summary)
            if batch {
                controller.window.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.next() }
            } else {
                finish(report.verified ? 0 : 1)
            }
        } catch { failed(error.localizedDescription) }
    }
    func failed(_ reason: String) {
        guard isAutomated else { return }
        fputs("ERROR \(reason)\n", stderr)
        finish(1)
    }
    func finish(_ code: Int32) {
        for controller in windows { controller.window.close() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { exit(code) }
    }
    func historyLoaded(_ controller: LabController) {
        guard isAutomated else { return }
        let view = controller.desk.all[0].terminal
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let last = view.terminalStateSnapshot().visibleRows.contains { $0.text.hasPrefix("100000 ") }
            view.scroll(toPosition: 0)
            let first = view.terminalStateSnapshot().visibleRows.contains { $0.text.hasPrefix("0001 ") }
            view.scroll(toPosition: 1)
            let returned = view.terminalStateSnapshot().visibleRows.contains { $0.text.hasPrefix("100000 ") }
            print("history first=\(first) last=\(last) returned=\(returned) RSS MiB=\(Resources.rss)")
            self.finish(first && last && returned ? 0 : 1)
        }
    }

    func verifyDesk() {
        let host = windows[0]
        let desk = host.desk
        let panes = desk.all
        let pids = panes.map { $0.terminal.process.shellPid }
        guard Set(pids).count == 3, pids.allSatisfy({ $0 > 0 }) else { failed("PTY startup"); return }
        desk.hide(panes[1])
        for pane in panes { pane.terminal.send(txt: "pane-\(pane.index)-Ж\r") }
        desk.swap(panes[0], panes[2])
        desk.zoom(panes[0])
        host.root.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now()+0.45) {
            desk.restore(panes[1])
            desk.arrange()
            host.root.layoutSubtreeIfNeeded()
            do { try desk.setRenderer(.quartz) } catch { self.failed("switch \(error)"); return }
            DispatchQueue.main.asyncAfter(deadline: .now()+0.6) {
                do {
                    let v = panes[0].terminal
                    let root = host.root!
                    if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                        // A root cache pass can inherit a flipped label text matrix.
                        // Draw each view in its own upright context, as in AppKit's layer pass.
                        root.cacheDisplay(in: root.bounds, to: bitmap)
                        NSGraphicsContext.saveGraphicsState()
                        let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
                        NSGraphicsContext.current = graphics
                        let cg = graphics.cgContext
                        for item in panes {
                            let view = item.terminal
                            let frame = view.convert(view.bounds, to: root)
                            cg.saveGState()
                            cg.translateBy(x: frame.minX, y: root.bounds.height - frame.maxY)
                            cg.clip(to: view.bounds)
                            cg.textMatrix = .identity
                            cg.setTextDrawingMode(.fill)
                            view.draw(view.bounds)
                            cg.restoreGState()
                        }
                        NSGraphicsContext.restoreGraphicsState()
                        let rect = v.convert(v.bounds, to: root)
                        let scale = Double(bitmap.pixelsWide) / Double(root.bounds.width)
                        // Sample the unadorned Cyrillic lines below the logo. No vector boxes here.
                        var lit = 0
                        for y in Int((rect.minY+60)*scale)..<Int((rect.minY+100)*scale) {
                            for x in stride(from: Int(rect.minX*scale), to: Int((rect.minX+300)*scale), by: 2) {
                                if let rgb = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                                   rgb.greenComponent > 0.45, rgb.alphaComponent > 0.5 { lit += 1 }
                            }
                        }
                        guard lit > 80 else { self.failed("missing glyphs (\(lit))"); return }
                        if args.count > 1 && !args[1].hasPrefix("--") {
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[1]))
                        }
                    } else { self.failed("no bitmap"); return }
                }
                do { try desk.setRenderer(.metal) } catch { self.failed("Metal \(error)"); return }
                for pane in panes {
                    let text = pane.terminal.terminalStateSnapshot().visibleRows.map(\.text).joined()
                    let tags = panes.indices.filter { text.contains("pane-\($0)-Ж") }
                    guard tags == [pane.index], pane.terminal.process.shellPid == pids[pane.index],
                          pane.terminal.isUsingMetalRenderer else {
                        self.failed("pane \(pane.index) tags \(tags)"); return
                    }
                }
                print("3 PTYs: unique PID, Unicode isolation, hidden output, zoom, resize, renderer switch OK")
                self.finish(0)
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !isAutomated }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isAutomated { for host in windows { host.window.close() }; return .terminateNow }
        for host in windows where !host.windowShouldClose(host.window) { return .terminateCancel }
        for host in windows { host.window.close() }
        return .terminateNow
    }

    func menu() {
        let bar = NSMenu()
        func group(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = group("NEKYIA")
        app.addItem(withTitle: "Скрыть Terminal Lab", action: #selector(NSApp.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Завершить Terminal Lab", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        let file = group("Терминал")
        file.addItem(withTitle: "Новое окно", action: #selector(newWindow), keyEquivalent: "n").target = self
        file.addItem(withTitle: "Новый zsh", action: #selector(newShell), keyEquivalent: "t").target = self
        file.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = group("Правка")
        for (title, action, key) in [("Копировать","copy:","c"),("Вставить","paste:","v"),("Выделить всё","selectAll:","a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        edit.addItem(withTitle: "Найти…", action: #selector(TerminalView.performFindPanelAction(_:)), keyEquivalent: "f").tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        let view = group("Вид")
        view.addItem(withTitle: "Развернуть терминал", action: #selector(zoom), keyEquivalent: "\r").target = self
        view.addItem(withTitle: "Расставить окна", action: #selector(reset), keyEquivalent: "0").target = self
        view.addItem(withTitle: "К концу", action: #selector(bottom), keyEquivalent: "\u{f701}").target = self
        let win = group("Окно")
        win.addItem(withTitle: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = win
        NSApp.mainMenu = bar
    }
    @objc func newWindow() { open(.shells, renderer: .metal) }
    @objc func newShell() { if let host = active, host.desk.interactive { host.addShell() } else { newWindow() } }
    @objc func reset() { active?.arrange() }
    @objc func zoom() { if let desk = active?.desk, desk.interactive, let pane = desk.focused { desk.zoom(pane) } }
    @objc func bottom() { active?.desk.focused?.terminal.scroll(toPosition: 1) }
}

MainActor.assumeIsolated {
let application = NSApplication.shared
let delegate = Application()
application.setActivationPolicy(.regular)
application.delegate = delegate
application.run()
}
