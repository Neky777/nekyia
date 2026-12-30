import AppKit
import LabTerm
import UniformTypeIdentifiers

@MainActor
final class LabController: NSObject, NSWindowDelegate {
    let window: LabWindow
    private(set) var root: Workspace!
    private let scene: Scene
    var mode: Renderer
    private var measurement: Measurement?
    private var report: Report?
    private let app: Application
    var desk: Desk { root.desk }

    init(scene: Scene, mode: Renderer, app: Application) {
        self.scene = scene
        self.mode = mode
        self.app = app
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let rect = CGRect(x: 0, y: 0, width: 1320, height: 790)
        window = LabWindow(contentRect: rect, styleMask: mask, backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "NEKYIA  ·  \(scene.title)"
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 940, height: 580)
        root = Workspace(scene: scene, host: self)
        root.desk.interactive = scene == .shells
        root.renderer.selectedSegment = mode.metal ? 0 : 1
        window.contentView = root
        window.delegate = self
        window.focusAction = { [weak self] in self?.desk.focusChanged() }
        window.center()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        root.layoutSubtreeIfNeeded()
        switch scene {
        case .shells:
            desk.didChange = { [weak self] in self?.root.shellState() }
            for i in 0..<3 { insertShell(i, welcome: true) }
            _ = window.makeFirstResponder(desk.all[0].terminal)
        case .history:
            let pane = Pane(index: 0, name: "История · UTF-8", dense: false, interactive: false)
            desk.insert(pane)
            root.layoutSubtreeIfNeeded()
            guard enableRenderer() else { return }
            pane.terminal.changeScrollback(101_000)
            _ = window.makeFirstResponder(pane.terminal)
            root.message("Заполняю историю…")
            loadHistory(pane, row: 0)
        case .run(let count, let slow):
            for i in 0..<count {
                let name = i == 0 ? "Ввод" : (slow ? "Вставка" : String(format: "PTY %02d", i+1))
                let pane = Pane(index: i, name: name, dense: count >= 10, interactive: false)
                desk.insert(pane)
            }
            root.layoutSubtreeIfNeeded()
            guard enableRenderer() else { return }
            _ = window.makeFirstResponder(desk.all[0].terminal)
            root.message("Запускаю процессы…")
            let measure = Measurement(terminals: desk.all.map(\.terminal), renderer: mode,
                                      stalled: slow, isolated: app.isAutomated)
            measurement = measure
            measure.progress = { [weak self] in self?.root.message($0) }
            measure.finished = { [weak self] report in
                guard let self else { return }
                self.report = report
                self.root.showResult(report, host: self)
                self.app.didMeasure(report, from: self)
            }
            measure.start()
        }
    }
    private func loadHistory(_ pane: Pane, row: Int) {
        guard !desk.all.isEmpty else { return }
        if row == Workload.historySize {
            root.message("100 000 строк     ·     ⌘F  Поиск     ·     ⌘↓  К концу")
            app.historyLoaded(self)
            return
        }
        let end = min(row + 500, Workload.historySize)
        pane.terminal.feed(text: (row..<end).map(Workload.row).joined())
        DispatchQueue.main.async { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.loadHistory(pane, row: end)
        }
    }

    @discardableResult
    private func enableRenderer() -> Bool {
        do {
            try desk.setRenderer(mode)
            updateMotion()
            return true
        } catch {
            root.message("Ошибка \(mode.rawValue) · \(error)", error: true)
            app.failed("renderer: \(error)")
            return false
        }
    }

    func updateMotion() {
        if case .run = scene { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let active = mode.metal && !reduce
        let value: TerminalMotion = active ? app.preferredMotion : .direct
        root.motion.isEnabled = active
        root.motion.selectItem(at: TerminalMotion.allCases.firstIndex(of: value) ?? 0)
        root.motion.toolTip = reduce ? "В macOS включено уменьшение движения" :
            (mode.metal ? "Плавность прокрутки и движения курсора" : "Сглаживание доступно в Metal")
        for pane in desk.all where pane.terminal.motionMode != value {
            pane.terminal.motionMode = value
        }
    }

    @objc func changeMotion(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard TerminalMotion.allCases.indices.contains(index) else { return }
        app.preferredMotion = TerminalMotion.allCases[index]
        if let focused = desk.focused { _ = window.makeFirstResponder(focused.terminal) }
    }

    @objc func changeRenderer() {
        let old = mode
        mode = root.renderer.selectedSegment == 0 ? .metal : .quartz
        if !enableRenderer() {
            mode = old
            root.renderer.selectedSegment = old.metal ? 0 : 1
        } else if let report {
            root.message("Результат \(report.renderer.rawValue)    " + report.summary, error: !report.comparable)
        } else if scene == .shells { root.shellState() }
        if let focused = desk.focused { _ = window.makeFirstResponder(focused.terminal) }
    }

    func insertShell(_ i: Int, welcome: Bool) {
        guard scene == .shells, desk.all.count < 20 else { return }
        let pane = Pane(index: i, name: String(format: "zsh  ·  %02d", i+1), dense: false, interactive: true)
        desk.insert(pane)
        root.layoutSubtreeIfNeeded()
        if !enableRenderer() {
            mode = .quartz
            root.renderer.selectedSegment = 1
            _ = enableRenderer()
        }
        if app.probeMode {
            pane.terminal.feed(text: Pane.sample(i))
            let env = Pane.shellEnvironment(["HOME": "/"], home: "/")
            pane.terminal.startProcess(executable: "/bin/zsh",
                args: ["-fic", "[[ -t 0 && -t 1 ]] || exit 1; exec /bin/cat"],
                environment: env.map { "\($0.key)=\($0.value)" }, currentDirectory: "/")
        } else {
            pane.launchShell(welcome: welcome)
        }
        _ = window.makeFirstResponder(pane.terminal)
    }
    @objc func addShell() { insertShell(desk.all.count, welcome: false) }
    @objc func arrange() { if scene == .shells { desk.arrange() } }
    @objc func restore(_ sender: NSPopUpButton) {
        if let tag = sender.selectedItem?.tag, let pane = desk.parked.first(where: { $0.index == tag }) { desk.restore(pane) }
    }
    @objc func runTest() {
        if case .run = scene {
            app.open(scene, renderer: mode)
            window.close()
        } else {
            app.open(.run([1,5,10,20][max(root.count.selectedSegment, 0)], slow: false), renderer: mode)
        }
    }
    @objc func slowPaste() { app.open(.run(2, slow: true), renderer: mode) }
    @objc func history() { app.open(.history, renderer: mode) }
    @objc func save() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "NEKYIA-\(report.panes)-\(report.renderer.rawValue).json"
        panel.beginSheetModal(for: window) { result in
            if result == .OK, let url = panel.url {
                do { try Report.save([report], to: url) }
                catch { NSApp.presentError(error) }
            }
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if app.isAutomated { app.finish(130); return false }
        guard desk.all.contains(where: { $0.shell && $0.terminal.process.running }) else { return true }
        let alert = NSAlert()
        alert.messageText = "Завершить локальные терминалы?"
        alert.informativeText = "Все процессы zsh в этом окне, включая скрытые, будут закрыты."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Завершить")
        return alert.runModal() == .alertSecondButtonReturn
    }
    func windowWillClose(_ notification: Notification) {
        measurement?.cancel()
        measurement = nil
        desk.close()
        app.remove(self)
    }
}
