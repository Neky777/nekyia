import AppKit
import WebKit
import ImageIO
import UniformTypeIdentifiers

struct RenderFailure: Error {
    let message: String
}

struct PixelImage {
    let cgImage: CGImage

    var width: Int { cgImage.width }
    var height: Int { cgImage.height }

    func resized(width: Int, height: Int) -> PixelImage? {
        guard width > 0, height > 0 else { return nil }
        if width == self.width && height == self.height { return self }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: info) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let output = context.makeImage() else { return nil }
        return PixelImage(cgImage: output)
    }

    func pngData() -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    func encodedPNG(maxBytes: Int) -> Data? {
        let originalWidth = width
        let originalHeight = height
        var scale = 0.9
        if let first = pngData() {
            if first.count <= maxBytes { return first }
            let estimate = sqrt(Double(maxBytes) / Double(first.count)) * 0.9
            if estimate < scale {
                scale = max(0.05, estimate)
            }
        }
        var lastWidth = originalWidth
        var lastHeight = originalHeight
        for _ in 0..<120 {
            var nextWidth = max(1, Int((Double(originalWidth) * scale).rounded(.down)))
            var nextHeight = max(1, Int((Double(originalHeight) * scale).rounded(.down)))
            if nextWidth == lastWidth && nextHeight == lastHeight {
                if nextWidth > 1 {
                    nextWidth -= 1
                } else if nextHeight > 1 {
                    nextHeight -= 1
                }
            }
            lastWidth = nextWidth
            lastHeight = nextHeight
            if let resized = resized(width: nextWidth, height: nextHeight),
               let data = resized.pngData(),
               data.count <= maxBytes {
                return data
            }
            if nextWidth == 1 && nextHeight == 1 {
                return nil
            }
            scale *= 0.88
        }
        return nil
    }
}

final class OffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class ArtRenderer: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let plan: RenderPlan
    private let web: WKWebView
    private let window: NSWindow
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var loadFinished = false

    init(plan: RenderPlan) {
        self.plan = plan
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        if #available(macOS 14.0, *) {configuration.preferences.inactiveSchedulingPolicy = .none}
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.suppressesIncrementalRendering = false
        configuration.userContentController = WKUserContentController()

        let size = NSSize(width: plan.viewportWidth, height: plan.viewportHeight)
        let webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        self.web = webView

        // WebKit suspends requestAnimationFrame in hidden/offscreen windows.
        // Keep an invisible, non-key, mouse-transparent window on screen so
        // WebGL and JS frames advance without showing UI or taking focus.
        let screenFrame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(x: screenFrame.minX, y: screenFrame.maxY - size.height)
        let offscreen = OffscreenWindow(contentRect: NSRect(origin: origin, size: size),
                                        styleMask: [.borderless],
                                        backing: .buffered,
                                        defer: false)
        self.window = offscreen
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.underPageBackgroundColor = .black

        offscreen.isReleasedWhenClosed = false
        offscreen.backgroundColor = .clear
        offscreen.isOpaque = false
        offscreen.alphaValue = 0.0
        offscreen.hasShadow = false
        offscreen.ignoresMouseEvents = true
        offscreen.isMovable = false
        offscreen.animationBehavior = .none
        offscreen.collectionBehavior = [.ignoresCycle, .transient, .fullScreenNone, .stationary]
        offscreen.isExcludedFromWindowsMenu = true
        offscreen.contentView = webView
        webView.frame = NSRect(origin: .zero, size: size)
        offscreen.setFrameOrigin(origin)
        offscreen.orderFrontRegardless()
    }

    func render() async throws -> Data {
        defer { cleanup() }
        do {
            try await loadPage()
            let settled = try await callString("return await window.__nekyiaSettle();")
            guard settled == "ok" else {
                throw RenderFailure(message: Self.message(for: settled))
            }
            if plan.delayMs > 0 {
                let nanos = UInt64((plan.delayMs * 1_000_000).rounded())
                try await Task.sleep(nanoseconds: nanos)
            }
            if let time = plan.timeMs {
                let sought = try await callString("return await window.__nekyiaSeek(ms);",
                                                  arguments: ["ms": time])
                guard sought == "ok" else {
                    throw RenderFailure(message: "animation seek failed")
                }
            }
            let painted = try await callString("return await window.__nekyiaPaint(elapsed);",
                                               arguments: ["elapsed": plan.timeMs == nil ? plan.delayMs : -1])
            guard painted == "ok" else {
                throw RenderFailure(message: "render failed")
            }
            if CommandLine.arguments.dropFirst().first == "--check-document" {
                let report = try await callString("""
                  const frame = document.querySelector("iframe");
                  if (!frame) throw new Error("Document missing");
                  return await new Promise((resolve, reject) => {
                    const timer = setTimeout(() => reject(new Error("Document timeout")), 3200);
                    window.addEventListener("message", function receive(event) {
                      if (event.source !== frame.contentWindow || event.data?.type !== "nekyia:report") return;
                      window.removeEventListener("message", receive);
                      clearTimeout(timer);
                      const {height, issues} = event.data;
                      resolve(JSON.stringify({height, issues:issues.slice(0,128), truncated:issues.length > 128}));
                    });
                    frame.contentWindow.postMessage({type:"nekyia:check"}, "*");
                  });
                  """)
                guard report.utf8.count <= 256 * 1024 else { throw RenderFailure(message: "Report too large") }
                return Data(report.utf8)
            }
            let image = try await snapshot()
            guard let png = image.encodedPNG(maxBytes: ArtRenderLimits.maxPNGBytes) else {
                throw RenderFailure(message: "PNG encoding failed")
            }
            return png
        } catch let error as RenderFailure {
            throw error
        } catch {
            throw RenderFailure(message: "render failed")
        }
    }

    private func loadPage() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.loadContinuation = continuation
            self.web.loadHTMLString(self.plan.html, baseURL: nil)
        }
    }

    private func finishLoad(_ result: Result<Void, Error>) {
        guard !loadFinished else { return }
        loadFinished = true
        let continuation = loadContinuation
        loadContinuation = nil
        continuation?.resume(with: result)
    }

    private func callString(_ body: String, arguments: [String: Any] = [:]) async throws -> String {
        let value: Any
        do {
            value = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any, Error>) in
                self.web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                    switch result {
                    case .success(let resultValue):
                        continuation.resume(returning: resultValue)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch {
            throw RenderFailure(message: "render failed")
        }
        return (value as? String) ?? ""
    }

    private func snapshot() async throws -> PixelImage {
        let full = CGRect(x: 0, y: 0, width: plan.viewportWidth, height: plan.viewportHeight)
        let rect = plan.snapshotRect ?? full
        for attempt in 0..<2 {
            do {
                let image: NSImage = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSImage, Error>) in
                    let configuration = WKSnapshotConfiguration()
                    configuration.rect = rect
                    configuration.afterScreenUpdates = true
                    self.web.takeSnapshot(with: configuration) { snapshotImage, _ in
                        if let snapshotImage {
                            continuation.resume(returning: snapshotImage)
                        } else {
                            continuation.resume(throwing: RenderFailure(message: "snapshot failed"))
                        }
                    }
                }
                if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let source = PixelImage(cgImage: cgImage)
                    guard let target = source.resized(width: plan.outputWidth, height: plan.outputHeight) else {
                        throw RenderFailure(message: "snapshot failed")
                    }
                    return target
                }
            } catch let error as RenderFailure {
                if attempt == 1 { throw error }
            } catch {
                if attempt == 1 { throw RenderFailure(message: "snapshot failed") }
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        throw RenderFailure(message: "snapshot failed")
    }

    private func cleanup() {
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        window.orderOut(nil)
        window.close()
    }

    private static func message(for code: String) -> String {
        switch code {
        case "image_load":
            return "card image failed to load"
        case "frame_load", "frame_settle":
            return "card HTML failed to render"
        case "frame_seek":
            return "animation seek failed"
        default:
            return "render failed"
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoad(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !loadFinished {
            finishLoad(.failure(RenderFailure(message: "render failed")))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !loadFinished {
            finishLoad(.failure(RenderFailure(message: "render failed")))
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if !loadFinished {
            finishLoad(.failure(RenderFailure(message: "render failed")))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url?.absoluteString ?? ""
        let isMain = navigationAction.targetFrame?.isMainFrame == true
        if isMain {
            if !loadFinished && (url == "about:blank" || url.isEmpty) {
                decisionHandler(.allow)
                return
            }
        } else if navigationAction.targetFrame != nil && (url == "about:srcdoc" || url == "about:blank") {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(false)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        completionHandler(nil)
    }
}
