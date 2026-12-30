import Foundation

struct LinuxFolders: Sendable, Decodable {
    let path: String
    let names: [String]
    let truncated: Bool

    static func list(host: String, path: String?, cpu: String? = nil) throws -> LinuxFolders {
        if let path, !validPath(path) {
            throw SSHIssue(L("Укажи полный путь к папке Linux.", "Enter the full path to the Linux folder."))
        }
        let architecture = try cpu ?? RemoteSSH.architecture(host)
        let ssh = try RemoteSSH(RemoteTarget(host:host,architecture:architecture,agents:[.zsh]))
        let (header,stream) = try ssh.call("folders",path.map { ["path":$0] } ?? [:])
        defer { try? stream.close() }
        guard header["version"] as? Int == 1, let count = header["bytes"] as? Int,
              (1...64*1024).contains(count) else { throw SSHIssue() }
        let result = try JSONDecoder().decode(LinuxFolders.self,from:OpenSSH.read(stream,count))
        guard validPath(result.path), result.names.count <= 512, result.names.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.unicodeScalars.contains("/") &&
            !hasControl($0)
        }) else { throw SSHIssue() }
        return result
    }

    private static func validPath(_ path: String) -> Bool {
        path.unicodeScalars.first == "/" && !hasControl(path)
    }

    // Match Rust char::is_control without rejecting Unicode format characters such as ZWJ.
    private static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}
