import Darwin
import Foundation

nonisolated enum AgentSetup {
    struct Choice: Codable, Equatable, Sendable {
        let id: String
        let title: String
        let installed: Bool
        let command: String?
        let reason: String?
    }

    private struct Issue: LocalizedError, Equatable, Sendable {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Package: Sendable {
        let kind: AgentKind
        let name: String
        let cask: Bool
    }

    private struct Brew: Sendable {
        let prefix: String
        let executable: String
    }

    private struct Operation: Sendable {
        let executable: String
        let prefix: String
        let arguments: [String]
        var command: String { ([executable] + arguments).joined(separator: " ") }
    }

    private enum Outcome: Sendable {
        case exited(Int32)
        case cancelled
        case timedOut
        case launchFailed
    }

    private static let packages = [
        Package(kind: .codex, name: "codex", cask: true),
        Package(kind: .pi, name: "pi-coding-agent", cask: false),
        Package(kind: .opencode, name: "opencode", cask: false),
        Package(kind: .agy, name: "antigravity-cli", cask: true),
        Package(kind: .claude, name: "claude-code", cask: true),
        Package(kind: .cursor, name: "cursor-cli", cask: true)
    ]

    private static let brews = [
        Brew(prefix: "/opt/homebrew", executable: "/opt/homebrew/bin/brew"),
        Brew(prefix: "/usr/local", executable: "/usr/local/bin/brew")
    ]

    private static let timeout: TimeInterval = 600

    static func choices(_ runtime: AgentRuntime, english: Bool) -> [Choice] {
        let available = brews.filter { isRunnable($0.executable) }
        var choices = packages.map { resolve($0, runtime: runtime, english: english, available: available).choice }
        // Recognize standalone CLIs without suggesting a Homebrew operation for them.
        for kind in [AgentKind.devin, .agentastic] where runtime.has(kind) {
            choices.append(Choice(id: kind.rawValue, title: kind.title, installed: true, command: nil,
                                  reason: text(english, "Для входа открой «Настройки» → «Агенты».",
                                               "To sign in, open Settings → Agents.")))
        }
        return choices
    }

    static func perform(_ choice: Choice, runtime: AgentRuntime, english: Bool) async throws {
        let cancelled = Issue(text(english, "Операция отменена.", "Operation canceled."))
        if Task.isCancelled { throw cancelled }
        guard let package = packages.first(where: { $0.kind.rawValue == choice.id }) else {
            throw Issue(text(english, "Это действие недоступно.", "This action is not available."))
        }
        let available = brews.filter { isRunnable($0.executable) }
        let resolution = resolve(package, runtime: runtime, english: english, available: available)
        guard resolution.choice == choice else {
            throw Issue(text(english, "Состояние изменилось. Обнови список и подтверди действие ещё раз.",
                             "The state has changed. Refresh the list and confirm the action again."))
        }
        guard let operation = resolution.operation, resolution.choice.command == operation.command else {
            throw Issue(resolution.choice.reason
                        ?? text(english, "Это действие недоступно.", "This action is not available."))
        }
        if Task.isCancelled { throw cancelled }

        let outcome = await run(operation, runtime: runtime)
        switch outcome {
        case .cancelled:
            throw cancelled
        case .launchFailed:
            throw Issue(text(english, "Не удалось запустить Homebrew.", "Couldn't start Homebrew."))
        case .timedOut:
            throw Issue(text(english, "Homebrew не завершил работу вовремя. Проверь подключение и повтори.",
                             "Homebrew did not finish in time. Check your connection and try again."))
        case .exited(let status):
            guard status == 0 else {
                let title = package.kind.title
                if resolution.choice.installed {
                    throw Issue(text(english, "Не удалось обновить \(title) через Homebrew. Проверь подключение и повтори.",
                                     "Couldn't update \(title) through Homebrew. Check your connection and try again."))
                }
                throw Issue(text(english, "Не удалось установить \(title) через Homebrew. Проверь подключение и повтори.",
                                 "Couldn't install \(title) through Homebrew. Check your connection and try again."))
            }
        }

        guard let binary = runtime.binary(package.kind),
              isManaged(executable: binary, prefix: operation.prefix, package: package) else {
            throw Issue(text(english, "Homebrew завершил работу, но установленный CLI не виден в PATH. Проверь установку.",
                             "Homebrew finished, but the installed CLI is not visible in PATH. Check the installation."))
        }
    }

    private static func resolve(_ package: Package, runtime: AgentRuntime, english: Bool,
                                available: [Brew]) -> (choice: Choice, operation: Operation?) {
        let id = package.kind.rawValue
        let title = package.kind.title
        if let binary = runtime.binary(package.kind) {
            let owner = brews.first { isManaged(executable: binary, prefix: $0.prefix, package: package) }
            if let owner, let brew = available.first(where: { $0.prefix == owner.prefix }) {
                let operation = makeOperation(brew, package: package, upgrade: true)
                return (Choice(id: id, title: title, installed: true,
                               command: operation.command, reason: nil), operation)
            }
            let reason = owner == nil ? unmanaged(english) : missingBrew(english)
            return (Choice(id: id, title: title, installed: true,
                           command: nil, reason: reason), nil)
        }
        if let brew = available.first {
            let operation = makeOperation(brew, package: package, upgrade: false)
            return (Choice(id: id, title: title, installed: false,
                           command: operation.command, reason: nil), operation)
        }
        return (Choice(id: id, title: title, installed: false,
                       command: nil, reason: missingBrew(english)), nil)
    }

    private static func makeOperation(_ brew: Brew, package: Package, upgrade: Bool) -> Operation {
        var arguments = [upgrade ? "upgrade" : "install"]
        if package.cask { arguments.append("--cask") }
        arguments.append(package.name)
        return Operation(executable: brew.executable, prefix: brew.prefix, arguments: arguments)
    }

    private static func isManaged(executable: String, prefix: String, package: Package) -> Bool {
        let manager = FileManager.default
        let root = prefix + (package.cask ? "/Caskroom/" : "/Cellar/") + package.name
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        let resolvedRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = URL(fileURLWithPath: executable).resolvingSymlinksInPath().standardizedFileURL.path
        var resolvedIsDirectory: ObjCBool = false
        guard manager.fileExists(atPath: resolved, isDirectory: &resolvedIsDirectory),
              !resolvedIsDirectory.boolValue, manager.isExecutableFile(atPath: resolved) else { return false }
        return resolved.hasPrefix(resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/")
    }

    private static func isRunnable(_ path: String) -> Bool {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && manager.fileExists(atPath: path, isDirectory: &isDirectory) &&
            !isDirectory.boolValue && manager.isExecutableFile(atPath: path)
    }

    private static func text(_ english: Bool, _ russian: String, _ englishText: String) -> String {
        english ? englishText : russian
    }

    private static func missingBrew(_ english: Bool) -> String {
        text(english,
             "Для установки здесь нужен Homebrew. Можно продолжить без него и открыть «Настройки» → «Агенты».",
             "This installer uses Homebrew. You can continue without it and open Settings → Agents later.")
    }

    private static func unmanaged(_ english: Bool) -> String {
        text(english,
             "CLI установлен вне Homebrew или из другого пакета. Обнови его вручную: автообновление доступно только для установки из нужного пакета Homebrew.",
             "The CLI was installed outside Homebrew or from another package. Update it manually: automatic updates work only for the expected Homebrew package.")
    }

    private static func home(_ runtime: AgentRuntime) -> String {
        if let candidate = runtime.environment["HOME"] {
            var isDirectory: ObjCBool = false
            if candidate.hasPrefix("/"),
               FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), isDirectory.boolValue {
                return candidate
            }
        }
        return NSHomeDirectory()
    }

    private static func environment(_ runtime: AgentRuntime, prefix: String) -> [String: String] {
        let manager = ProcessInfo.processInfo.environment
        let user: String
        if let name = manager["USER"], !name.isEmpty { user = name } else { user = NSUserName() }
        let logname: String
        if let name = manager["LOGNAME"], !name.isEmpty { logname = name } else { logname = user }
        let temporary: String
        if let path = manager["TMPDIR"], path.hasPrefix("/") { temporary = path } else { temporary = NSTemporaryDirectory() }
        // Do not forward inherited secrets or proxy credentials. Homebrew gets
        // only the fixed environment it needs, without sudo or interactive prompts.
        return [
            "HOME": home(runtime),
            "USER": user,
            "LOGNAME": logname,
            "TMPDIR": temporary,
            "PATH": prefix + "/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "NONINTERACTIVE": "1",
            "HOMEBREW_NO_ANALYTICS": "1",
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_COLOR": "1",
            "HOMEBREW_NO_ENV_HINTS": "1",
            "HOMEBREW_NO_SUDO": "1"
        ]
    }

    private static func run(_ operation: Operation, runtime: AgentRuntime) async -> Outcome {
        let job = BrewJob(executable: operation.executable, arguments: operation.arguments,
                          environment: environment(runtime, prefix: operation.prefix),
                          directory: URL(fileURLWithPath: home(runtime), isDirectory: true),
                          timeout: Self.timeout)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: job.run())
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    private final class BrewJob: @unchecked Sendable {
        private let lock = NSLock()
        private let process = Process()
        private let timeout: TimeInterval
        private var cancelled = false

        init(executable: String, arguments: [String], environment: [String: String],
             directory: URL, timeout: TimeInterval) {
            self.timeout = timeout
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = directory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        private var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func run() -> Outcome {
            lock.lock()
            let cancelledBeforeStart = cancelled
            if !cancelledBeforeStart {
                do {
                    try process.run()
                } catch {
                    lock.unlock()
                    return .launchFailed
                }
            }
            lock.unlock()
            if cancelledBeforeStart { return .cancelled }

            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            var stopped = false
            var terminatedAt: TimeInterval?
            var killedAt: TimeInterval?
            var timedOut = false
            while process.isRunning {
                let now = ProcessInfo.processInfo.systemUptime
                if !stopped {
                    if isCancelled {
                        stopped = true
                        terminatedAt = now
                        process.terminate()
                    } else if now >= deadline {
                        stopped = true
                        timedOut = true
                        terminatedAt = now
                        process.terminate()
                    }
                }
                if let terminatedAt {
                    if killedAt == nil, now - terminatedAt >= 2 {
                        killedAt = now
                        kill(process.processIdentifier, SIGKILL)
                    }
                    if let killedAt, now - killedAt >= 2 { break }
                }
                usleep(20_000)
            }
            if process.isRunning {
                return isCancelled ? .cancelled : .timedOut
            }
            process.waitUntilExit()
            if isCancelled { return .cancelled }
            if timedOut { return .timedOut }
            return .exited(process.terminationStatus)
        }
    }
}
