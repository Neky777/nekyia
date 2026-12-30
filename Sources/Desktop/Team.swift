import AppKit

// Keep the same editor alive through a Team → Swarm → Team transition.
// Closing the window is a separate decision from switching views.
@MainActor
protocol TeamDraftEditor: AnyObject where Self: NSPanel {
    var hasDraft: Bool { get }
    var writingTeamChanges: Bool { get }
}

extension TeamDraftEditor {
    func discardTeamAlert(applying: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = applying
            ? L("Применить состав и удалить черновики плана?", "Apply the team and discard plan drafts?")
            : L("Удалить изменения в команде?", "Discard unsaved team changes?")
        alert.informativeText = applying
            ? L("После применения состава несохранённые заметки к плану исчезнут.",
                "Applying the team closes the editor. Unsent plan notes will be lost.")
            : L("Несохранённые изменения состава и заметки к плану будут потеряны.",
                "Unsaved team settings and unsent plan notes will be lost.")
        let keep = alert.addButton(withTitle:L("Продолжить редактирование", "Keep Editing"))
        let discard = alert.addButton(withTitle:applying ? L("Применить и удалить", "Apply and Discard") : L("Удалить", "Discard"))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = ""
        keep.keyEquivalent = "\u{1b}"
        return alert
    }

    func closeTeamEditor() {
        guard !writingTeamChanges, attachedSheet == nil, let parent = sheetParent else { return }
        guard hasDraft else { parent.endSheet(self); return }
        discardTeamAlert().beginSheetModal(for:self) { [weak self, weak parent] response in
            guard response == .alertSecondButtonReturn, let self, let parent,
                  self.sheetParent === parent, !self.writingTeamChanges else { return }
            parent.endSheet(self)
        }
    }

    func allowTeamQuit() -> Bool {
        guard !writingTeamChanges, attachedSheet == nil else { return false }
        return !hasDraft || discardTeamAlert().runModal() == .alertSecondButtonReturn
    }
}


enum LeaderMode: String, Codable, CaseIterable {
    case coordinate, develop

    var title: String {
        switch self {
        case .coordinate: return L("Только оркестрация", "Coordinate Only")
        case .develop: return L("Оркестрация + разработка", "Can Edit Code")
        }
    }
    var detail: String {
        switch self {
        case .coordinate: return L("Делегирует правки и команды. Ждёт событий, затем проверяет результат.", "Delegates edits and commands. Waits for events, then checks results.")
        case .develop: return L("Может менять файлы и запускать команды с выбранными правами.", "Can edit files and run commands with the selected permissions.")
        }
    }
}

// A preset names a CLI. A project's choice names a particular conversation.
// Both used the same keys before Preview 14, without an explicit mode.
struct TeamConfiguration<Leader: Codable & Equatable>: Codable, Equatable {
    let leader: Leader
    let roster: TeamRoster
    var profiles: [AgentKind] { roster.profiles }
    let isolated: Bool
    let mode: LeaderMode
    let github: Bool

    init(leader: Leader, profiles: [AgentKind], isolated: Bool, mode: LeaderMode = .coordinate,
         github: Bool = false) {
        self.init(leader:leader,roster:.legacy(profiles),isolated:isolated,mode:mode,github:github)
    }

    init(leader: Leader, roster: TeamRoster, isolated: Bool, mode: LeaderMode = .coordinate,
         github: Bool = false) {
        self.leader = leader
        self.roster = roster
        self.isolated = isolated || github
        self.mode = mode
        self.github = github
    }

    private enum CodingKeys: CodingKey { case leader, profiles, roster, isolated, mode, github }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy:CodingKeys.self)
        try values.encode(leader,forKey:.leader)
        try values.encode(profiles,forKey:.profiles)
        try values.encode(roster,forKey:.roster)
        try values.encode(isolated,forKey:.isolated)
        try values.encode(mode,forKey:.mode)
        try values.encode(github,forKey:.github)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        leader = try values.decode(Leader.self,forKey:.leader)
        roster = try values.decodeIfPresent(TeamRoster.self,forKey:.roster) ??
            .legacy(values.decode([AgentKind].self,forKey:.profiles))
        github = try values.decodeIfPresent(Bool.self,forKey:.github) ?? false
        isolated = try values.decode(Bool.self,forKey:.isolated) || github
        mode = try values.decodeIfPresent(LeaderMode.self,forKey:.mode) ?? .coordinate
    }
}

typealias ProjectTeam = TeamConfiguration<UUID>

extension ProjectTeam {
    func valid(in sessions: [Session]) -> Bool {
        sessions.contains { $0.id == leader && $0.kind.supportsLead(mode) && roster.valid(for:$0.kind) }
    }
}

enum TeamReadiness {
    // These are local checks on the project host. The authenticated branch
    // lookup and write permission check still happen only at assignment time.
    static func issue(_ code: String?, github: Bool) -> ProjectCreation.Issue? {
        let message: String
        switch code {
        case "ready": return nil
        case "folder":
            message = L("Папка проекта недоступна. Открой её снова.", "Project folder unavailable. Reopen the folder.")
        case "repository":
            message = github
                ? L("Для PR открой корень репозитория или выбери «Новый проект» → «Из GitHub». Состав команды остался в окне.",
                    "Open the repository root or choose New Project → From GitHub to use PRs. Your roster is still here.")
                : L("Открой корень Git-репозитория или отключи отдельные рабочие копии, чтобы работать в общей папке.",
                    "Open a Git repository root or turn off separate worktrees to share this folder.")
        case "commit":
            message = L("Для отдельных рабочих копий нужен первый коммит. Создай его в папке проекта и повтори попытку.",
                        "Separate worktrees need a first commit. Make one in the project folder and try again.")
        case "origin":
            message = L("Проверь origin. Для получения и отправки нужен один и тот же репозиторий github.com по SSH или HTTPS.",
                        "Check origin. Fetch and push must point to the same github.com repository over SSH or HTTPS.")
        case "gh":
            message = L("Нет GitHub CLI на устройстве проекта. Установи gh и войди в GitHub на этом устройстве.",
                        "GitHub CLI is missing on the project device. Install gh and sign in there.")
        default:
            message = L("Не удалось проверить Git. Убедись, что Git доступен в папке проекта, и повтори.",
                        "Couldn’t check Git. Verify Git is available in the project folder and retry.")
        }
        return ProjectCreation.Issue(message)
    }
}

enum TeamChoice: Equatable {
    case off, session(UUID), new(AgentKind)
}

struct TeamLaunch: Encodable {
    let prism = isPrism
    let agentAccess = AgentAccess.current.rawValue
    let live = 1
    let harness: AgentKind
    let standby: Bool
    let root: String
    let state: String
    let profiles: [String:String]
    let roster: TeamRoster
    let isolated: Bool
    let leader: UUID
    let mode: LeaderMode
    let github: Bool?
}

extension AgentRuntime {
    func reports(_ project: UUID) -> URL {
        let domain = previewTeams.contains(project) ? "art.nekyia.DesktopPreview" : appSupportID
        return URL(fileURLWithPath: environment["HOME"]!, isDirectory: true)
            .appendingPathComponent("Library/Application Support/\(domain)/Teams/v1", isDirectory: true)
            .appendingPathComponent(project.uuidString, isDirectory: true)
    }

    func teamSpec(_ session: Session, project: Project) throws -> String {
        let team = project.team.flatMap { $0.leader == session.id ? $0 : nil }
        guard session.kind.canLead, team?.valid(in:project.sessions) ?? true else {
            throw ProjectCreation.Issue(L("Проверь состав команды.", "Check the team roster."))
        }
        var profiles = [String:String]()
        for kind in team?.profiles ?? [] {
            guard let path = binary(kind) else {
                throw ProjectCreation.Issue(L("\(kind.title) не найден. Измени состав команды.", "\(kind.title) not found. Change the team roster."))
            }
            profiles[kind.rawValue] = path
        }
        let directory = reports(project.id)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attr = try fm.attributesOfItem(atPath: directory.path)
        guard attr[.type] as? FileAttributeType == .typeDirectory,
              attr[.ownerAccountID] as? UInt32 == geteuid(),
              (attr[.posixPermissions] as? Int ?? 0o777) & 0o077 == 0 else {
            throw ProjectCreation.Issue(L("Проверь права на папку отчётов команды.", "Check permissions for the team reports folder."))
        }
        let spec = TeamLaunch(harness:session.kind, standby:team == nil, root:project.path,
                              state:directory.path, profiles:profiles, roster:team?.roster ?? TeamRoster(),
                              isolated:team?.isolated ?? false, leader:session.id, mode:team?.mode ?? .develop,
                              github:team?.github == true ? true : nil)
        return String(decoding:try JSONEncoder().encode(spec),as:UTF8.self)
    }

    func launch(_ session: Session, project: Project, helper: URL?, picker: Bool = false) throws -> Launch {
        guard let solo = launch(session, in: project.url, picker: picker) else {
            throw ProjectCreation.Issue(L("\(session.kind.title) не найден в PATH. Установи CLI и повтори запуск.", "\(session.kind.title) not found in PATH. Install the CLI and try again."))
        }
        guard session.kind.supportsStandby || (session.kind.canLead && project.team != nil && project.leaderID == session.id) else {
            guard project.team?.leader != session.id else { throw ProjectCreation.Issue(L("Роль недоступна.", "Unsupported role.")) }
            return solo
        }
        guard let helper, FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw ProjectCreation.Issue(L("Не найден помощник команды. Проверь сборку.", "Team helper not found. Check the build."))
        }
        var args = ["lead",try teamSpec(session,project:project),session.kind.rawValue,solo.executable]
        switch session.kind {
        case .codex:
            // Reuse the native conversation selector, never the solo approval policy.
            if solo.arguments.first == "resume" { args.append("resume") }
            args += ["-c", "tui.terminal_title=[\"session-id\"]"]
            if let last = solo.arguments.last, UUID(uuidString: last) != nil { args.append(last) }
        case .pi, .claude, .opencode: args += solo.arguments.suffix(2)
        case .agentastic, .devin, .agy, .cursor, .daimon: break // The helper owns model and access flags.
        default: throw ProjectCreation.Issue(L("Недоступная роль для этого CLI.", "Unavailable role for this CLI."))
        }
        return Launch(executable: helper.path, arguments: args)
    }
}

extension Host {
    var teamProject:Project? {
        if case .project(let id) = location {return workspace.project(id)}
        guard location == .personal else {return nil}
        if let lab = window.canvas, lab.onDesk {return lab.focusedProjectID.flatMap(workspace.project)}
        return current.focus.flatMap(workspace.owner)
    }

    func openCurrentTeam() {
        guard !examples, let project = teamProject else {
            info(L("Выбери окно проекта, чтобы открыть команду.","Select a project pane to open its team."))
            return
        }
        teamPopover?.close()
        teamSettings(project.id)
    }

    func teamSettings(_ id: UUID, prefer: UUID? = nil) {
        guard !examples, let project = workspace.project(id), window.attachedSheet == nil else { return }
        if project.station != nil {
            openStationPool(project)
            return
        }
        presentTeamSheet(TeamPanel(host:self,project:project,prefer:prefer), for:project)
    }

    func canSwitchTeamMode(_ project: Project) -> Bool {
        guard !examples, changingRoles.isEmpty, let current = workspace.project(project.id) else { return false }
        return current.validStation && current.path == project.path && current.remote == project.remote &&
            current.station == project.station && current.leaderID == project.leaderID && current.team == project.team
    }

    // Retain the actual editor across the sheet transition, including incomplete rows.
    func presentTeamSheet(_ panel: any TeamDraftEditor, for project: Project, onClose: @escaping () -> Void = {}) {
        let team = panel as? TeamPanel
        teamPanel = team
        editingTeam = panel
        window.beginSheet(panel) { [weak self] response in
            team?.invalidate(switchingMode:response == .continue)
            self?.teamPanel = nil
            guard response == .continue else { self?.editingTeam = nil; onClose(); return }
            // AppKit still reports the outgoing panel as attached during completion.
            DispatchQueue.main.async { [weak self] in
                guard let self, window.attachedSheet == nil, canSwitchTeamMode(project) else { onClose(); return }
                openSwarm(project.id) { [weak self] requested in
                    let hasDraft = panel.hasDraft
                    guard let self, requested || hasDraft, canSwitchTeamMode(project),
                          window.attachedSheet == nil else { onClose(); return }
                    presentTeamSheet(panel,for:project,onClose:onClose)
                    team?.switchTab()
                }
            }
        }
    }

    // The PTY holder outlives the GUI. Do not label a still-running solo CLI as
    // a restricted leader or bind an overlapping instance to the same history.
    func configureTeam(_ id: UUID, choice: TeamChoice, profiles: [AgentKind], isolated: Bool,
                       mode: LeaderMode = .coordinate, github: Bool? = nil) async throws {
        try await configureTeam(id,choice:choice,roster:.legacy(profiles),isolated:isolated,
                                mode:mode,github:github)
    }

    func configureTeam(_ id: UUID, choice: TeamChoice, roster: TeamRoster, isolated: Bool,
                       mode: LeaderMode = .coordinate, github: Bool? = nil,
                       reconnect: Set<UUID> = [], refreshTools: Bool = false) async throws {
        guard let project = workspace.project(id), project.station == nil, !examples, changingRoles.isEmpty else {
            throw ProjectCreation.Issue(L("Проект недоступен.", "Project unavailable."))
        }
        var proposed = workspace
        let leader: UUID?
        switch choice {
        case .off: leader = nil
        case .session(let key): leader = key
        case .new(let kind):
            guard kind.canLead, let key = proposed.addTerminal(id, kind: kind) else {
                throw ProjectCreation.Issue(L("Для нового оркестратора нужно свободное окно.", "A new orchestrator needs a free window."))
            }
            leader = key
        }
        let hasWorkers = !roster.slots.isEmpty
        let useGitHub = github ?? project.team?.github ?? false
        let team = hasWorkers ? leader.map {
            ProjectTeam(leader: $0, roster: roster, isolated: isolated, mode: mode, github: useGitHub)
        } : nil
        guard proposed.setLeader(leader, for: id), proposed.setTeam(team, for: id) else {
            throw ProjectCreation.Issue(L("Проверь состав команды.", "Check the team roster."))
        }
        // Choosing a project lead without workers does not restart the CLI.
        if project.team == nil, team == nil {
            guard workspace.project(id)?.team == nil,
                  workspace.applyTeam(from: proposed, project: id) else {
                throw ProjectCreation.Issue(L("Проект изменился.", "The project changed."))
            }
            save()
            if case .new = choice, let leader {
                show(.project(id), focus: leader, animate: false)
            } else {
                show(location, animate: false)
            }
            return
        }
        // A tool refresh keeps the exact roster, model, role and session ID.
        // Ordinary Apply with an unchanged roster must remain a no-op.
        if team == project.team && !refreshTools { return }
        let change = TeamChange(previous:project.team,choice:choice,mode:mode,lead:roster.lead,
                                active:team != nil,sessions:project.sessions)
        let existing = change.existing
        // Reserve the role before yielding for a remote preflight.
        changingRoles = Set(existing + [leader].compactMap { $0 })
        defer { changingRoles.removeAll() }
        if !refreshTools, let team, team.isolated {
            let result = try await ProjectChannel(project,host:self).call(
                ["op":"team_readiness","github":team.github])
            if let issue = TeamReadiness.issue(result["requirement"] as? String, github:team.github) {
                throw issue
            }
            guard workspace.project(id)?.team == project.team, workspace.project(id)?.path == project.path,
                  workspace.project(id)?.remote == project.remote else {
                throw ProjectCreation.Issue(L("Проект изменился. Открой команду заново.", "The project changed. Reopen Team."))
            }
        }
        if refreshTools {
            guard let team, team == project.team, reconnect == [team.leader],
                  let session = workspace.session(team.leader) else {
                throw ProjectCreation.Issue(L("Состав изменился.", "The roster changed."))
            }
            _ = try checkedRefreshTarget(project)
            let state = try await ProjectChannel(project,host:self).call(
                ["op":"bridge_status","leader":team.leader.uuidString])
            guard let status = state["status"] as? String, ["outdated","unverified"].contains(status),
                  state["open"] as? Int == 0, workspace.session(team.leader)?.codexMarker == session.codexMarker else {
                throw ProjectCreation.Issue(L("Состояние команды изменилось. Проверь подключение и открытые задания.",
                                              "Check the connection and any open workers before restarting."))
            }
            if project.remote != nil, session.kind == .claude, state["claudeResume"] as? Bool != true {
                throw ProjectCreation.Issue(L("На сервере не найдена история Claude.", "Claude history unavailable on the server."))
            }
            _ = try checkedRefreshTarget(project)
        }
        guard let updated = proposed.project(id) else { throw ProjectCreation.Issue(L("Проект изменился.", "The project changed.")) }
        guard !existing.contains(where:{ windows[$0]?.opening == true }) else {
            throw ProjectCreation.Issue(L("Дождись подключения терминала.", "Wait for the terminal to connect."))
        }
        // A missing bridge never triggers an automatic retry via process termination.
        let restart = existing.filter { change.restartReason(for:$0) != nil || reconnect.contains($0) }
        // A permission or model change can require restarting the old lead.
        // A hot disable already checks the worker leases inside the bridge.
        if team == nil, let old = project.team?.leader, restart.contains(old) {
            let state = try await ProjectChannel(project,host:self).call(["op":"bridge_status","leader":old.uuidString])
            guard state["status"] as? String == "offline" || state["open"] as? Int == 0 else {
                throw ProjectCreation.Issue(L("Сначала заверши исполнителей во вкладке «Задания». Их терминалы остаются открыты.",
                                              "First stop the workers in the Tasks tab. Their terminals stay open."))
            }
        }
        let hot = existing.filter { !restart.contains($0) && (project.remote != nil || SessionSocket(id:$0).exists) }
        if let leader, team != nil, let session = proposed.session(leader) {
            if let remote = project.remote {
                guard session.kind.supportsRemote,
                      roster.profiles.allSatisfy(\.supportsRemote),
                      remote.agents.contains(session.kind),
                      roster.profiles.allSatisfy(remote.agents.contains) else {
                    throw SSHIssue(L("Проверь список установленных агентов Linux.", "Check the installed Linux agents."))
                }
            } else if !hot.contains(leader) {
                try HistoryStore(runtime.environment).check(session,cwd:updated.path,preparing:false)
                _ = try runtime.launch(session, project: updated, helper: Self.teamHelper)
            }
        }
        let runtime = self.runtime, helper = Self.teamHelper
        var applied = [UUID]()
        do {
            // Moving a role between two compatible terminals first releases
            // the old role. Restore it if the second terminal rejects the update.
            for sid in hot {
                if try await Task.detached(operation: {
                    try runtime.updateTeam(updated,id:sid,helper:helper)
                }).value { applied.append(sid) }
            }
            if !restart.isEmpty {
                try await restartTeamSessions(restart,project:project,
                    handingOff:team != nil && leader != nil && leader == project.team?.leader)
            }
            // A closed pane needs to be recreated for the next launch, but
            // the holder of a live pane must never receive a stop command.
            let closed = existing.filter { !restart.contains($0) && !applied.contains($0) }
            if !closed.isEmpty { discard(closed,terminate:false) }
            guard workspace.project(id)?.team == project.team,
                  workspace.applyTeam(from: proposed, project: id) else { throw ProjectCreation.Issue(L("Проект изменился.", "The project changed.")) }
        } catch {
            for sid in applied.reversed() {
                guard (try? await Task.detached(operation: {
                    try runtime.updateTeam(project,id:sid,helper:helper)
                }).value) == true else {
                    throw ProjectCreation.Issue(L("Не удалось вернуть прежний состав. Проверь подключение оркестратора.", "Couldn't restore the previous roster. Check the orchestrator connection."))
                }
            }
            throw error
        }
        changingRoles.removeAll()
        save()
        if let leader, !current.displayed.contains(leader) {
            show(.project(id), focus: leader, animate: false)
        } else {
            show(location, focus: leader, animate: false)
        }
        if let leader,workspace.session(leader)?.history != nil,let pane = windows[leader],!pane.started {
            pane.start(explicit:true)
        }
    }

    private func restartTeamSessions(_ ids:[UUID], project:Project, handingOff:Bool) async throws {
        if let remote = project.remote {
            try await Task.detached {
                let ssh = try RemoteSSH(remote)
                for sid in ids { try ssh.stop(sid, handingOff: handingOff ? project.id : nil) }
            }.value
        } else if handingOff, let leader = project.team?.leader, SessionSocket(id:leader).exists {
            guard let helper = Self.teamHelper else { throw ProjectCreation.Issue(L("Не найден помощник команды.", "Team helper not found.")) }
            let directory = runtime.reports(project.id)
            try await Task.detached {
                let task = Process()
                task.executableURL = helper
                task.arguments = ["handoff",directory.path,leader.uuidString]
                task.standardInput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                try task.run()
                task.waitUntilExit()
                guard task.terminationStatus == 0 else {
                    throw ProjectCreation.Issue(L("Не удалось передать задания. Если есть исполнители из прежней версии, дождись их завершения.", "Couldn't hand off tasks. If workers from the previous version are still running, wait for them to finish."))
                }
            }.value
        }
        guard discard(ids,terminate:project.remote == nil) else { throw ProjectCreation.Issue(L("Не удалось остановить прежний процесс.", "Couldn't stop the previous process.")) }
        for _ in 0..<80 {
            if !ids.contains(where: { SessionSocket(id: $0).exists }) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ProjectCreation.Issue(L("Предыдущий процесс ещё работает. Роль не изменена.", "The previous process is still running. The role was not changed."))
    }

    static var teamHelper: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("nekyia-team")
    }
}
