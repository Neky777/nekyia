import AppKit
import WebKit

// A server listening on all interfaces often prints 0.0.0.0. Visit it through
// loopback. Treat localhost as an exact host, never a substring in an URL.
enum WebAddress {
    static func parse(_ raw: String, fromField: Bool = false) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 8192, !text.contains("\\"),
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let input = !text.contains("://") && fromField ? "http://" + text : text
        guard var parts = URLComponents(string: input),
              let scheme = parts.scheme?.lowercased(), ["https","http"].contains(scheme),
              parts.user == nil, parts.password == nil, let host = parts.host, !host.isEmpty,
              (1...65535).contains(parts.port ?? 80), !host.contains("%"),
              !host.contains(" "), !host.contains(":") || host.first == "[" else { return nil }
        if ["0.0.0.0","[::]"].contains(host) { parts.host = "127.0.0.1" }
        guard let url = parts.url, !fromField || local(url) || text.contains("://") || host.contains(".") else { return nil }
        return url
    }

    static func local(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased(),
              ["http","https"].contains(scheme), url.user == nil, url.password == nil else { return false }
        if ["localhost","localhost.","::1","0:0:0:0:0:0:0:1","[::1]","[0:0:0:0:0:0:0:1]"].contains(host) || host.hasSuffix(".localhost") { return true }
        var address = in_addr()
        return inet_pton(AF_INET, host, &address) == 1 && address.s_addr.bigEndian >> 24 == 127
    }
}

extension PrismWebNavigationKind {
    init(_ type: WKNavigationType) {
        switch type {
        case .linkActivated: self = .linkActivated
        case .formSubmitted: self = .formSubmitted
        case .backForward: self = .backForward
        case .reload: self = .reload
        case .formResubmitted: self = .formResubmitted
        case .other: self = .other
        @unknown default: self = .other
        }
    }
}

private final class WebPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var owner: Browser?
    let web: WKWebView
    var failure: String?
    var lastURL: URL?
    var zoom = PrismWebZoom()
    private var gate = PrismWebExternalGate()
    private var observers = [NSKeyValueObservation]()
    init(owner: Browser, store: WKWebsiteDataStore) {
        self.owner = owner
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isInspectable = true
        web.pageZoom = zoom.value
        func observe<T>(_ key: KeyPath<WKWebView, T>, tabLabel: Bool = false) {
            observers.append(web.observe(key) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, let owner = self.owner, tabLabel || owner.web === self.web else { return }
                    owner.scheduleRefresh()
                }
            })
        }
        observe(\.title, tabLabel: true)
        observe(\.url, tabLabel: true)
        observe(\.isLoading)
        observe(\.estimatedProgress)
        observe(\.canGoBack)
        observe(\.canGoForward)
    }

    func visit(_ url: URL) {
        guard WebAddress.local(url) else { return }
        gate.clear()
        failure = nil
        lastURL = url
        web.pageZoom = zoom.value
        web.load(URLRequest(url: url))
        owner?.refresh()
    }

    // An external http(s) URL explicitly opened in this tab enables ordinary
    // web navigation in the tab until a local visit.
    func visitExternal(_ url: URL) {
        guard let owner, !WebAddress.local(url),
              WebAddress.parse(url.absoluteString) != nil else { return }
        gate.approve(url)
        failure = nil
        lastURL = url
        web.pageZoom = zoom.value
        web.load(URLRequest(url: url))
        owner.refresh()
        _ = owner.focusWeb()
    }

    func isExplicitExternal(_ url: URL) -> Bool { gate.isExplicit(url) }

    func setZoom(_ value: PrismWebZoom) {
        zoom = value
        web.pageZoom = value.value
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let frame = action.targetFrame, !frame.isMainFrame { decisionHandler(.allow); return }
        guard let raw = action.request.url?.absoluteString, let url = WebAddress.parse(raw) else {
            decisionHandler(.cancel)
            return
        }
        let canvas = owner?.isCanvas == true
        let local = WebAddress.local(url)
        let frame = action.targetFrame
        let kind = PrismWebNavigationKind(action.navigationType)
        var granted = false
        if !local, frame?.isMainFrame == true {
            granted = gate.grant(for: url, reload: kind == .reload)
            if !granted, kind == .backForward {
                let list = webView.backForwardList
                granted = gate.revisit(url, history: (list.backList + list.forwardList).map(\.url))
            }
            // Once a site has been opened explicitly, follow its links and
            // redirects in WebKit. Local previews never authorize this.
            if !granted { granted = gate.continueVisit(to:url,kind:kind) }
        }
        if canvas && !local && frame == nil && kind == .linkActivated && gate.loaded != nil {
            decisionHandler(.cancel)
            owner?.openSiteTab(url)
            return
        }
        let decision = PrismWebPolicy.decide(url: url, targetIsMainFrame: frame?.isMainFrame == true,
            targetIsNil: frame == nil, kind: kind, local: local, canvas: canvas, granted: granted)
        switch decision {
        case .allow:
            if local { gate.recordLocal() }
            lastURL = url
            failure = nil
            owner?.clearCanvasNotice()
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .openNewTab(let target):
            decisionHandler(.cancel)
            owner?.visit(target, new: true)
        case .openExternal(let target):
            decisionHandler(.cancel)
            owner?.external(target)
        case .blockExternal(let canvas, let remember):
            decisionHandler(.cancel)
            if canvas {
                owner?.canvasExternalBlocked()
            } else if let remember {
                failure = PrismWebPolicy.classicExternalMessage
                lastURL = remember
                owner?.refresh()
            }
        }
    }

    private func fail(_ error: Error) {
        let detail = error as NSError
        if detail.code == NSURLErrorCancelled || (detail.domain == WKError.errorDomain && detail.code == 102) { return }
        failure = L("Страница не загрузилась. Проверь адрес и запущен ли локальный сервер.", "The page didn't load. Check the address and whether the local server is running.")
        owner?.refresh()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failure = L("WebKit остановил страницу. Обнови её, чтобы продолжить.", "WebKit stopped the page. Reload to continue.")
        owner?.refresh()
    }
}

final class Browser: Surface {
    private weak var host: Host?
    private let store = WKWebsiteDataStore.nonPersistent()
    private var pages: [WebPage] = []
    private var selected = 0
    private var active: WebPage { pages[selected] }
    var pendingNavigation = PrismWebNavigationOrder()
    var web: WKWebView { active.web }
    var count: Int { pages.count }
    private let banner = Surface()
    private let controls = Surface()
    private let content = Surface()
    private let track = Surface()
    private let tabBar = Surface()
    private let tabScroll = NSScrollView()
    private let address = NSTextField()
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let emblem = NSImageView()
    private let prompt = Surface()
    private let findBar = PrismWebFindBar()
    private let noticeBox = Surface(6)
    private let noticeText = NSTextField(labelWithString: "")
    private let rule = Surface()
    private var tools: [Tool] = []
    private var zoomControl: PrismWebZoomControl?
    private var backTool: Tool?
    private var forwardTool: Tool?
    private var reloadTool: Tool?
    private var classicExternalTool: Tool?
    private var labels = [String]()
    private var tabs = [NSButton]()
    private var previousTab = -1
    private var scrollSelection = false
    private var notice: String?
    private var findState = PrismWebFindState()
    private var findToken = 0
    private var findContextURL: URL?
    private var paint: Paint
    var forwarded = Set<String>()
    var shown = true
    var fraction: CGFloat
    var external: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var canvasProjectID: UUID? {
        didSet {
            guard (oldValue == nil) != (canvasProjectID == nil) else { return }
            applyMode()
        }
    }
    var canvasClose: (() -> Void)?
    var canvasRoute: ((URL) -> Void)?
    var isCanvas: Bool { canvasProjectID != nil }

    init(host: Host) {
        self.host = host
        paint = host.paint
        fraction = host.options.browserWidth
        super.init(15)
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        address.isBezeled = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.font = .systemFont(ofSize: 12.5, weight: .medium)
        address.cell?.isScrollable = true
        address.placeholderString = "localhost:3000"
        address.setAccessibilityLabel(L("Адрес сайта", "Site address"))
        address.target = self
        address.action = #selector(submit)
        hint.font = .systemFont(ofSize: 13)
        hint.alignment = .center
        emblem.image = glyph("safari", size: 34)
        banner.layer?.cornerRadius = 9
        noticeText.font = Prism.font(12)
        noticeText.textColor = .secondaryLabelColor
        noticeText.lineBreakMode = .byTruncatingTail
        noticeText.maximumNumberOfLines = 1
        noticeText.setAccessibilityLabel(L("Уведомление браузера", "Browser notification"))
        noticeBox.add(noticeText)
        noticeBox.isHidden = true
        findBar.isHidden = true
        rule.isHidden = true
        prompt.add(emblem, hint)
        controls.add(banner, address)
        content.add(prompt, noticeBox)
        tabScroll.drawsBackground = false
        tabScroll.hasHorizontalScroller = true
        tabScroll.scrollerStyle = .overlay
        tabScroll.autohidesScrollers = true
        tabScroll.documentView = tabBar
        findBar.onQuery = { [weak self] query in self?.findQueryChanged(query) }
        findBar.onSearch = { [weak self] query, backwards in self?.runFind(query: query, backwards: backwards) }
        findBar.onClose = { [weak self] in self?.closeFind() }
        add(tabScroll, controls, findBar, content, track, rule)
        pages = [WebPage(owner: self, store: store)]
        applyLook(paint)
        select(0)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func applyMode() {
        layer?.cornerRadius = isPrism || isCanvas ? 0 : 15
        layer?.borderWidth = isPrism || isCanvas ? 0 : 1
        findBar.isHidden = true
        findContextURL = nil
        resetFind()
        labels = []
        previousTab = -1
        applyLook(paint)
    }
    var focused: Bool {
        if let editor = address.currentEditor(), window?.firstResponder === editor { return true }
        if findBar.isEditing(in: window) { return true }
        return (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false
    }
    enum InputArea { case address, find, web }
    var inputArea: InputArea? {
        guard let window else { return nil }
        if let editor = address.currentEditor(), window.firstResponder === editor { return .address }
        if findBar.isEditing(in: window) { return .find }
        if let responder = window.firstResponder as? NSView, responder === web || responder.isDescendant(of: web) { return .web }
        return nil
    }
    private var visibleInWindow: Bool {
        window != nil && superview != nil && shown && !isHiddenOrHasHiddenAncestor
    }
    private var visibleWeb: WKWebView? {
        guard visibleInWindow, !active.web.isHidden else { return nil }
        let page = active.web
        guard page.window != nil, !page.isHiddenOrHasHiddenAncestor else { return nil }
        return page
    }
    @discardableResult
    func focusWeb() -> Bool {
        guard let page = visibleWeb, let window else { return false }
        return window.makeFirstResponder(page)
    }
    @discardableResult
    func restoreInput(_ area: InputArea) -> Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        switch area {
        case .web:
            return focusWeb()
        case .address:
            guard address.window === window, !address.isHiddenOrHasHiddenAncestor else { return false }
            _ = window.makeFirstResponder(address)
            guard let editor = address.currentEditor() else { return false }
            return window.firstResponder === editor
        case .find:
            guard !findBar.isHidden, findBar.window === window else { return false }
            findBar.focus()
            return findBar.isEditing(in: window)
        }
    }
    func focusAddress() {
        guard !isHidden else { return }
        window?.makeFirstResponder(address)
        address.selectText(nil)
    }
    @objc func submit() {
        let typed = address.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard var url = WebAddress.parse(typed, fromField: true) else {
            notice = L("Укажи адрес сайта, например localhost:5173", "Enter a site address, for example localhost:5173")
            focusAddress()
            refresh()
            return
        }
        pendingNavigation.begin()
        notice = nil
        if isCanvas {
            window?.makeFirstResponder(nil)
            if !WebAddress.local(url), !typed.contains("://"),let secure = WebAddress.parse("https://"+typed) { url = secure }
            if WebAddress.local(url) {
                if let canvasRoute { canvasRoute(url) } else { active.visit(url) }
            } else {
                active.visitExternal(url)
            }
            return
        }
        if !WebAddress.local(url) { external(url); return }
        window?.makeFirstResponder(nil)
        if let host, let project = host.current.focus.flatMap(host.workspace.owner), let target = project.remote,
           !forwarded.contains(where: { key in host.tunnels[key]?.port == url.port && url.host == "127.0.0.1" }) {
            host.browse(url,via:target)
        } else { active.visit(url) }
    }
    fileprivate func canvasExternalBlocked() {
        notice = PrismWebPolicy.canvasExternalMessage
        refresh()
    }
    fileprivate func clearCanvasNotice() {
        if isCanvas { notice = nil }
    }

    func resize(_ portion: CGFloat, save: Bool = true) {
        fraction = min(0.8, max(0.25, portion))
        if save { host?.setBrowserWidth(fraction,apply:false) }
        superview?.needsLayout = true
    }
    private func sizes() {
        let menu = NSMenu()
        for n in [35, 50, 60, 70, 80] {
            menu.addItem(Item("\(n)%", selected: Int((fraction*100).rounded()) == n) { [weak self] in
                self?.resize(CGFloat(n)/100)
            })
        }
        menu.addItem(.separator())
        menu.addItem(Item(L("Закрыть вкладку", "Close tab"), icon: "xmark") { [weak self] in self?.closeTab() })
        menu.popUp(positioning: nil, at: .init(x: controls.bounds.width-126, y: 37), in: controls)
    }
    private func closeCanvas() {
        if let canvasClose { canvasClose() } else { closeTab() }
    }
    func closeTab(_ index: Int? = nil) {
        let i = index ?? selected
        guard pages.indices.contains(i) else { return }
        if pages.count == 1 {
            if isCanvas { canvasClose?() } else { host?.closeBrowser(self) }
            return
        }
        let page = pages.remove(at: i)
        page.owner = nil
        page.web.stopLoading()
        page.web.removeFromSuperview()
        select(min(selected > i ? selected-1 : selected, pages.count-1))
    }
    func select(_ n: Int) {
        guard pages.indices.contains(n) else { return }
        notice = nil
        pendingNavigation.begin()
        selected = n
        for p in pages where p !== active && p.web.superview != nil { p.web.removeFromSuperview() }
        content.addSubview(web, positioned: .below, relativeTo: prompt)
        if visibleInWindow { window?.makeFirstResponder(nil) }
        findContextURL = nil
        resetFind()
        refresh()
        _ = focusWeb()
    }
    func newTab() {
        let page = WebPage(owner: self, store: store)
        pages.append(page)
        select(pages.count - 1)
        focusAddress()
    }
    fileprivate func openSiteTab(_ url:URL) {
        guard isCanvas, !WebAddress.local(url) else {return}
        newTab()
        window?.makeFirstResponder(nil)
        active.visitExternal(url)
    }
    func visit(_ url: URL, new: Bool = false) {
        guard WebAddress.local(url) else { return }
        pendingNavigation.begin()
        if let n = pages.firstIndex(where: { $0.web.url == url || $0.lastURL == url }) { select(n); return }
        if new || (active.lastURL != nil && host?.options.newLocalTab != false) { newTab() }
        notice = nil
        if visibleInWindow { window?.makeFirstResponder(nil) }
        active.visit(url)
        _ = focusWeb()
    }

    func visitExternal(_ url: URL, new: Bool = false) {
        guard WebAddress.parse(url.absoluteString) != nil, !WebAddress.local(url) else { return }
        pendingNavigation.begin()
        if let n = pages.firstIndex(where: { $0.web.url == url || $0.lastURL == url }) { select(n); return }
        if new || (active.lastURL != nil && host?.options.newLocalTab != false) { newTab() }
        notice = nil
        if visibleInWindow { window?.makeFirstResponder(nil) }
        active.visitExternal(url)
        _ = focusWeb()
    }
    func reload() {
        if web.isLoading { web.stopLoading() }
        else if let url = active.lastURL, active.failure != nil, WebAddress.local(url) { active.visit(url) }
        else if let url = active.lastURL, active.failure != nil, active.isExplicitExternal(url) {
            active.visitExternal(url)
        }
        else if web.url != nil { web.reload() }
        else { focusAddress() }
    }
    func findInPage() {
        guard !isHidden else { return }
        findBar.isHidden = false
        findContextURL = active.web.url ?? active.lastURL
        needsLayout = true
        layoutSubtreeIfNeeded()
        findBar.focus()
    }
    private func resetFind() {
        findToken += 1
        findState.resetResult()
        findBar.setStatus(nil)
    }
    private func findQueryChanged(_ query: String) {
        findState.update(query: query)
        if findState.isActive {
            performFind(query: findState.query, backwards: false)
        } else {
            findToken += 1
            findBar.setStatus(nil)
        }
    }
    private func runFind(query: String, backwards: Bool) {
        findState.update(query: query)
        guard findState.isActive else {
            findToken += 1
            findBar.setStatus(nil)
            return
        }
        performFind(query: findState.query, backwards: backwards)
    }
    private func performFind(query: String, backwards: Bool) {
        findToken += 1
        let token = findToken
        let page = active
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        Task { @MainActor [weak self] in
            let found: Bool
            do {
                let result = try await page.web.find(query, configuration: configuration)
                found = result.matchFound
            } catch {
                found = false
            }
            guard let self, token == self.findToken, page === self.active else { return }
            self.findState.result(found: found)
            self.findBar.setStatus(self.findState.status, found: found)
        }
    }
    private func closeFind() {
        findToken += 1
        findBar.isHidden = true
        findState.resetResult()
        findBar.setStatus(nil)
        findContextURL = nil
        needsLayout = true
        if findBar.isEditing(in: window) { window?.makeFirstResponder(web) }
    }
    private func setZoom(_ value: PrismWebZoom) {
        active.setZoom(PrismWebZoom(value.value))
        refresh()
    }
    private func stepZoom(_ direction: Int) {
        setZoom(active.zoom.stepped(direction))
    }

    func applyLook(_ style: Paint) {
        paint = style
        layer?.backgroundColor = style.solid.cgColor
        layer?.borderColor = style.line.cgColor
        layer?.borderWidth = isPrism || isCanvas ? 0 : 1
        layer?.cornerRadius = isPrism || isCanvas ? 0 : 15
        banner.layer?.backgroundColor = style.panel.cgColor
        banner.layer?.cornerRadius = isCanvas ? 4 : 9
        track.layer?.backgroundColor = style.accent.cgColor
        hint.textColor = style.secondary
        hint.font = isCanvas ? Prism.font(13) : .systemFont(ofSize: 13)
        address.textColor = style.text
        address.font = isCanvas ? Prism.font(12.5, .medium) : .systemFont(ofSize: 12.5, weight: .medium)
        address.placeholderString = isCanvas ? L("localhost:3000 или https://…", "localhost:3000 or https://…") : "localhost:3000"
        emblem.contentTintColor = style.accent
        noticeBox.layer?.backgroundColor = style.panel.cgColor
        noticeBox.layer?.cornerRadius = 6
        noticeText.textColor = style.secondary
        noticeText.font = Prism.font(12)
        rule.layer?.backgroundColor = style.line.cgColor
        if isPrism && !isCanvasLab {
            rule.layer?.backgroundColor = PrismChrome.hair.cgColor
            controls.layer?.backgroundColor = PrismChrome.bar.cgColor
            banner.layer?.backgroundColor = PrismChrome.rail.cgColor
            banner.layer?.cornerRadius = 5
            address.font = .monospacedSystemFont(ofSize:11.5,weight:.regular)
            address.alignment = .center
            address.textColor = PrismChrome.secondary
        }
        findBar.applyLook(style, canvas: isCanvas)
        tools.forEach { $0.removeFromSuperview() }
        zoomControl?.removeFromSuperview()
        zoomControl = nil
        backTool = nil
        forwardTool = nil
        reloadTool = nil
        classicExternalTool = nil
        if isCanvas {
            let items: [(String, String, () -> Void)] = [
                ("chevron.left",L("Назад", "Back"),{ [weak self] in self?.web.goBack() }),
                ("chevron.right",L("Вперёд", "Forward"),{ [weak self] in self?.web.goForward() }),
                ("arrow.clockwise",L("Обновить или остановить   ⌘R", "Reload or stop   ⌘R"),{ [weak self] in self?.reload() }),
                ("magnifyingglass",L("Найти на странице   ⌘F", "Find on page   ⌘F"),{ [weak self] in self?.findInPage() }),
                ("plus",L("Новая вкладка", "New tab"),{ [weak self] in self?.newTab() }),
                ("xmark",L("Закрыть браузер", "Close browser"),{ [weak self] in self?.closeCanvas() })
            ]
            tools = items.map { Tool($0.0, $0.1, style.text, size: 13, action: $0.2) }
            tools.forEach { controls.addSubview($0) }
            let control = PrismWebZoomControl(style: style, zoom: active.zoom,
                enabled: active.lastURL != nil || active.web.url != nil || active.web.isLoading)
            control.onStep = { [weak self] direction in self?.stepZoom(direction) }
            control.onSelect = { [weak self] value in self?.setZoom(PrismWebZoom(value)) }
            controls.addSubview(control)
            zoomControl = control
        } else {
            let items: [(String, String, () -> Void)] = [
                ("chevron.left",L("Назад", "Back"),{ [weak self] in self?.web.goBack() }),
                ("chevron.right",L("Вперёд", "Forward"),{ [weak self] in self?.web.goForward() }),
                ("arrow.clockwise",L("Обновить или остановить   ⌘R", "Reload or stop   ⌘R"),{ [weak self] in self?.reload() }),
                ("plus",L("Новая вкладка", "New tab"),{ [weak self] in self?.newTab() }),
                ("safari",L("Открыть в браузере Mac", "Open in browser on Mac"),{ [weak self] in
                    if let self, let url = self.active.failure != nil ? self.active.lastURL : self.web.url { self.external(url) }
                }),
                ("rectangle.split.2x1",L("Ширина браузера", "Browser width"),{ [weak self] in self?.sizes() }),
                ("sidebar.right",L("Скрыть браузер   ⌥⌘B", "Hide browser   ⌥⌘B"),{ [weak self] in self?.host?.toggleBrowser() })
            ]
            tools = items.map { Tool($0.0, $0.1, style.text, size: 13, action: $0.2) }
            tools.forEach { controls.addSubview($0) }
        }
        if isPrism && !isCanvasLab {tools.forEach {$0.styleToolbar()}}
        if tools.indices.contains(0) { backTool = tools[0] }
        if tools.indices.contains(1) { forwardTool = tools[1] }
        if tools.indices.contains(2) { reloadTool = tools[2] }
        if !isCanvas, tools.indices.contains(4) { classicExternalTool = tools[4] }
        labels = []
        previousTab = -1
        refresh()
    }
    private func updateNotice() {
        let visible = isCanvas && notice != nil && prompt.isHidden
        noticeBox.isHidden = !visible
        if let notice, noticeText.stringValue != notice {
            noticeText.stringValue = notice
        }
    }
    private var refreshPending = false
    fileprivate func scheduleRefresh() {
        guard !refreshPending else {return}
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.refreshPending else {return}
            self.refresh()
        }
    }

    func refresh() {
        refreshPending = false
        let failure = active.failure
        let url = failure != nil ? active.lastURL : web.url ?? active.lastURL
        if address.currentEditor() == nil { address.stringValue = url?.absoluteString ?? "" }
        address.toolTip = notice ?? url?.absoluteString
        backTool?.isEnabled = web.canGoBack
        forwardTool?.isEnabled = web.canGoForward
        reloadTool?.image = glyph(web.isLoading ? "xmark" : "arrow.clockwise",size:13)
        classicExternalTool?.isEnabled = url != nil
        let empty = url == nil && !web.isLoading
        prompt.isHidden = !empty && failure == nil
        web.isHidden = !prompt.isHidden
        hint.stringValue = notice ?? failure ?? (isCanvas
            ? L("Введи localhost и порт или адрес сайта.", "Enter localhost and a port, or a site address.")
            : L("Введи localhost и порт или открой ссылку из терминала.", "Enter localhost and a port, or open a link from the terminal."))
        track.isHidden = !web.isLoading
        zoomControl?.update(active.zoom, enabled: !empty || web.isLoading)
        if !findBar.isHidden {
            if findContextURL == nil {
                findContextURL = url
            } else if findContextURL != url {
                findContextURL = url
                resetFind()
            }
        } else {
            findContextURL = nil
        }
        updateNotice()
        let updated = pages.map { $0.web.title.flatMap { $0.isEmpty ? nil : $0 } ?? $0.lastURL?.absoluteString ?? L("Новая вкладка", "New tab") }
        if updated != labels || previousTab != selected {
            // A tab's controls belong to a slot. Keep them across title and
            // selection changes, including redirects and background page loads.
            if previousTab != selected { scrollSelection = true }
            if updated.count != tabs.count || previousTab == -1 {
                tabBar.clear()
                tabs = []
                for i in updated.indices {
                    let button = NSButton(title: updated[i], target:self, action:#selector(pick(_:)))
                    button.tag = i
                    button.isBordered = false
                    button.alignment = .left
                    button.cell?.lineBreakMode = .byTruncatingTail
                    button.wantsLayer = true
                    button.layer?.cornerRadius = isCanvas ? 5 : 8
                    let x = Tool("xmark",L("Закрыть вкладку", "Close tab"),paint.secondary,size:10) { [weak self] in self?.closeTab(i) }
                    tabBar.add(button,x)
                    tabs.append(button)
                }
                labels = []
            }
            for (i, label) in updated.enumerated() {
                if labels.indices.contains(i), labels[i] == label, i != selected, i != previousTab {continue}
                let button = tabs[i]
                if button.title != label {button.title = label}
                button.font = isCanvas
                    ? Prism.font(12, (i == selected ? .semibold : .regular))
                    : .systemFont(ofSize:12, weight:i == selected ? .semibold : .regular)
                button.contentTintColor = i == selected ? paint.text : paint.secondary
                button.toolTip = label
                button.layer?.backgroundColor = i == selected ? paint.selection.cgColor : nil
            }
            labels = updated
            previousTab = selected
        }
        needsLayout = true
    }
    @objc private func pick(_ sender: NSButton) { select(sender.tag) }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 0 else { return }
        if isCanvas {
            layoutCanvas(w, h)
            return
        }
        let y: CGFloat = tabs.count > 1 ? 35 : 0
        tabScroll.isHidden = tabs.count < 2
        tabScroll.frame = CGRect(x:0,y:4,width:w,height:31)
        let tw = max(125,floor((w-12) / CGFloat(max(1,tabs.count))))
        tabBar.frame = CGRect(x:0,y:0,width:max(w,tw*CGFloat(tabs.count)+12),height:31)
        for (i, button) in tabs.enumerated() {
            let x = 6 + tw * CGFloat(i)
            button.frame = CGRect(x:x,y:1,width:max(1,tw-25),height:29)
            tabBar.subviews[2*i+1].frame = CGRect(x:x+tw-25,y:4,width:23,height:23)
        }
        if scrollSelection {
            tabBar.scrollToVisible(CGRect(x:CGFloat(selected)*tw,y:0,width:tw+9,height:29))
            scrollSelection = false
        }
        controls.frame = CGRect(x:0,y:y,width:w,height:43)
        let step: CGFloat = w > 430 ? 31 : 26
        for (i,t) in tools.enumerated() {
            let x = i < 3 ? 5 + CGFloat(i)*step : w-5-CGFloat(7-i)*step
            t.frame = CGRect(x:x,y:7,width:step,height:29)
        }
        let left = 9 + step*3
        banner.frame = CGRect(x:left,y:7,width:max(1,w-left-4*step-9),height:29)
        address.frame = banner.frame.insetBy(dx:8,dy:6)
        let controlsBottom = y + 43
        if findBar.isHidden {
            findBar.frame = .zero
        } else {
            findBar.frame = CGRect(x:0,y:controlsBottom,width:w,height:PrismWebLayout.findHeight)
        }
        let top = controlsBottom + (findBar.isHidden ? 0 : PrismWebLayout.findHeight)
        content.frame = CGRect(x:0, y:top, width:w,height:max(1,h-top))
        web.frame = content.bounds
        prompt.frame = content.bounds
        let midY = prompt.bounds.midY
        emblem.frame = CGRect(x:w/2-22,y:midY-46,width:44,height:38)
        let width = min(276,w-50)
        hint.frame = CGRect(x:(w-width)/2,y:midY+4,width:width,height:60)
        track.frame = CGRect(x:0,y:controlsBottom-2,width:w*web.estimatedProgress,height:2)
        rule.isHidden = true
    }

    private func layoutCanvas(_ w: CGFloat, _ h: CGFloat) {
        let layout = PrismWebLayout(width: w)
        let single = !isCanvasLab && tabs.count == 1
        tabScroll.isHidden = single
        tabScroll.frame = CGRect(x:0,y:2,width:w,height:31)
        let count = max(1, tabs.count)
        let tw = layout.tabWidth(count: count)
        tabBar.frame = CGRect(x:0,y:0,width:max(w,tw*CGFloat(count)+12),height:31)
        for (i, button) in tabs.enumerated() {
            let x = 6 + tw * CGFloat(i)
            button.frame = CGRect(x:x,y:1,width:max(1,tw-25),height:29)
            if i*2+1 < tabBar.subviews.count {
                tabBar.subviews[2*i+1].frame = CGRect(x:x+tw-25,y:4,width:23,height:23)
            }
        }
        if scrollSelection {
            tabBar.scrollToVisible(CGRect(x:CGFloat(selected)*tw,y:0,width:tw+9,height:29))
            scrollSelection = false
        }
        controls.frame = CGRect(x:0,y:single ? 0 : PrismWebLayout.tabRowHeight,width:w,height:PrismWebLayout.toolbarHeight)
        let leftFrames = layout.leftTools
        let leftTools = Array(tools.prefix(3))
        for (i, tool) in leftTools.enumerated() where i < leftFrames.count {
            tool.frame = leftFrames[i]
        }
        let rightFrames = layout.rightTools
        let rightTools = Array(tools.dropFirst(3).prefix(3))
        for (i, tool) in rightTools.enumerated() where i < rightFrames.count {
            tool.frame = rightFrames[i]
        }
        zoomControl?.isHidden = !layout.showsZoom
        if let zoomControl, let zoomFrame = layout.zoomFrame {
            zoomControl.frame = zoomFrame
        }
        banner.frame = layout.bannerFrame
        address.frame = banner.frame.insetBy(dx:8,dy:6)
        let headerBottom = controls.frame.maxY
        let findVisible = !findBar.isHidden
        if findVisible {
            findBar.frame = CGRect(x:0,y:headerBottom,width:w,height:PrismWebLayout.findHeight)
        } else {
            findBar.frame = .zero
        }
        let top = headerBottom + (findVisible ? PrismWebLayout.findHeight : 0)
        content.frame = CGRect(x:0,y:top,width:w,height:max(1,h-top))
        web.frame = content.bounds
        prompt.frame = content.bounds
        let midY = prompt.bounds.midY
        emblem.frame = CGRect(x:w/2-22,y:midY-46,width:44,height:38)
        let width = min(276,w-50)
        hint.frame = CGRect(x:(w-width)/2,y:midY+4,width:width,height:60)
        if !noticeBox.isHidden {
            let textWidth = ceil(noticeText.intrinsicContentSize.width)
            let boxWidth = min(w-24, max(120, textWidth+24))
            noticeBox.frame = CGRect(x:floor((w-boxWidth)/2),y:10,width:boxWidth,height:28)
            noticeText.frame = CGRect(x:12,y:6,width:max(1,boxWidth-24),height:16)
        }
        track.frame = CGRect(x:0,y:headerBottom-2,width:w*web.estimatedProgress,height:2)
        rule.isHidden = false
        rule.frame = CGRect(x:0,y:headerBottom-1,width:w,height:1)
    }
}

final class PaneDivider: Surface {
    var changed: ((CGPoint, Bool) -> Void)?
    var reset: (() -> Void)?
    var vertical = true { didSet { if vertical != oldValue { window?.invalidateCursorRects(for: self) } } }
    var color = NSColor.secondaryLabelColor
    private var tracking: NSTrackingArea?
    private var inside = false { didSet { needsDisplay = true } }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        super.updateTrackingAreas()
        let area = NSTrackingArea(rect:.zero, options:[.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect], owner:self)
        addTrackingArea(area)
        tracking = area
    }
    override func draw(_ dirtyRect: NSRect) {
        if isPrism {
            let width = inside ? 1 : 1/max(1,window?.backingScaleFactor ?? 1)
            NSColor(white:inside ? 0.7 : 0.23,alpha:1).setFill()
            if vertical {
                NSRect(x:floor(bounds.midX), y:4, width:width, height:max(0,bounds.height-8)).fill()
            } else {
                NSRect(x:4, y:floor(bounds.midY), width:max(0,bounds.width-8), height:width).fill()
            }
            return
        }
        let grip = vertical ? NSRect(x:bounds.midX-1.5,y:bounds.midY-26,width:3,height:52) :
                              NSRect(x:bounds.midX-26,y:bounds.midY-1.5,width:52,height:3)
        color.withAlphaComponent(inside ? 0.95 : 0.33).setFill()
        NSBezierPath(roundedRect:grip,xRadius:1.5,yRadius:1.5).fill()
    }
    override func mouseEntered(with event: NSEvent) { inside = true }
    override func mouseExited(with event: NSEvent) { inside = false }
    private var moved = false
    override func mouseDown(with event: NSEvent) {
        moved = false
        if event.clickCount == 2 { reset?() }
    }
    override func mouseDragged(with event: NSEvent) {
        moved = true
        changed?(event.locationInWindow,false)
    }
    override func mouseUp(with event: NSEvent) {
        if moved { changed?(event.locationInWindow,true) }
        moved = false
    }
}

extension Host {
    var browser: Browser? { browsers[location] }
    func revealBrowser() -> Browser? {
        guard location != .overview, !current.order.isEmpty else { return nil }
        let panel = browser ?? Browser(host:self)
        browsers[location] = panel
        if !panel.shown || panel.superview == nil {
            panel.shown = true
            root.load(self)
            root.layoutSubtreeIfNeeded()
            enter(panel,from:CGPoint(x:10,y:0))
        }
        return panel
    }
    func browse(_ url: URL) {
        guard WebAddress.local(url) else { return }
        if let lab = window.canvas,lab.onDesk,!isCanvasLab {lab.openBrowser()?.visit(url); return}
        revealBrowser()?.visit(url)
    }
    func openExternalLink(_ url: URL) {
        guard WebAddress.parse(url.absoluteString) != nil, !WebAddress.local(url) else { return }
        if let lab = window.canvas,lab.onDesk,!isCanvasLab {lab.openBrowser()?.visitExternal(url); return}
        revealBrowser()?.visitExternal(url)
    }
    func openTerminalLink(_ url: URL, remote:RemoteTarget?, openExternally:@escaping (URL) -> Void) {
        guard WebAddress.parse(url.absoluteString) != nil else { return }
        switch options.linkDestination(for:url) {
        case .nekyia:
            if WebAddress.local(url) {
                if let remote { browse(url,via:remote) } else { browse(url) }
            } else {
                openExternalLink(url)
            }
        case .macBrowser:
            if WebAddress.local(url), let remote {
                browse(url,via:remote,openExternally:openExternally)
            } else {
                openExternally(url)
            }
        }
    }
    func editAddress() {
        if let lab = window.canvas,lab.onDesk,!isCanvasLab { _ = lab.openBrowser(address:true);return }
        revealBrowser()?.focusAddress()
    }
    func toggleBrowser() {
        if let lab = window.canvas,lab.onDesk,!isCanvasLab { _ = lab.openBrowser(address:true);return }
        if let browser, browser.shown {
            browser.shown = false
            root.load(self)
            if let id = current.focus { _ = window.makeFirstResponder(windows[id]?.term) }
        } else { editAddress() }
    }
    func closeBrowser(_ panel: Browser) {
        guard panel === browser else { return }
        if panel.shown { toggleBrowser() }
        browsers[location] = nil
        pruneTunnels()
    }
}
