import AppKit
import WebKit

/// Runs before Host so even the first project sheet uses the selected language.
/// The preview never constructs a Host or writes workspace preferences.
@MainActor
final class PrismWelcome: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    enum Mode: String { case welcome, preview, manage }

    enum Destination: String {
        case overview, open, new, shell, examples

        var needsFolder: Bool { self == .open || self == .shell }

        func canFinish(folder: URL?) -> Bool { needsFolder == (folder != nil) }
    }

    static func atLaunch() -> PrismWelcome? {
        if CommandLine.arguments.dropFirst() == ["--preview-welcome"] { return PrismWelcome(mode: .preview) }
        guard Bundle.main.bundleIdentifier == "art.nekyia.PrismStudio", CommandLine.arguments.count == 1,
              needsSetup(.standard) else { return nil }
        return PrismWelcome(mode: .welcome)
    }
    static func needsSetup(_ prefs: UserDefaults) -> Bool {
        ["Prism.displayName", "Examples", "Folders.v1", "Folders.v1.verified", "Examples.v1", "Examples.v1.verified"]
            .allSatisfy { prefs.object(forKey: $0) == nil }
    }
    private let mode: Mode
    private let source: String
    private var window: NSWindow?
    private var host: Host?
    private var english: Bool
    private var ready = false
    private var busy = false
    private var installTask: Task<Void, Never>?
    private var choices = [AgentSetup.Choice]()
    private lazy var runtime = AgentRuntime(home: NSHomeDirectory(), inherited: ProcessInfo.processInfo.environment)
    private var web: WKWebView? { window?.contentView as? WKWebView }

    init?(mode: Mode) {
        guard let url = Bundle.main.url(forResource: "Welcome", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        self.source = html
        self.mode = mode
        if mode == .manage { english = PrismLanguage.isEnglish }
        else if mode == .preview { english = true }
        else { english = PrismLanguage.selection(in: .standard).resolve(Locale.preferredLanguages) == .english }
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) { present() }

    private func menu() {
        let menu = NSMenu()
        func group(_ name: String) -> NSMenu {
            let sub = NSMenu(title: name)
            menu.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = sub
            return sub
        }
        let app = group("NEKYIA")
        app.addItem(withTitle: english ? "Close Window" : "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: english ? "Quit NEKYIA" : "Выйти из NEKYIA", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = group(english ? "Edit" : "Правка")
        edit.addItem(withTitle: english ? "Cut" : "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: english ? "Copy" : "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: english ? "Paste" : "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: english ? "Select All" : "Выбрать всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = menu
    }

    func present() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        if mode != .manage { menu() }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.tabFocusesLinks = true
        config.userContentController.add(self, name: "setup")
        let web = WKWebView(frame: .zero, configuration: config)
        web.underPageBackgroundColor = .black
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: mode == .manage ? 770 : 998, height: 690),
                              styleMask: [.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],
                              backing: .buffered, defer: false)
        self.window = window
        window.title = mode == .manage ? "NEKYIA · CLI" : "NEKYIA"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.minSize = NSSize(width: 680, height: 580)
        window.contentView = web
        window.delegate = self
        window.center()
        web.loadHTMLString(source, baseURL: nil)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(web)
        NSApp.activate()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }
    func windowWillClose(_ notification: Notification) {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "setup")
        web?.navigationDelegate = nil
        web?.stopLoading()
        window = nil
        ready = false
        if mode != .manage && host == nil { NSApp.terminate(nil) }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(!ready && action.targetFrame?.isMainFrame == true &&
                        action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        webView.loadHTMLString(source, baseURL: nil)
    }
    private func refresh(_ status: String = "", failed: String? = nil, canceling: Bool = false) {
        guard ready else { return }
        choices = AgentSetup.choices(runtime, english: english)
        guard let data = try? JSONEncoder().encode(choices) else { return }
        web?.callAsyncJavaScript("window.receive(mode, en, JSON.parse(items), busy, statusText, failed, canceling)",
            arguments: ["mode":mode.rawValue, "en":english, "items":String(decoding:data,as:UTF8.self),
                        "busy":busy, "statusText":status, "failed":failed ?? "", "canceling":canceling],
            in:nil, in:.page) { _ in }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, message.frameInfo.isMainFrame,
              let fields = message.body as? [String:String], let action = fields["action"] else { return }
        if action == "ready", !ready { ready = true; refresh(); return }
        if action == "cancel" {
            guard ready, busy, mode != .preview, window?.attachedSheet == nil else { return }
            installTask?.cancel()
            refresh(english ? "Canceling…" : "Отмена…", canceling: true)
            return
        }
        guard ready, !busy, window?.attachedSheet == nil else { return }
        switch action {
        case "language" where mode != .manage:
            english = fields["language"] == "en"
            menu()
            refresh()
        case "scan": refresh()
        case "install": confirm(fields["id"])
        case "close" where mode != .welcome: window?.performClose(nil)
        case "finish" where mode == .welcome:
            guard let target = Destination(rawValue: fields["target"] ?? "") else { return }
            begin(target, name: fields["name"] ?? "")
        default: break
        }
    }

    private func confirm(_ id: String?) {
        guard let window, let choice = choices.first(where: { $0.id == id }), let command = choice.command,
              AgentSetup.choices(runtime, english: english).contains(choice) else { refresh(); return }
        let label = choice.installed ? (english ? "Update" : "Обновить") : (english ? "Install" : "Установить")
        let prompt = NSAlert()
        prompt.messageText = label + " " + choice.title + "?"
        prompt.informativeText = command
        prompt.addButton(withTitle: english ? "Cancel" : "Отмена")
        if mode != .preview { prompt.addButton(withTitle: label) }
        else { prompt.informativeText += english ? "\n\nPreview only. No commands will run." : "\n\nДеморежим. Команда не выполнится." }
        prompt.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .alertSecondButtonReturn, self.mode != .preview, !self.busy else { return }
            self.busy = true
            self.refresh(choice.title + (self.english ? " · Working…" : " · Выполняется…"))
            self.installTask = Task { @MainActor in
                let message: String
                var failed: String?
                do {
                    try await AgentSetup.perform(choice, runtime: self.runtime, english: self.english)
                    message = choice.title + (self.english
                        ? " · Ready. You may need to sign in on first launch."
                        : " · Готово. При первом запуске может понадобиться вход.")
                } catch {
                    message = error.localizedDescription
                    if !Task.isCancelled { failed = choice.id }
                }
                self.installTask = nil
                self.busy = false
                self.refresh(message, failed: failed)
            }
        }
    }

    // Keep Welcome and its unsaved name alive if the folder picker is canceled.
    private func begin(_ target: Destination, name: String) {
        guard target.needsFolder else { finish(target, name: name, folder: nil); return }
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = target == .shell
        panel.prompt = target == .shell ? (english ? "Open in Terminal" : "Открыть в терминале")
                                        : (english ? "Open" : "Открыть")
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, self.window != nil else { return }
            guard result == .OK, let folder = panel.url else {
                if let web = self.web { self.window?.makeFirstResponder(web) }
                return
            }
            self.finish(target, name: name, folder: folder.resolvingSymlinksInPath().standardizedFileURL)
        }
    }

    private func finish(_ target: Destination, name: String, folder: URL?) {
        guard host == nil, target.canFinish(folder: folder) else { return }
        let prefs = UserDefaults.standard
        prefs.set(english ? "en" : "ru", forKey: PrismLanguage.key)
        prefs.set(OverviewData.clean(name), forKey: "Prism.displayName")
        prefs.set(false, forKey: "Examples")
        let host = Host()
        self.host = host
        NSApp.delegate = host
        host.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification, object: NSApp))
        host.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApp))
        // Host normally quits when the last window closes. Hand over first.
        window?.close()
        switch target {
        case .open, .shell:
            guard let folder else { return }
            if target == .shell || host.hasFolder(folder) { host.include(folder, kind: .zsh) }
            else { host.presentProject(folder) }
        case .new: host.newProject()
        case .examples: host.switchSpace()
        case .overview: break
        }
    }
}
