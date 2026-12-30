import Foundation

extension RemoteTarget {
    /// Resolve the paired host off the main thread. Never reroute a failed
    /// lookup to a local directory or change a terminal's transport.
    func projectToolsTarget() throws -> RemoteTarget {
        guard valid else { throw SSHIssue() }
        guard isStation else { return self }
        try StationLink.verifyHost(host)
        let platform = try OpenSSH.run(host,#"echo NKY "$(uname -sm)""#)
        guard ["Linux x86_64","Linux aarch64"].contains(platform) else {
            throw SSHIssue(L("Поддерживаются Linux ARM64 и x86-64.", "Linux ARM64 and x86-64 are supported."))
        }
        return RemoteTarget(host:host,architecture:String(platform.dropFirst(6)),agents:[.zsh])
    }
}
