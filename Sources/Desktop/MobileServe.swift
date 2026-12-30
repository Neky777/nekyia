import Darwin
import Foundation

/// One opt-in foreground route. Never edit or remove the daemon's stored configuration.
@MainActor
final class MobileServe {
    var onExit: (() -> Void)?

    private let executable: String?
    private let timeout: Duration
    private var attempt: UUID?
    private var foreground: Process?
    private var lifetime: FileHandle?
    private var ready = false

    init() {
        executable = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale"
        ].first(where: FileManager.default.isExecutableFile(atPath:))
        timeout = .seconds(6)
    }

    // Fixture executables never fall back to an installed CLI.
    init(executable: String, timeout: Duration = .seconds(6)) {
        self.executable = executable
        self.timeout = timeout
    }

    func start(port: UInt16) async throws -> URL {
        guard attempt == nil, port != 0 else { throw Issue.unavailable }
        guard let executable else { throw Issue.missing }
        let id = UUID()
        attempt = id
        let deadline = ContinuousClock.now + timeout
        do {
            let status = try await query(executable, ["status", "--json"], id, deadline)
            let host = try Self.certificateHost(status)
            let target = "http://127.0.0.1:\(port)"
            let check = ["serve", "status", "--json"]
            let before = try await query(executable, check, id, deadline)
            guard try !Self.hasRoute(before, host: host, target: target) else { throw Issue.occupied }
            try validate(id, deadline)
            try launch(executable, target, id)

            while true {
                try await Task.sleep(for: .milliseconds(100))
                let data = try await query(executable, check, id, deadline)
                if try Self.hasRoute(data, host: host, target: target) {
                    try validate(id, deadline)
                    guard let url = URL(string: "https://\(host):9443/") else { throw Issue.certificate }
                    ready = true
                    return url
                }
            }
        } catch {
            if attempt == id { stop() }
            throw error
        }
    }

    deinit { try? lifetime?.close() }

    func stop() {
        attempt = nil
        ready = false
        foreground = nil
        try? lifetime?.close()
        lifetime = nil
    }

    private func validate(_ id: UUID, _ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard attempt == id else { throw CancellationError() }
        guard foreground?.isRunning != false else { throw Issue.unavailable }
        guard ContinuousClock.now < deadline else { throw Issue.timeout }
    }

    private func process(_ path: String, _ arguments: [String]) -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.environment = ["HOME": NSHomeDirectory(), "TAILSCALE_BE_CLI": "1"]
        task.standardError = FileHandle.nullDevice
        return task
    }

    private func launch(_ path: String, _ target: String, _ id: UUID) throws {
        // EOF on our private pipe also covers abrupt app death. The watchdog
        // targets only the foreground CLI it was started with. No CLI input,
        // shell interpolation of arguments, persistent route or cleanup command.
        let script = #"""
        exec 3<&0
        "$@" </dev/null 3<&- &
        cli=$!
        (read -r line <&3; kill -KILL "$cli") &
        guard=$!
        wait "$cli"
        kill -KILL "$guard"
        wait "$guard"
        """#
        let task = process("/bin/sh", ["-c", script, "mobile-serve", path, "serve", "--https=9443", target])
        let pipe = Pipe()
        task.standardInput = pipe
        task.standardOutput = FileHandle.nullDevice
        task.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.attempt == id, self.ready else { return }
                self.stop()
                self.onExit?()
            }
        }
        do { try task.run() } catch { throw Issue.unavailable }
        lifetime = pipe.fileHandleForWriting
        foreground = task
    }

    // Bound both output and elapsed time, including a hung CLI or inherited
    // writer. Yield between reads so stop() can invalidate a pending start.
    private func query(_ path: String, _ args: [String], _ id: UUID,
                       _ deadline: ContinuousClock.Instant) async throws -> Data {
        try validate(id, deadline)
        let task = process(path, args)
        let pipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        do { try task.run() } catch { throw Issue.unavailable }
        defer {
            if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            try? pipe.fileHandleForReading.close()
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Issue.unavailable }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 65536)
        while true {
            try validate(id, deadline)
            let n = read(fd, &bytes, bytes.count)
            if n > 0 {
                guard data.count + n <= 8 * 1024 * 1024 else { throw Issue.unavailable }
                data.append(bytes, count: n)
                await Task.yield()
            } else if n == 0 && !task.isRunning {
                guard task.terminationReason == .exit, task.terminationStatus == 0 else { throw Issue.unavailable }
                return data
            } else {
                guard n == 0 || errno == EAGAIN || errno == EINTR else { throw Issue.unavailable }
                try await Task.sleep(for: .milliseconds(15))
            }
        }
    }

    private struct Status: Decodable {
        struct Node: Decodable {
            let DNSName: String
            let Online: Bool
            let Expired: Bool?
        }
        let BackendState: String
        let `Self`: Node
        let CertDomains: [String]?
    }

    static func certificateHost(_ data: Data) throws -> String {
        guard let status = try? JSONDecoder().decode(Status.self, from: data),
              status.BackendState == "Running", status.Self.Online, status.Self.Expired != true else {
            throw Issue.unavailable
        }
        var host = status.Self.DNSName.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard host.utf8.count <= 253, host.hasSuffix(".ts.net"),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                  label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }), status.CertDomains?.contains(where: { $0.lowercased() == host }) == true else {
            throw Issue.certificate
        }
        return host
    }

    private struct Config: Decodable {
        struct TCPHandler: Decodable { let HTTPS: Bool? }
        struct WebServer: Decodable {
            struct Handler: Decodable { let Proxy: String? }
            let Handlers: [String: Handler]?
        }
        let TCP: [String: TCPHandler]?
        let Web: [String: WebServer]?
        let AllowFunnel: [String: Bool]?
        let Foreground, Services: [String: Config]?

        var occupiesPort: Bool {
            func matches(_ key: String) -> Bool {
                key.split(separator: ":").last.flatMap { UInt16($0) } == 9443
            }
            return TCP?.keys.contains(where: matches) == true || Web?.keys.contains(where: matches) == true ||
                AllowFunnel?.keys.contains(where: matches) == true ||
                Services?.values.contains(where: { $0.occupiesPort }) == true
        }
    }

    // No configuration may be encoded as JSON null. Only accept one matching
    // foreground listener, never a pre-existing or persistent proxy.
    static func hasRoute(_ data: Data, host: String, target: String) throws -> Bool {
        let config: Config?
        do { config = try JSONDecoder().decode(Config?.self, from: data) }
        catch { throw Issue.unavailable }
        guard let config else { return false }
        guard !config.occupiesPort else { throw Issue.occupied }
        guard let sessions = config.Foreground else { return false }
        var found = false
        for entry in sessions.values {
            guard entry.Foreground?.isEmpty != false else { throw Issue.unavailable }
            guard entry.occupiesPort else { continue }
            let handlers = entry.Web?["\(host):9443"]?.Handlers
            guard !found, entry.TCP?.count == 1, entry.TCP?["9443"]?.HTTPS == true,
                  entry.Web?.count == 1, handlers?.count == 1, handlers?["/"]?.Proxy == target,
                  entry.AllowFunnel?.isEmpty != false, entry.Services?.isEmpty != false else { throw Issue.occupied }
            found = true
        }
        return found
    }

    private enum Issue: LocalizedError {
        case missing, unavailable, certificate, occupied, timeout
        var errorDescription: String? {
            switch self {
            case .missing:
                return L("На Mac не найдена утилита Tailscale.", "The Tailscale CLI wasn't found on this Mac.")
            case .unavailable:
                return L("Проверь подключение к Tailscale и доступ к Serve на этом Mac.",
                         "Check the Tailscale connection and Serve access on this Mac.")
            case .certificate:
                return L("Для этого Mac нужен домен с поддержкой HTTPS в Tailscale.",
                         "This Mac needs an HTTPS-enabled Tailscale domain.")
            case .occupied:
                return L("Порт 9443 уже занят в Tailscale Serve.", "Tailscale Serve port 9443 is already in use.")
            case .timeout:
                return L("Tailscale Serve не ответил вовремя.", "Tailscale Serve timed out.")
            }
        }
    }
}
