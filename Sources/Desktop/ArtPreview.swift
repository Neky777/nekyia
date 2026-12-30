import AppKit
import WebKit

/// One renderer per open canvas. The board owns the bounded result cache.
@MainActor
final class ArtPreview: NSObject, WKNavigationDelegate {
    private struct Job {
        let card: ArtCard
        var replies: [@MainActor (String) -> Void]
    }

    private var jobs: [Job] = []
    private var web: WKWebView?
    private var panel: NSPanel?
    private var timeout: Task<Void, Never>?
    private var shellLoaded = false
    private var frameRequested = false

    func request(_ card: ArtCard, completion: @escaping @MainActor (String) -> Void) {
        guard card.kind == "html", (160...2400).contains(card.width),
              (160...2400).contains(card.height), card.content.utf8.count <= ArtStore.maxContentBytes
        else { completion(""); return }

        if let i = jobs.firstIndex(where: { $0.card.id == card.id }) {
            guard jobs[i].replies.count < 8 else { completion(""); return }
            jobs[i].replies.append(completion)
            return
        }
        guard jobs.count < 8 else { completion(""); return }
        jobs.append(Job(card: card, replies: [completion]))
        startNext()
    }

    func cancel() {
        jobs.removeAll()
        tearDown()
    }

    isolated deinit { tearDown() }

    private func startNext() {
        guard web == nil, let card = jobs.first?.card else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.inactiveSchedulingPolicy = .none
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        // ICE gathering is independent of connect-src. No app handlers or
        // user scripts from the board are installed in this web view.
        config.userContentController.addUserScript(WKUserScript(source: """
            for (const name of ['RTCPeerConnection','webkitRTCPeerConnection']) {
              Object.defineProperty(window,name,{value:undefined,configurable:false,writable:false})
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))

        let scale = min(1, 480.0 / Double(max(card.width, card.height)))
        let size = NSSize(width: (Double(card.width) * scale).rounded(),
                          height: (Double(card.height) * scale).rounded())
        let view = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        web = view
        view.navigationDelegate = self
        view.underPageBackgroundColor = .black
        view.allowsLinkPreview = false

        // As in nekyia-render, give WebKit a backing surface for animation
        // frames and WebGL without showing UI or taking keyboard focus.
        let surface = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel = surface
        surface.isReleasedWhenClosed = false
        surface.isExcludedFromWindowsMenu = true
        surface.ignoresMouseEvents = true
        surface.hasShadow = false
        surface.alphaValue = 0
        surface.animationBehavior = .none
        surface.collectionBehavior = [.ignoresCycle, .transient, .fullScreenNone, .stationary]
        surface.contentView = view
        surface.orderBack(nil)

        timeout = Task { [weak self, weak view] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            if let view { self?.finish(view, "") }
        }
        view.loadHTMLString(Self.shell, baseURL: nil)
    }

    private static let shell = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; frame-src about:; worker-src 'none'; connect-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'">
        <style>body{margin:0;overflow:hidden;background:#000}iframe{display:block;border:0;transform-origin:0 0;pointer-events:none}</style>
        <body></body>
        """

    // Content arrives only as a structured argument. Keep the artwork's real
    // layout viewport even when the backing surface is thumbnail-sized.
    private static let install = """
        const frame=document.createElement('iframe')
        frame.setAttribute('sandbox','allow-scripts')
        frame.allow="camera 'none'; microphone 'none'; geolocation 'none'; clipboard-read 'none'; clipboard-write 'none'; display-capture 'none'; autoplay 'none'; fullscreen 'none'"
        frame.referrerPolicy='no-referrer'
        frame.width=w
        frame.height=h
        frame.style.transform='scale('+innerWidth/w+','+innerHeight/h+')'
        const loaded=new Promise(resolve=>frame.onload=()=>setTimeout(()=>resolve(true),160))
        frame.srcdoc=`<meta charset="utf-8"><meta http-equiv="x-dns-prefetch-control" content="off"><meta http-equiv="Content-Security-Policy" content="frame-src 'none'; child-src 'none'"><style>body{margin:0}</style>`+html
        document.body.append(frame)
        return await loaded
        """

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === web, !action.shouldPerformDownload else { decisionHandler(.cancel); return }
        let url = action.request.url?.absoluteString
        let main = action.targetFrame?.isMainFrame
        let shell = !shellLoaded && main == true && url == "about:blank"
        let frame = shellLoaded && !frameRequested && main == false && url == "about:srcdoc"
        if frame { frameRequested = true }
        decisionHandler(shell || frame ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web, !shellLoaded, let card = jobs.first?.card else { return }
        shellLoaded = true
        let args: [String: Any] = ["w": card.width, "h": card.height, "html": card.content]
        webView.callAsyncJavaScript(Self.install, arguments: args, in: nil, in: .page) {
            [weak self, weak webView] result in
            guard let self, let webView, webView === self.web else { return }
            guard case .success = result else { self.finish(webView, ""); return }
            let snapshot = WKSnapshotConfiguration()
            snapshot.afterScreenUpdates = true
            webView.takeSnapshot(with: snapshot) { [weak self, weak webView] image, _ in
                guard let self, let webView, webView === self.web else { return }
                self.finish(webView, Self.encode(image, size: webView.bounds.size))
            }
        }
    }

    // WebKit returns backing pixels on Retina displays. Encode exactly one
    // pixel per point, flattening transparent content against the canvas.
    private static func encode(_ image: NSImage?, size: CGSize) -> String {
        guard let source = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return "" }
        let rect = CGRect(origin: .zero, size: size)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(source, in: rect)
        guard let output = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: output).representation(using: .jpeg, properties: [.compressionFactor: 0.86])
        else { return "" }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(webView, "")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(webView, "")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(webView, "")
    }

    private func finish(_ view: WKWebView, _ result: String) {
        guard view === web else { return }
        let job = jobs.removeFirst()
        tearDown()
        for reply in job.replies { reply(result) }
        startNext()
    }

    private func tearDown() {
        timeout?.cancel()
        timeout = nil
        web?.navigationDelegate = nil
        web?.stopLoading()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        web = nil
        shellLoaded = false
        frameRequested = false
    }
}
