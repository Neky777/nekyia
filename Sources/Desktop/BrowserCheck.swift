import AppKit
import WebKit
import Network
import LabTerm

// Loopback only. No connection to an existing development server, external
// browser, user profile or production website is needed for --check-desktop.
@MainActor
extension Host {
    func checkBrowser(_ pane: SessionView) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label:"art.nekyia.browser-test")
        listener.newConnectionHandler = { channel in
            channel.start(queue:queue)
            channel.receive(minimumIncompleteLength:1,maximumLength:8192) { _,_,_,_ in
                let page = "<title>NEKYIA test</title><style>body{background:#232529;color:#eee;font:24px system-ui}</style><p>Loopback</p>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n" + page
                channel.send(content:Data(response.utf8),completion:.contentProcessed { _ in channel.cancel() })
            }
        }
        listener.start(queue:queue)
        defer { listener.cancel() }
        for _ in 0..<40 {
            if let port = listener.port, port.rawValue > 0 { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        guard let port = listener.port, let url = URL(string:"http://127.0.0.1:\(port.rawValue)/test?q=1#top") else {
            throw ProjectCreation.Issue("loopback server")
        }
        let before = current, id = pane.shellPid, location = self.location
        guard NSImage(named:"Syzygy") != nil, NSImage(named:"Desktop") != nil else { throw ProjectCreation.Issue("brand assets") }
        let request = TerminalLinkRequest(link:url.absoluteString,params:[:],isExplicit:true)
        guard WebAddress.local(url) else { throw ProjectCreation.Issue("loopback parsing") }
        guard WebAddress.parse(url.absoluteString) != nil else { throw ProjectCreation.Issue("scheme parsing \(url.absoluteString)") }
        guard request.isAllowedByDefaultPolicy(url.absoluteString) else { throw ProjectCreation.Issue("terminal policy") }
        let term = pane.term
        func pointer(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            let position = term.convert(NSPoint(x:x, y:term.bounds.maxY - term.motionCellHeight * 0.5), to:nil)
            guard let event = NSEvent.mouseEvent(with:type,location:position,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                context:nil,eventNumber:0,clickCount:1,pressure:1) else { throw ProjectCreation.Issue("mouse event") }
            return event
        }
        // Exercise an actual implicit URL and OSC 8 label in the display grid.
        // Keep the temporary display separate from the shell's primary buffer.
        term.feed(text:"\u{1b}[?1049h\u{1b}[2J\u{1b}[H" + url.absoluteString)
        let down = try pointer(.leftMouseDown,x:18)
        guard term.linkUnderPointer(down)?.link == url.absoluteString else { throw ProjectCreation.Issue("implicit URL hit") }
        term.mouseDown(with:down)
        term.mouseDragged(with:try pointer(.leftMouseDragged,x:98))
        term.mouseUp(with:try pointer(.leftMouseUp,x:98))
        guard !(term.getSelection() ?? "").isEmpty, self.browser == nil else { throw ProjectCreation.Issue("link drag selection") }
        term.feed(text:"\u{1b}[2J\u{1b}[H\u{1b}[?1000h\u{1b}]8;;\(url.absoluteString)\u{7}Open website\u{1b}]8;;\u{7}")
        guard term.linkUnderPointer(down)?.isExplicit == true else { throw ProjectCreation.Issue("OSC 8 hit") }
        term.mouseDown(with:down)
        term.mouseUp(with:try pointer(.leftMouseUp,x:18))
        term.feed(text:"\u{1b}[?1000l\u{1b}[?1049l")
        guard self.browser != nil else { throw ProjectCreation.Issue("browser not created") }
        guard let browser, browser === root.browser else { throw ProjectCreation.Issue("inline terminal link") }
        for _ in 0..<100 {
            if browser.web.title == "NEKYIA test" && !browser.web.isLoading { break }
            try await Task.sleep(for:.milliseconds(80))
        }
        guard browser.web.title == "NEKYIA test" && browser.web.url?.port == Int(port.rawValue) else {
            throw ProjectCreation.Issue("WebKit loopback navigation")
        }
        let original = browser.web
        browser.resize(0.8)
        root.layoutSubtreeIfNeeded()
        let width = root.stage.bounds.width + browser.bounds.width
        guard abs(width*0.8 - browser.bounds.width) <= 1 else { throw ProjectCreation.Issue("80 percent layout") }
        browser.newTab()
        guard browser.count == 2, original !== browser.web else { throw ProjectCreation.Issue("new web tab") }
        try capture("browser")
        browser.closeTab()
        guard let next = URL(string:"http://127.0.0.1:\(port.rawValue)/second"),
              let another = URL(string:"http://127.0.0.1:\(port.rawValue)/third") else {
            throw ProjectCreation.Issue("loopback tabs")
        }
        let previousMode = options.newLocalTab
        options.newLocalTab = false
        browse(next)
        guard browser.web === original && browser.count == 1 else { throw ProjectCreation.Issue("reuse active tab") }
        options.newLocalTab = true
        browse(another)
        guard browser.web !== original && browser.count == 2 else { throw ProjectCreation.Issue("open separate tab") }
        browse(another)
        guard browser.count == 2 else { throw ProjectCreation.Issue("duplicate link") }
        browser.closeTab()
        options.newLocalTab = previousMode
        show(.overview)
        guard root.browser == nil else { throw ProjectCreation.Issue("browser leaked into overview") }
        show(location)
        guard root.browser === browser, browser.web === original else { throw ProjectCreation.Issue("page identity") }
        toggleBrowser()
        root.layoutSubtreeIfNeeded()
        guard !browser.shown, current == before, id == pane.shellPid, pane.available,
              window.firstResponder === pane.term else { throw ProjectCreation.Issue("browser PTY retention") }
        closeBrowser(browser)
        print("Syzygy, terminal link, WebKit localhost, 80% width, tabs and project restore OK.")
        let routedURL = URL(string:"http://127.0.0.1:\(port.rawValue)/canvas")!
        var routed: URL?
        var closed = false
        let canvas = Browser(host:self)
        canvas.canvasProjectID = UUID()
        canvas.canvasRoute = { url in
            routed = url
            canvas.visit(url)
        }
        canvas.canvasClose = { closed = true }
        canvas.frame = CGRect(x:0,y:0,width:480,height:360)
        root.addSubview(canvas)
        defer {
            canvas.removeFromSuperview()
            _ = window.makeFirstResponder(pane.term)
        }
        canvas.layoutSubtreeIfNeeded()
        guard canvas.isCanvas, canvas.count == 1 else { throw ProjectCreation.Issue("canvas browser") }
        canvas.focusAddress()
        if let editor = window.firstResponder as? NSTextView {
            editor.selectAll(nil)
            editor.insertText(routedURL.absoluteString, replacementRange:NSRange(location:NSNotFound,length:0))
        }
        _ = window.makeFirstResponder(nil)
        canvas.submit()
        guard routed == routedURL else { throw ProjectCreation.Issue("canvas address route") }
        for _ in 0..<100 {
            if canvas.web.title == "NEKYIA test" && !canvas.web.isLoading { break }
            try await Task.sleep(for:.milliseconds(80))
        }
        guard canvas.web.title == "NEKYIA test" else { throw ProjectCreation.Issue("canvas WebKit loopback") }
        canvas.findInPage()
        guard window.firstResponder is NSTextView else { throw ProjectCreation.Issue("canvas find focus") }
        canvas.newTab()
        guard canvas.count == 2 else { throw ProjectCreation.Issue("canvas new tab") }
        canvas.closeTab()
        guard canvas.count == 1 else { throw ProjectCreation.Issue("canvas close tab") }
        canvas.closeTab()
        guard closed, self.browser == nil else { throw ProjectCreation.Issue("canvas close callback") }
        canvas.web.stopLoading()
        print("Canvas browser 480pt, local route, tabs, find and close OK.")
    }
}
