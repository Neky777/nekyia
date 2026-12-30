import AppKit

// The remote endpoint is fixed to loopback. The local ephemeral port binds
// exclusively on 127.0.0.1 and is owned by this browser's SSH process.
final class LoopbackTunnel: Sendable {
    let process: Process
    let port: Int
    let original: URL
    let key: String
    static func key(_ host: String, _ url: URL) -> String {
        let ipv6 = url.host?.contains(":") == true
        return host + (ipv6 ? "/6/" : "/4/") + String(url.port ?? (url.scheme == "https" ? 443 : 80))
    }
    init(target: RemoteTarget, url: URL) throws {
        guard target.valid, WebAddress.local(url), (1...65535).contains(url.port ?? 80) else { throw SSHIssue() }
        original = url
        key = Self.key(target.host,url)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr:inet_addr("127.0.0.1"))
        let fd = socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else { throw SSHIssue() }
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to:&address) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1) { bind(fd,$0,n) == 0 && getsockname(fd,$0,&n) == 0 }
        }
        close(fd)
        guard bound else { throw SSHIssue() }
        port = Int(address.sin_port.bigEndian)
        let remote = url.host?.contains(":") == true ? "[::1]" : "127.0.0.1"
        let dest = url.port ?? (url.scheme == "https" ? 443 : 80)
        process = try OpenSSH.process(target.host,forward:"127.0.0.1:\(port):\(remote):\(dest)")
        try process.run()
        for _ in 0..<200 {
            guard process.isRunning else { throw SSHIssue(L("SSH не разрешил проброс порта.", "SSH didn't allow port forwarding.")) }
            let test = socket(AF_INET,SOCK_STREAM,0)
            guard test >= 0 else { break }
            let ok = withUnsafePointer(to:&address) { p in
                p.withMemoryRebound(to:sockaddr.self,capacity:1) { connect(test,$0,n) == 0 }
            }
            close(test)
            if ok && process.isRunning { return }
            Thread.sleep(forTimeInterval:0.05)
        }
        if process.isRunning { process.terminate() }
        throw SSHIssue()
    }
    static func localURL(_ url: URL, port: Int) throws -> URL {
        guard var parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              WebAddress.local(url), (1...65535).contains(port) else { throw SSHIssue() }
        parts.host = "127.0.0.1"
        parts.port = port
        guard let value = parts.url else { throw SSHIssue() }
        return value
    }
    func rewrite(_ url: URL) throws -> URL {
        try Self.localURL(url,port:port)
    }
    deinit { if process.isRunning { process.terminate() } }
}

extension Host {
    func browse(_ url: URL, via target: RemoteTarget, destination:Browser? = nil,
                openExternally:((URL) -> Void)? = nil) {
        guard location != .overview, WebAddress.local(url) else { return }
        let whereOpened = location
        var panel = destination
        if panel == nil,openExternally == nil,let lab = window.canvas,lab.onDesk,!isCanvasLab {
            let owner = lab.projectID.flatMap(workspace.project).flatMap { $0.remote?.host == target.host ? $0.id : nil }
                ?? workspace.projects.first { $0.remote?.host == target.host }?.id
            guard let owner,let browser = lab.openBrowser(for:owner) else {return}
            panel = browser
        }
        if panel == nil, openExternally == nil {
            guard let browser = revealBrowser() else { return }
            panel = browser
        }
        // Scope order to one browser. A separate canvas or an external link
        // must not cancel the request on a different preview.
        let request = panel?.pendingNavigation.begin()
        func current() -> Bool {
            guard location == whereOpened else { return false }
            guard let panel, let request else { return openExternally != nil }
            return panel.window === window && panel.pendingNavigation.isCurrent(request) &&
                (panel.isCanvas ? window.canvas?.onDesk == true : panel === browser && panel.shown)
        }
        let key = LoopbackTunnel.key(target.host,url)
        let existing = tunnels[key]
        Task {
            do {
                let tunnel = try await Task.detached(priority:.userInitiated) {
                    if let existing, existing.process.isRunning { return existing }
                    return try LoopbackTunnel(target:target,url:url)
                }.value
                guard current() else { return }
                let live = tunnels[key].flatMap { $0.process.isRunning ? $0 : nil } ?? tunnel
                tunnels[key] = live
                let rewritten = try live.rewrite(url)
                if let panel {
                    panel.forwarded.insert(key)
                    panel.visit(rewritten)
                } else if let openExternally {
                    // The default browser owns its tabs. Closing an unrelated
                    // built-in tab must not invalidate a forwarded URL.
                    externalForwards.insert(key)
                    openExternally(rewritten)
                }
            } catch {
                if current() { info(error.localizedDescription) }
            }
        }
    }
    func pruneTunnels() {
        let tools = window?.canvas?.panels.values.compactMap { $0 as? Browser } ?? []
        let keys = Set(browsers.values.flatMap(\.forwarded) + tools.flatMap(\.forwarded))
        let hosts = Set(workspace.projects.compactMap { $0.remote?.host })
        externalForwards = externalForwards.filter { key in
            hosts.contains(where: { key.hasPrefix($0 + "/") }) && tunnels[key]?.process.isRunning == true
        }
        tunnels = tunnels.filter { keys.contains($0.key) || externalForwards.contains($0.key) }
    }
}
