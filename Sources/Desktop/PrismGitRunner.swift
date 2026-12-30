import Darwin
import Foundation

struct PrismGitProcessResult: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data
    let truncated: Bool
    let timedOut: Bool
}

// Runs Git as an executable with an explicit argument vector. There is no
// shell, no inherited GIT_* environment, no pager, no external diff, no
// textconv, no fsmonitor, no optional index locks, and no configured filters.
struct PrismGitRunner: Sendable {
    let executable: URL
    let outputLimit: Int
    let stderrLimit: Int

    init(executable: URL, outputLimit: Int = 2 * 1024 * 1024, stderrLimit: Int = 64 * 1024) {
        self.executable = executable
        self.outputLimit = max(1, outputLimit)
        self.stderrLimit = max(1, stderrLimit)
    }

    static func defaultExecutable() -> URL? {
        let manager = FileManager.default
        var candidates = [
            "/usr/bin/git",
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git"
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") where !directory.isEmpty {
            candidates.append(String(directory) + "/git")
        }
        for candidate in candidates where manager.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        return nil
    }

    static func defaultRunner(limits: PrismGitLimits = PrismGitLimits()) -> PrismGitRunner? {
        guard let executable = defaultExecutable() else { return nil }
        return PrismGitRunner(executable: executable, outputLimit: limits.outputLimit,
                              stderrLimit: limits.stderrLimit)
    }

    static func baseArguments(filterDrivers: [String]) -> [String] {
        var args = [
            "--no-pager",
            "--no-optional-locks",
            "-c", "core.fsmonitor=false",
            "-c", "core.untrackedCache=false",
            "-c", "core.pager=cat",
            "-c", "color.ui=false",
            "-c", "color.diff=false",
            "-c", "color.status=false",
            "-c", "log.showSignature=false",
            "-c", "core.quotepath=false",
            "-c", "diff.noprefix=false",
            "-c", "diff.mnemonicPrefix=false",
            "-c", "gc.auto=0",
            "-c", "maintenance.auto=false"
        ]
        for driver in Set(filterDrivers).sorted() where !driver.isEmpty {
            args += [
                "-c", "filter.\(driver).clean=",
                "-c", "filter.\(driver).smudge=",
                "-c", "filter.\(driver).process=",
                "-c", "filter.\(driver).required=false"
            ]
        }
        return args
    }

    func run(_ arguments: [String], at directory: URL, timeout: TimeInterval,
             outputLimit: Int? = nil, stderrLimit: Int? = nil) throws -> PrismGitProcessResult {
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: executable.path) else { throw PrismGitError.gitUnavailable }
        guard manager.fileExists(atPath: directory.path) else {
            throw PrismGitError.missingFolder(directory.path)
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = Self.cleanEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Drain both pipes on the caller's existing background thread. Waiting for
        // two extra queue jobs can lose even a successful rev-parse under load.
        let handles = [outPipe.fileHandleForReading, errPipe.fileHandleForReading]
        defer { for handle in handles { try? handle.close() } }
        var channels = handles.map { pollfd(fd:$0.fileDescriptor, events:Int16(POLLIN), revents:0) }
        let limits = [max(1, outputLimit ?? self.outputLimit), max(1, stderrLimit ?? self.stderrLimit)]
        var output = [Data(), Data()]
        var buffer = [UInt8](repeating:0, count:32 * 1024)
        var truncated = false
        var drainDeadline: TimeInterval?

        do {
            try process.run()
        } catch {
            throw PrismGitError.commandFailed(L("Не удалось запустить Git.", "Couldn't start Git."))
        }
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()

        let start = ProcessInfo.processInfo.systemUptime
        var timedOut = false
        var terminatedForOutput = false
        var killDeadline: TimeInterval?
        let hardDeadline = start + max(0.05, timeout) + 2

        while true {
            let now = ProcessInfo.processInfo.systemUptime
            let running = process.isRunning
            if !running {
                if channels.allSatisfy({ $0.fd < 0 }) { break }
                if let deadline = drainDeadline {
                    if now >= deadline { truncated = true; break }
                } else { drainDeadline = now + 1 }
            }
            if running && !terminatedForOutput && truncated {
                terminatedForOutput = true
                process.terminate()
                killDeadline = now + 0.4
            }
            if running && now - start >= max(0.05, timeout) && !timedOut {
                timedOut = true
                process.terminate()
                killDeadline = now + 0.15
            }
            if let deadline = killDeadline, now >= deadline, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                killDeadline = now + 0.5
            }
            if now >= hardDeadline, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                break
            }
            let ready = channels.withUnsafeMutableBufferPointer {
                Darwin.poll($0.baseAddress, nfds_t($0.count), 8)
            }
            if ready < 0 {
                if errno == EINTR { continue }
                truncated = true
                for i in channels.indices { channels[i].fd = -1 }
                if !running { break }
                usleep(8000)
                continue
            }
            for i in channels.indices where channels[i].fd >= 0 && channels[i].revents != 0 {
                let count = buffer.withUnsafeMutableBytes {
                    Darwin.read(channels[i].fd, $0.baseAddress, $0.count)
                }
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                if count <= 0 {
                    if count < 0 { truncated = true }
                    channels[i].fd = -1
                    continue
                }
                let room = limits[i] - output[i].count
                output[i].append(contentsOf:buffer.prefix(min(count,room)))
                if count > room { truncated = true }
            }
        }
        process.waitUntilExit()
        return PrismGitProcessResult(status: process.terminationStatus,
                                     stdout: output[0], stderr: output[1],
                                     truncated: truncated, timedOut: timedOut)
    }

    private static func cleanEnvironment() -> [String: String] {
        let original = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "HOME": NSHomeDirectory(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": NSTemporaryDirectory(),
            "LC_ALL": "C",
            "LANG": "C",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_SYSTEM": "/dev/null",
            "GIT_ATTR_NOSYSTEM": "1",
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_PAGER": "cat",
            "PAGER": "cat",
            "GIT_LITERAL_PATHSPECS": "1",
            "GIT_FLUSH": "0"
        ]
        if let user = original["USER"] { env["USER"] = user }
        if let logname = original["LOGNAME"] { env["LOGNAME"] = logname }
        return env
    }
}
