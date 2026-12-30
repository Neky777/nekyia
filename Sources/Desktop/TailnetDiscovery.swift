import Darwin
import Foundation

struct TailnetPeer: Sendable {
    let id: String
    let name: String
    let host: String
    let online: Bool
}

enum TailnetDiscovery {
    private static let paths = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale"
    ]
    private static let limit = 8 * 1024 * 1024

    // Synchronous, for an explicit refresh on a background worker.
    static func discover() throws -> [TailnetPeer] {
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw SSHIssue(L("На Mac не найдена утилита Tailscale.", "The Tailscale CLI wasn't found on this Mac."))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["status", "--json"]
        process.environment = ["HOME": NSHomeDirectory(), "TAILSCALE_BE_CLI": "1"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let deadline = DispatchTime.now() + .seconds(5)
        do { try process.run() } catch { throw unavailable }
        defer {
            try? pipe.fileHandleForReading.close()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }

        // One deadline for both stdout and exit. A stalled CLI or inherited
        // writer must not leave a blocking reader on a background queue.
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw unavailable }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { throw timeout }
            let ms = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(ms + 1))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { throw timeout }
            guard ready > 0 else { throw unavailable }
            let count = read(fd, &bytes, bytes.count)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count >= 0 else { throw unavailable }
            if count == 0 { break }
            guard data.count + count <= limit else { throw tooLarge }
            data.append(bytes, count: count)
        }
        guard exited.wait(timeout: deadline) == .success else { throw timeout }
        return try parse(data, succeeded: process.terminationReason == .exit && process.terminationStatus == 0)
    }

    private static var timeout: SSHIssue {
        SSHIssue(L("Tailscale не ответил вовремя. Попробуй ещё раз.", "Tailscale timed out. Try again."))
    }
    private static var tooLarge: SSHIssue {
        SSHIssue(L("Список устройств Tailscale слишком большой.", "The Tailscale device list is too large."))
    }
    private static var unavailable: SSHIssue {
        SSHIssue(L("Открой Tailscale на Mac и проверь подключение и вход в аккаунт.",
                   "Open Tailscale on this Mac and check that you're connected and signed in."))
    }

    private struct Status: Decodable {
        let BackendState: String
        let TailscaleIPs: [String]?
        let `Self`: Node?
        let Peer: [String: Entry]?
    }

    // Isolate malformed peer records from the rest of the status.
    private struct Entry: Decodable {
        let node: Node?
        init(from decoder: Decoder) { node = try? Node(from: decoder) }
    }

    private struct Node: Decodable {
        let ID, PublicKey, OS, HostName, DNSName: String?
        let TailscaleIPs: [String]?
        let Online, Expired, Exited, InNetworkMap: Bool?
    }

    static func parse(_ data: Data, succeeded: Bool = true) throws -> [TailnetPeer] {
        guard data.count <= limit else { throw tooLarge }
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else {
            if !succeeded { throw unavailable }
            throw SSHIssue(L("Не удалось прочитать статус Tailscale.", "Couldn't read the Tailscale status."))
        }
        switch status.BackendState {
        case "NeedsLogin", "NeedsMachineAuth":
            throw SSHIssue(L("Войди в Tailscale и проверь, что этот Mac одобрен.",
                             "Sign in to Tailscale and check that this Mac is approved."))
        case "Stopped":
            throw SSHIssue(L("Tailscale выключен. Подключись на этом Mac.", "Tailscale is stopped. Connect on this Mac."))
        case "Running" where succeeded: break
        default: throw unavailable
        }

        let local = status.Self
        let ownIPs = Set((local?.TailscaleIPs ?? []) + (status.TailscaleIPs ?? []))
        var peers = [TailnetPeer]()
        for (key, entry) in status.Peer ?? [:] {
            guard let node = entry.node, node.OS?.lowercased() == "linux",
                  node.Expired != true, node.Exited != true, node.InNetworkMap != false,
                  let id = node.ID, (1...128).contains(id.utf8.count),
                  id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
                  id != local?.ID, key != local?.PublicKey,
                  node.PublicKey == nil || node.PublicKey != local?.PublicKey,
                  let host = node.TailscaleIPs?.first(where: isTailnetIP), !ownIPs.contains(host),
                  let online = node.Online else { continue }
            let dns = node.DNSName?.split(separator: ".").first.map(String.init)
            let name = displayName(node.HostName) ?? displayName(dns) ?? host
            peers.append(TailnetPeer(id: id, name: name, host: host, online: online))
        }
        peers.sort {
            if $0.online != $1.online { return $0.online }
            let a = $0.name.lowercased(), b = $1.name.lowercased()
            if a != b { return a < b }
            if $0.id != $1.id { return $0.id < $1.id }
            if $0.host != $1.host { return $0.host < $1.host }
            return $0.name < $1.name
        }
        var ids = Set<String>(), hosts = Set<String>()
        return peers.filter {
            guard !ids.contains($0.id), !hosts.contains($0.host) else { return false }
            ids.insert($0.id)
            hosts.insert($0.host)
            return true
        }
    }

    private static func isTailnetIP(_ value: String) -> Bool {
        guard value.utf8.count <= 15, value != "100.100.100.100" else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "100", let second = UInt8(parts[1]),
              (64...127).contains(second) else { return false } // 100.64.0.0/10
        // Darwin inet_pton accepts leading zeros. Require a single canonical spelling.
        return parts.allSatisfy { part in
            guard let octet = UInt8(part) else { return false }
            return String(octet) == part
        }
    }

    private static func displayName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let parts = raw.unicodeScalars.prefix(128).split { !allowed.contains($0) }
        let name = parts.map(String.init).joined(separator: " ").prefix(64)
        return name.contains(where: { $0.isLetter || $0.isNumber }) ? String(name) : nil
    }
}
