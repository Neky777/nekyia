import Foundation
import WorkspaceKit

enum AgentKind: String, Codable, CaseIterable, Sendable {
    case codex, pi, opencode, agy, claude, cursor, devin, agentastic, daimon, zsh

    private struct Capabilities: Decodable {
        let kind: String
        let worker: Bool
        let remote: Bool
        let lead: [LeaderMode]
        let standby: Bool
        let managedExtensions: Bool
    }

    // Compiled from engine/harnesses.json, shared with the Linux and local helpers.
    private static let catalog: [String:Capabilities] = {
        let rows = (try? JSONDecoder().decode([Capabilities].self, from:Data(harnessCatalogJSON.utf8))) ?? []
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.kind, $0) })
    }()
    var supportsTeam: Bool { Self.catalog[rawValue]?.worker == true }
    var supportsRemote: Bool { Self.catalog[rawValue]?.remote == true }
    var supportsManagedExtensions: Bool { Self.catalog[rawValue]?.managedExtensions == true }
    var supportsStandby: Bool { Self.catalog[rawValue]?.standby == true }
    var canLead: Bool { Self.catalog[rawValue]?.lead.isEmpty == false }
    func supportsLead(_ mode: LeaderMode) -> Bool {
        Self.catalog[rawValue]?.lead.contains(mode) == true
    }

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .pi: return "Pi"
        case .opencode: return "OpenCode"
        case .agy: return "Antigravity · agy"
        case .claude: return "Claude Code"
        case .cursor: return "Cursor"
        case .devin: return "Devin"
        case .agentastic: return "Agentastic"
        case .daimon: return "DAIMON"
        case .zsh: return "zsh"
        }
    }
    var symbol: String {
        switch self {
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .pi: return "pi"
        case .opencode: return "square.inset.filled"
        case .agy: return "triangle"
        case .claude: return "sun.max"
        case .cursor: return "cursorarrow"
        case .devin: return "d.square"
        case .agentastic: return "a.circle"
        case .daimon: return "ellipsis.triangle"
        case .zsh: return "terminal"
        }
    }
    var detail: String {
        let access = AgentAccess.current
        if self != .zsh && access != .full { return access.detail(self) }
        switch self {
        case .codex: return L("Команды без подтверждений и песочницы", "Commands without approvals or a sandbox")
        case .pi: return L("Автоподтверждение и доверие к файлам проекта", "Auto-approves actions and trusts project files")
        case .opencode: return L("Автоподтверждение с учётом запретов OpenCode", "Auto-approves while respecting OpenCode restrictions")
        case .agy: return L("Без запросов доступа", "No access prompts")
        case .claude: return L("Без запросов доступа", "No access prompts")
        case .cursor: return L("Автоподтверждение и доверие к папке проекта", "Auto-approves actions and trusts the project folder")
        case .devin: return L("Локальный Devin CLI · режим Smart", "Local Devin CLI · Smart permissions")
        case .agentastic: return L("Particle-1 · без песочницы. Код может использоваться для обучения.", "Particle-1 · unsandboxed. Code may be used for training.")
        case .daimon: return L("Astra · команды и правки без подтверждения", "Astra · run commands and edit files without approval")
        case .zsh: return L("Локальный терминал без агента", "Local terminal without an agent")
        }
    }
}

struct Launch {
    let executable: String
    let arguments: [String]
}

struct AgentRuntime {
    let environment: [String: String]
    private let executablePrefixes: [String]

    // Live team bridges keep their original absolute state directory until exit.
    // Imported projects also need the same directory for reports and worktrees.
    let previewTeams: Set<UUID>

    init(home: String, inherited: [String: String], tools: String? = nil, previewTeams: Set<UUID> = []) {
        self.previewTeams = previewTeams
        var env = Shell.environment(inherited, home: home, program: "NEKYIA")
        env["HOME"] = home
        env["PROMPT"] = isPrism ? "%B›%b " : "%F{13}❯%f "
        for key in ["AGENTASTIC_THREAD_ID", "AGENTASTIC_TURN_ID", "CODEX_THREAD_ID", "CODEX_TURN_ID", "CODEX_INTERNAL_ORIGINATOR_OVERRIDE",
                    "CLAUDECODE", "OPENCODE_SESSION_ID", "PI_CODING_AGENT_SESSION_ID"] {
            env[key] = nil
        }
        // Finder doesn't run .zshrc. Resolve nvm's local installation without
        // executing a shell profile or putting relative paths on PATH.
        let nvm = env["NVM_DIR"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? home + "/.nvm"
        let files = FileManager.default
        if let alias = try? String(contentsOfFile: nvm + "/alias/default", encoding: .utf8) {
            let requested = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = requested.hasPrefix("v") ? requested : "v" + requested
            let root = nvm + "/versions/node"
            let versions = (try? files.contentsOfDirectory(atPath: root)) ?? []
            let choices = versions.filter { v in
                v.first == "v" && v.dropFirst().allSatisfy { $0.isNumber || $0 == "." } &&
                    (v == prefix || v.hasPrefix(prefix + ".") || ["node", "stable", "lts/*"].contains(requested))
            }
            if let version = choices.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) {
                let bin = root + "/" + version + "/bin"
                if !bin.contains(":"), files.isExecutableFile(atPath: bin + "/node") {
                    // Keep standalone agents ahead of npm-installed copies.
                    var paths = (env["PATH"] ?? "").split(separator: ":").map(String.init)
                    paths.removeAll { $0 == bin }
                    paths.insert(bin, at: min(1, paths.count))
                    env["PATH"] = paths.joined(separator: ":")
                }
            }
        }
        // A standalone install should win over stale copies in npm and the
        // inherited login path. Keep ~/.local/bin first, even after a refresh.
        if home.hasPrefix("/"), !home.contains(":") {
            let standalone = ["/.opencode/bin", "/.agentastic/bin", "/.antigravity/bin", "/.npm-global/bin"].map { home + $0 }
            var paths = (env["PATH"] ?? "").split(separator: ":").map(String.init)
            paths.removeAll { standalone.contains($0) }
            paths.insert(contentsOf: standalone, at: min(1, paths.count))
            env["PATH"] = paths.joined(separator: ":")
        }
        if let tools { env["PATH"] = tools + ":/usr/bin:/bin:/usr/sbin:/sbin" }
        environment = env
        // The search order is fixed for this runtime. Check the files afresh
        // on each lookup so installs and changed symlinks take effect.
        executablePrefixes = (env["PATH"] ?? "").split(separator: ":").compactMap {
            $0.first == "/" ? String($0) + "/" : nil
        }
    }

    func executable(_ name: String) -> String? {
        if name == "zsh" { return "/bin/zsh" }
        for prefix in executablePrefixes {
            let path = prefix + name
            var folder: ObjCBool = false
            guard FileManager.default.isExecutableFile(atPath: path),
                  FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue else { continue }
            if name == "cursor-agent" || name == "agent" {
                // A relative cursor-agent -> agent-host link can survive a
                // different CLI taking ownership of agent-host. Skip that
                // installation before passing Cursor flags or a task to it.
                let resolved = URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath()
                if Self.isGrok(resolved) || (name == "agent" && !resolved.pathComponents.contains("cursor-agent")) {
                    continue
                }
            }
            return path
        }
        return nil
    }
    private static func isGrok(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name == "grok" || name == "gork" || url.pathComponents.contains(".grok")
    }
    func binary(_ kind: AgentKind) -> String? {
        if kind == .daimon, Bundle.main.bundleURL.pathExtension == "app",
           let path = Bundle.main.url(forAuxiliaryExecutable: "daimon")?.path,
           FileManager.default.isExecutableFile(atPath: path) { return path }
        guard kind == .cursor else { return executable(kind.rawValue) }
        if let cli = executable("cursor-agent") { return cli }
        // Never run a generic program named "agent" with --force.
        return executable("agent")
    }
    func has(_ kind: AgentKind) -> Bool { binary(kind) != nil }

    private func claudeHistory(_ id: String, in folder: URL) -> Bool {
        guard let home = environment["HOME"] else { return false }
        let config = environment["CLAUDE_CONFIG_DIR"] ?? home + "/.claude"
        let slug = folder.standardizedFileURL.path.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        return FileManager.default.fileExists(atPath: config + "/projects/" + slug + "/" + id + ".jsonl")
    }

    func launch(_ session: Session, in folder: URL, picker: Bool = false, access: AgentAccess = .current) -> Launch? {
        let kind = session.kind
        guard let path = binary(kind) else { return nil }
        let key = session.historyID
        let args: [String]
        switch kind {
        case .zsh: args = ["-fi"]
        case .daimon:
            guard !picker, session.history == nil else { return nil }
            if let id = session.daimonID {
                guard DaimonHistory.valid(id) else { return nil }
                args = access.arguments(kind) + ["--resume", id]
            } else { args = access.arguments(kind) }
        case .codex:
            // The terminal title is a per-PTY event, unlike a directory-wide "last" lookup.
            let options = access.arguments(kind) + ["-c", "tui.terminal_title=[\"session-id\"]"]
            if picker {
                args = ["resume"] + options
            } else if let marker = session.codexMarker {
                let id = CodexHistory.resolve(marker, in: folder, env: environment)
                if session.history != nil && id == nil { return nil }
                // An ambiguous or unavailable history requires the native picker.
                args = ["resume"] + options + (id.map { [$0] } ?? [])
            } else { args = options }
        case .agentastic:
            args = access.arguments(kind) + ["--no-daemon","--model",ModelChoice.particle,"-c","model_reasoning_effort=\"max\""]
        case .agy, .cursor, .devin: args = access.arguments(kind)
        case .claude:
            let found = claudeHistory(key, in:folder)
            if session.history != nil && !found { return nil }
            args = access.arguments(kind) + [found ? "--resume" : "--session-id", key]
        case .pi:
            if let ref = session.history {
                args = access.arguments(kind) + ["--session",HistoryStore(environment).piCopy(ref).path]
            } else { args = access.arguments(kind) + ["--session-id", key] }
        case .opencode:
            args = access.arguments(kind) + ["--session", key]
        }
        return Launch(executable: path, arguments: args)
    }
}

enum DaimonHistory {
    // DAIMON validates account, working directory and access before restoring.
    static func valid(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum CodexHistory {
    // Codex 0.180 may shorten a UUID to 29 characters plus an ellipsis.
    static func marker(_ title: String) -> String? {
        let s = title.lowercased()
        if let id = UUID(uuidString: s) { return id.uuidString.lowercased() }
        guard s.hasSuffix("...") || s.hasSuffix("…") else { return nil }
        let head = String(s.dropLast(s.hasSuffix("...") ? 3 : 1))
        guard head.count == 29, UUID(uuidString: head + "0000000") != nil else { return nil }
        return head
    }

    // Resolve only within this folder, using metadata only. No prompt, title,
    // token or transcript is read. Never guess between two conversations.
    static func resolve(_ marker: String, in folder: URL, env: [String: String]) -> String? {
        try? checkedID(marker, in: folder, env: env)
    }

    static func checkedID(_ marker: String, in folder: URL, env: [String:String]) throws -> String? {
        guard marker.count == 29 || marker.count == 36,
              UUID(uuidString: marker.padding(toLength: 36, withPad: "0", startingAt: 0)) != nil else { return nil }
        let sql = "SELECT id, cwd FROM threads WHERE id GLOB ? AND archived = 0"
        guard let row = try CodexIndex.lookup(env, sql, [marker + "*"]),
              UUID(uuidString: row.first) != nil, let cwd = row.second,
              URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardizedFileURL.path ==
                folder.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        return row.first
    }
}
