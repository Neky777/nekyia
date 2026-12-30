import Foundation

/// Read-only state for the native Graph views. The adapter never starts a
/// worker, never asks a model for anything and never inspects a terminal.
struct GraphActivity: Equatable {
    var tasks: [Item] = []
    var agents: [Item] = []
    var notice: String? = nil

    @MainActor final class Reader {
        var lastPlan: GraphActivityPlan?
        private var localPlanProject: UUID?
        private var localPlanStamp: PlanFileStamp?

        func shouldLoadPlan(project: UUID, stamp: PlanFileStamp?) -> Bool {
            guard let stamp, lastPlan != nil, localPlanProject == project,
                  localPlanStamp == stamp else { return true }
            return false
        }

        func rememberPlan(_ plan: GraphActivityPlan, project: UUID, stamp: PlanFileStamp?) {
            lastPlan = plan
            localPlanProject = project
            localPlanStamp = stamp
        }

        func forgetLocalPlan(project: UUID) {
            guard localPlanProject == project else { return }
            lastPlan = nil
            localPlanProject = nil
            localPlanStamp = nil
        }
    }

    struct PlanFileStamp: Equatable, Sendable {
        let device, inode, size, mode, owner: UInt64
        let modifiedSeconds, modifiedNanoseconds: Int64
        let changedSeconds, changedNanoseconds: Int64

        static func read(_ url: URL) -> Self? {
            var info = stat()
            guard lstat(url.path,&info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Self(device:UInt64(truncatingIfNeeded:info.st_dev),
                        inode:UInt64(truncatingIfNeeded:info.st_ino),
                        size:UInt64(truncatingIfNeeded:info.st_size),
                        mode:UInt64(truncatingIfNeeded:info.st_mode),
                        owner:UInt64(truncatingIfNeeded:info.st_uid),
                        modifiedSeconds:Int64(info.st_mtimespec.tv_sec),
                        modifiedNanoseconds:Int64(info.st_mtimespec.tv_nsec),
                        changedSeconds:Int64(info.st_ctimespec.tv_sec),
                        changedNanoseconds:Int64(info.st_ctimespec.tv_nsec))
        }
    }

    struct Item: Equatable {
        let id: String
        let title: String
        var subtitle: String
        let detail: String
        var parents: [String]
        var active: Bool
        var blocked: Bool
        let session: UUID?
        let paths: [String]
        let url: URL?
        var harness: AgentKind? = nil
    }
}

/// The data read for one graph refresh. The pure `assemble` step below keeps
/// the presentation rules testable without constructing a Host.
struct GraphActivitySnapshot {
    let project: Project
    let plan: GraphActivityPlan?
    let reports: [TeamReport]
    let swarm: SwarmSnapshot?
}

struct GraphActivityPlan {
    let plan: TeamPlan
    let details: [String: TeamPlan.Detail]
}

extension GraphActivity {
    /// Reads plan dependencies, team reports and the latest swarm snapshot.
    /// Every channel call is an existing read-only project helper operation.
    @MainActor
    static func read(host: Host, project: Project, reader:Reader, planVisible:Bool) async -> GraphActivity {
        let current = host.workspace.project(project.id) ?? project
        var notices = [String]()
        var reports = [TeamReport]()

        if let feed = host.feeds[current.id], feed.availability.phase == .current {
            reports = Array(feed.jobs.prefix(40))
        } else if current.remote == nil {
            let directory = host.runtime.reports(current.id)
            reports = await Task.detached(priority: .utility) {
                TeamReport.recent(directory, limit: 40)
            }.value
        } else if current.team != nil {
            notices.append(L("Отчёты команды появятся после подключения к проекту.",
                             "Team reports will appear after the project is connected."))
        }

        var plan: GraphActivityPlan?
        let swarm = host.swarmChats[current.id]?.snapshot
        let localPlanURL = host.runtime.reports(current.id).appendingPathComponent(".plan-v1")
        let localPlan = current.remote == nil && FileManager.default.fileExists(atPath:localPlanURL.path)
        if current.remote == nil, !localPlan { reader.forgetLocalPlan(project:current.id) }
        let localStamp = localPlan ? PlanFileStamp.read(localPlanURL) : nil
        if planVisible, current.team != nil || localPlan, !Task.isCancelled {
            if localPlan, !reader.shouldLoadPlan(project:current.id, stamp:localStamp) {
                plan = reader.lastPlan
            } else {
                let channel = ProjectChannel(current, host: host)
                do {
                    let loaded = try await loadPlan(channel, previous:reader.lastPlan)
                    if !Task.isCancelled {
                        plan = loaded
                        let after = localPlan ? PlanFileStamp.read(localPlanURL) : nil
                        reader.rememberPlan(loaded, project:current.id,
                                            stamp:localStamp == after ? after : nil)
                    }
                } catch is CancellationError {
                    // A cancelled poll returns whatever was already collected.
                } catch {
                    // A transient helper failure must not blank an already loaded graph.
                    plan = reader.lastPlan
                    notices.append(L("Не удалось загрузить план проекта.",
                                     "Couldn’t load the project plan."))
                }
            }
        }
        var result = assemble(GraphActivitySnapshot(project: current, plan: plan,
                                                     reports: reports, swarm: swarm))
        for i in result.agents.indices {
            guard let id = result.agents[i].session, let view = host.windows[id] else {continue}
            let state = view.activity
            result.agents[i].active = state == .working
            result.agents[i].blocked = state == .failed || state == .waiting
            result.agents[i].subtitle += " · " + state.label
        }
        if !notices.isEmpty { result.notice = notices.joined(separator: " ") }
        return result
    }

    private static func loadPlan(_ channel: ProjectChannel, previous:GraphActivityPlan?) async throws -> GraphActivityPlan {
        let summary: TeamPlan = try await channel.planReply(["op": "plan_resume"])
        try Task.checkCancellation()
        if let previous, previous.plan == summary, previous.details.count == summary.steps.count { return previous }
        guard !summary.steps.isEmpty else {
            return GraphActivityPlan(plan: summary, details: [:])
        }
        let ids = Array(summary.steps.prefix(32).map(\.id))
        var details = [String: TeamPlan.Detail]()
        var index = 0
        while index < ids.count {
            try Task.checkCancellation()
            let end = min(index + 4, ids.count)
            let chunk = Array(ids[index..<end])
            let rows = await withTaskGroup(of: (String, TeamPlan.Detail?).self) { group in
                for id in chunk {
                    group.addTask {
                        guard !Task.isCancelled else { return (id, nil) }
                        let detail: TeamPlan.Detail? = try? await channel.planReply([
                            "op": "plan_detail", "id": id
                        ])
                        return (id, detail)
                    }
                }
                var found = [String: TeamPlan.Detail]()
                for await (id, detail) in group {
                    if let detail, detail.revision == summary.revision { found[id] = detail }
                }
                return found
            }
            for (id, detail) in rows { details[id] = detail }
            index = end
        }
        try Task.checkCancellation()
        return GraphActivityPlan(plan: summary, details: details)
    }

    /// Builds both tabs from already-read data without adding a single edge
    /// that is not present in the plan, a report, or the swarm snapshot.
    static func assemble(_ snapshot: GraphActivitySnapshot) -> GraphActivity {
        let project = snapshot.project
        let plan = snapshot.plan?.plan
        let details = snapshot.plan?.details ?? [:]
        let steps = plan?.steps ?? []
        let stepIDs = Set(steps.map(\.id))

        var reports = [TeamReport]()
        var seenReports = Set<String>()
        for report in snapshot.reports.prefix(40) where seenReports.insert(report.id).inserted {
            reports.append(report)
        }
        var reportByID = [String: TeamReport]()
        for report in reports where reportByID[report.id] == nil {
            reportByID[report.id] = report
        }

        let team = project.team
        let teamLeader = project.station == nil ? project.sessions.first { $0.id == project.leaderID && $0.kind.canLead } : nil
        let leadID = teamLeader.map { "lead:" + $0.id.uuidString.lowercased() }

        let swarm = snapshot.swarm
        let hasSwarm = swarm.map { $0.status != .none && !$0.id.isEmpty } ?? false
        var swarmMembers = [String: SwarmMember]()
        if hasSwarm, let swarm {
            for member in swarm.members where !member.id.isEmpty && swarmMembers[member.id] == nil {
                swarmMembers[member.id] = member
            }
        }

        var tasks = [Item]()
        for step in steps {
            let detail = details[step.id]
            var parents = [String]()
            for dep in detail?.step.deps ?? [] where stepIDs.contains(dep) && dep != step.id {
                let parent = "plan:" + dep
                if !parents.contains(parent) { parents.append(parent) }
            }
            let job = step.job.flatMap { reportByID[$0] }
            tasks.append(planItem(step: step, plan: plan, detail: detail, job: job, parents: parents))
        }
        for report in reports {
            let parents = unique(steps.filter { $0.job == report.id }.map { "plan:" + $0.id })
            tasks.append(reportTaskItem(report, parents: parents))
        }
        if hasSwarm, let swarm {
            tasks.append(swarmTaskItem(swarm))
        }

        var agents = [Item]()
        if let teamLeader, let leadID {
            agents.append(leadAgentItem(teamLeader, team: team, id: leadID))
        }
        for session in project.sessions.prefix(64) {
            if let teamLeader, session.id == teamLeader.id { continue }
            agents.append(sessionAgentItem(session, hasTeam: team != nil))
        }
        var representedWorkers = Set<String>()
        for report in reports {
            var parents = [String]()
            if swarmMembers[report.id] == nil, let teamLeader, let leadID, reportLeaderMatches(report, teamLeader) {
                parents.append(leadID)
            }
            let member = swarmMembers[report.id]
            agents.append(workerAgentItem(report, parents: parents, swarm: hasSwarm ? swarm : nil,
                                          member: member))
            representedWorkers.insert(report.id)
        }
        if hasSwarm, let swarm {
            var seen = Set<String>()
            for member in swarm.members where !member.id.isEmpty &&
                !representedWorkers.contains(member.id) && seen.insert(member.id).inserted {
                let id = "swarm-member:" + swarm.id + ":" + member.id
                agents.append(swarmMemberItem(member, swarm: swarm, id: id))
            }
        }

        if hasSwarm, let swarm {
            // Only draw observed, directed exchanges between current peers.
            // Broadcasts and user corrections do not confer a reporting line.
            func peerID(_ id: String) -> String {
                representedWorkers.contains(id) ? "worker:" + id : "swarm-member:" + swarm.id + ":" + id
            }
            var incoming = [String:[String]]()
            for event in swarm.events.suffix(80) where event.kind == .peer && event.round == swarm.round {
                guard let from = event.member, let to = event.to, from != to,
                      swarmMembers[from] != nil, swarmMembers[to] != nil else { continue }
                incoming[peerID(to), default: []].append(peerID(from))
            }
            for i in agents.indices {
                if let peers = incoming[agents[i].id] { agents[i].parents = unique(peers) }
            }
        }
        return GraphActivity(tasks: tasks, agents: agents)
    }
}

// MARK: - Item builders

private extension GraphActivity {
    static func planItem(step: TeamPlan.Row, plan: TeamPlan?, detail: TeamPlan.Detail?,
                         job: TeamReport?, parents: [String]) -> Item {
        let status = planStatusLabel(step.status)
        let title = cleanLine(step.title, limit: 120) ?? step.id
        var subtitle = status
        if let job, let jobTitle = TeamText.line(job.title ?? "", limit: 48)?.text {
            subtitle += " · " + jobTitle
        }
        var lines = [
            "\(L("Статус", "Status")): \(status) (\(step.status.rawValue))"
        ]
        if let plan {
            let name = cleanLine(plan.title, limit: 80) ?? L("Без названия", "Untitled")
            lines.append("\(L("План", "Plan")): \(name) · \(L("версия", "revision")) \(plan.revision)")
        }
        let deps = detail?.step.deps ?? []
        if deps.isEmpty {
            lines.append(L("Зависимостей нет.", "No dependencies."))
        } else {
            let rows = deps.map { dep -> String in
                let row = plan?.steps.first { $0.id == dep }
                let state = row.map { planStatusLabel($0.status) } ?? L("Неизвестно", "Unknown")
                let name = cleanLine(row?.title ?? dep, limit: 80) ?? dep
                return "• \(name) [\(dep)] — \(state)"
            }
            lines.append(L("Зависимости", "Dependencies") + ":\n" + rows.joined(separator: "\n"))
        }
        if let detail {
            lines.append("\(L("Контрольные точки", "Checkpoints")): \(detail.step.checkpoints.count)/32")
            if let latest = detail.step.checkpoints.last {
                if let note = latest.note, let text = TeamText.line(note, limit: 400)?.text {
                    lines.append("\(L("Последнее событие", "Latest event")): \(text)")
                }
                let artifacts = (latest.artifacts ?? []).compactMap(relativePath)
                if !artifacts.isEmpty {
                    lines.append("\(L("Артефакты", "Artifacts")): " + artifacts.joined(separator: ", "))
                }
            }
        }
        if let job {
            lines.append("\(L("Задание", "Task")): \(reportTitle(job))")
            lines.append("\(L("Исполнитель", "Worker")): \(job.stateLabel) · \(job.profileTitle)")
            appendReportFacts(job, to: &lines, limit: 500)
        } else if let jobID = step.job {
            lines.append("\(L("Задание", "Task")): \(jobID) — " +
                         L("отчёт недоступен", "report unavailable"))
        }
        return Item(id: "plan:" + step.id, title: title, subtitle: subtitle,
                    detail: lines.joined(separator: "\n"), parents: parents,
                    active: step.status == .running,
                    blocked: step.status == .blocked || job?.needsHelp == true,
                    session: job?.workerID, paths: planPaths(detail, job: job),
                    url: job?.github?.link)
    }

    static func reportTaskItem(_ report: TeamReport, parents: [String]) -> Item {
        let lines = reportDetailLines(report, limit: 900)
        let subtitle = [report.stateLabel, report.profileTitle].joined(separator: " · ")
        return Item(id: "task:" + report.id, title: reportTitle(report), subtitle: subtitle,
                    detail: lines.joined(separator: "\n"), parents: parents,
                    active: report.running, blocked: report.needsHelp,
                    session: report.workerID, paths: reportPaths(report),
                    url: report.github?.link)
    }

    static func leadAgentItem(_ session: Session, team: ProjectTeam?, id: String) -> Item {
        let title = cleanLine(session.displayName, limit: 120) ?? session.kind.title
        let role = L("Ведущий", "Lead")
        let subtitle = "\(role) · \(session.kind.title)"
        var lines = [
            "\(L("Роль", "Role")): \(role)",
            "\(L("Инструмент", "Harness")): \(session.kind.title)"
        ]
        if team == nil {
            lines.append(LeaderMode.develop.title)
        }
        if let team {
            lines.append("\(L("Режим", "Mode")): \(team.mode.title)")
            lines.append("\(L("Изоляция", "Isolation")): " +
                         (team.isolated ? L("да", "yes") : L("нет", "no")))
            lines.append("\(L("Участников", "Workers")): \(team.roster.slots.reduce(0) { $0 + $1.quantity })")
        }
        return Item(id: id, title: title, subtitle: subtitle,
                    detail: lines.joined(separator: "\n"), parents: [], active: false,
                    blocked: false, session: session.id, paths: [], url: nil, harness: session.kind)
    }

    static func sessionAgentItem(_ session: Session, hasTeam: Bool) -> Item {
        let title = cleanLine(session.displayName, limit: 120) ?? session.kind.title
        let role = hasTeam ? L("Отдельная сессия", "Solo session") : L("Сессия", "Session")
        let subtitle = "\(role) · \(session.kind.title)"
        let detail = [
            "\(L("Роль", "Role")): \(role)",
            "\(L("Инструмент", "Harness")): \(session.kind.title)"
        ].joined(separator: "\n")
        return Item(id: "session:" + session.id.uuidString.lowercased(), title: title,
                    subtitle: subtitle, detail: detail, parents: [], active: false,
                    blocked: false, session: session.id, paths: [], url: nil, harness: session.kind)
    }

    static func workerAgentItem(_ report: TeamReport, parents: [String], swarm: SwarmSnapshot?,
                                member: SwarmMember?) -> Item {
        let role = member == nil ? L("Исполнитель", "Worker") : L("Участник роя", "Swarm peer")
        let subtitle = [role, report.stateLabel, report.profileTitle].joined(separator: " · ")
        var lines = reportDetailLines(report, limit: 700)
        if let swarm, let member {
            lines.append("\(L("Рой", "Swarm")): \(swarmStatusLabel(swarm.status)) · " +
                         "\(memberStatusLabel(member.status)) · \(swarmRound(swarm))")
        }
        if let member, report.report?.isEmpty != false {
            if let body = cleanDetail(member.report, limit: 400), !body.isEmpty {
                lines.append("\(L("Отчёт участника", "Peer report")):\n\(body)")
            }
        }
        if let swarm, let member, let event = latestSwarmEvent(swarm, member: member.id) {
            lines.append("\(L("Событие", "Event")): \(event)")
        }
        let blocked = report.needsHelp || member.map { memberStatusBlocked($0.status) } == true
        let name = cleanLine(member?.name, limit: 120)
        if name != nil { lines.insert(reportTitle(report), at: 0) }
        return Item(id: "worker:" + report.id, title: name ?? reportTitle(report), subtitle: subtitle,
                    detail: lines.joined(separator: "\n"), parents: parents,
                    active: report.running, blocked: blocked, session: report.workerID,
                    paths: reportPaths(report), url: report.github?.link, harness: report.profile)
    }

    static func swarmMemberItem(_ member: SwarmMember, swarm: SwarmSnapshot, id: String) -> Item {
        let harness = swarmProfileTitle(member.profile)
        let role = L("Участник роя", "Swarm peer")
        let subtitle = [role, memberStatusLabel(member.status), harness].joined(separator: " · ")
        let title = cleanLine(member.name, limit: 120) ?? harness
        var lines = [
            "\(L("Статус", "Status")): \(memberStatusLabel(member.status)) (\(member.status))",
            "\(L("Инструмент", "Harness")): \(harness)",
            "\(L("Рой", "Swarm")): \(swarmStatusLabel(swarm.status)) · \(swarmRound(swarm))"
        ]
        if let report = cleanDetail(member.report, limit: 700), !report.isEmpty {
            lines.append("\(L("Отчёт", "Report")):\n\(report)")
        }
        if let event = latestSwarmEvent(swarm, member: member.id) {
            lines.append("\(L("Событие", "Event")): \(event)")
        }
        let running = swarm.status == .running && memberStatusRunning(member.status)
        return Item(id: id, title: title, subtitle: subtitle,
                    detail: lines.joined(separator: "\n"), parents: [],
                    active: running, blocked: memberStatusBlocked(member.status),
                    session: nil, paths: [], url: nil,
                    harness: member.profile.split(separator:":").first.flatMap { AgentKind(rawValue:String($0)) })
    }

    static func swarmTaskItem(_ swarm: SwarmSnapshot) -> Item {
        let title = cleanLine(swarm.task, limit: 120) ?? L("Рой", "Swarm")
        let subtitle = [swarmStatusLabel(swarm.status), swarmRound(swarm)].joined(separator: " · ")
        var lines = [
            "\(L("Статус", "Status")): \(swarmStatusLabel(swarm.status)) (\(swarm.status.rawValue))",
            "\(L("Раунд", "Round")): \(swarm.round)/\(max(swarm.rounds, swarm.round))",
            "\(L("Участники", "Peers")): \(swarm.members.count)/\(swarm.maxPeers)"
        ]
        if let task = cleanDetail(swarm.task, limit: 500), !task.isEmpty {
            lines.append("\(L("Общая задача", "Shared task")):\n\(task)")
        }
        if let error = cleanDetail(swarm.error, limit: 400), !error.isEmpty {
            lines.append("\(L("Ошибка", "Error")): \(error)")
        }
        let members = swarm.members.map { member -> String in
            let name = cleanLine(member.name, limit: 40) ?? swarmProfileTitle(member.profile)
            return "• \(name) — \(memberStatusLabel(member.status))"
        }
        if !members.isEmpty {
            lines.append(L("Состав", "Members") + ":\n" + members.joined(separator: "\n"))
        }
        if let event = latestSwarmEvent(swarm) {
            lines.append("\(L("Последнее событие", "Latest event")): \(event)")
        }
        let blocked = swarm.status == .failed || swarm.status == .timeout
        return Item(id: "swarm:" + swarm.id, title: title, subtitle: subtitle,
                    detail: lines.joined(separator: "\n"), parents: [],
                    active: swarm.status == .running, blocked: blocked,
                    session: nil, paths: [], url: nil)
    }
}

// MARK: - Shared details

private extension GraphActivity {
    static func reportDetailLines(_ report: TeamReport, limit: Int) -> [String] {
        var lines = [
            "\(L("Статус", "Status")): \(report.stateLabel) (\(report.status))",
            "\(L("Инструмент", "Harness")): \(report.profile.title)",
            "\(L("Модель", "Model")): \(report.profileTitle)"
        ]
        appendReportFacts(report, to: &lines, limit: limit)
        return lines
    }

    static func appendReportFacts(_ report: TeamReport, to lines: inout [String], limit: Int) {
        if let blocker = report.blocker, !blocker.isEmpty {
            let label = report.blockerLabel ?? L("Нужна помощь", "Needs help")
            lines.append("\(L("Блокер", "Blocker")): \(label) (\(cleanLine(blocker, limit: 160) ?? ""))")
        }
        if let start = timeText(report.recordedStart) {
            lines.append("\(L("Начато", "Started")): \(start)")
        }
        if let finish = timeText(report.finished) {
            lines.append("\(L("Завершено", "Finished")): \(finish)")
        }
        if let help = timeText(report.helpAt) {
            lines.append("\(L("Запрос помощи", "Help requested")): \(help)")
        }
        if let body = cleanDetail(report.text, limit: limit), !body.isEmpty {
            lines.append("\(L("Отчёт", "Report")):\n\(body)")
        }
    }

    static func reportTitle(_ report: TeamReport) -> String {
        cleanLine(report.title, limit: 120) ?? (L("Задание", "Task") + " " + String(report.id.prefix(8)))
    }

    static func reportLeaderMatches(_ report: TeamReport, _ leader: Session) -> Bool {
        guard let raw = report.leader?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, let id = UUID(uuidString: raw) else { return false }
        return id == leader.id
    }

    static func reportPaths(_ report: TeamReport) -> [String] {
        var paths = [String]()
        if let evidence = report.evidence, !evidence.shared {
            paths = evidence.files.compactMap { relativePath($0) }
        }
        paths.append(contentsOf: report.assignedPaths.prefix(64).compactMap(relativePath))
        if !paths.isEmpty { return Array(unique(paths).prefix(32)) }
        guard let workspace = relativePath(report.workspace), workspace != report.id else {return []}
        return [workspace]
    }

    static func planPaths(_ detail: TeamPlan.Detail?, job: TeamReport?) -> [String] {
        var paths = [String]()
        if let detail {
            for checkpoint in detail.step.checkpoints.reversed() {
                paths.append(contentsOf: (checkpoint.artifacts ?? []).compactMap(relativePath))
            }
        }
        if let job { paths.append(contentsOf: reportPaths(job)) }
        return Array(unique(paths).prefix(16))
    }

    static func relativePath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, path.utf8.count <= 256 else { return nil }
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\\") else { return nil }
        guard path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return path
    }

    static func cleanLine(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        return TeamText.line(raw, limit: limit)?.text
    }

    static func cleanDetail(_ raw: String?, limit: Int) -> String? {
        guard let raw, !raw.isEmpty, limit > 0 else { return nil }
        var view = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if scalar == "\n" || scalar == "\t" {
                view.append(scalar)
                continue
            }
            let category = scalar.properties.generalCategory
            if category != .control && category != .format { view.append(scalar) }
        }
        let cleaned = String(view).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.unicodeScalars.count <= limit { return cleaned }
        var shortened = String.UnicodeScalarView()
        for scalar in cleaned.unicodeScalars.prefix(max(0, limit - 1)) { shortened.append(scalar) }
        shortened.append("…")
        return String(shortened)
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    static func timeText(_ time: TimeInterval?) -> String? {
        guard let time, time > 0, time.isFinite else { return nil }
        return Date(timeIntervalSince1970: time).formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - Plan and swarm vocabulary

private extension GraphActivity {
    static func planStatusLabel(_ status: TeamPlan.Status) -> String {
        switch status {
        case .pending: return L("Ожидает", "Pending")
        case .running: return L("В работе", "In progress")
        case .blocked: return L("Заблокирован", "Blocked")
        case .interrupted: return L("Прерван", "Interrupted")
        case .done: return L("Завершён", "Done")
        }
    }

    static func swarmStatusLabel(_ status: SwarmRunStatus) -> String {
        switch status {
        case .none: return L("Рой не запущен", "No active swarm")
        case .running: return L("Рой выполняется", "Swarm running")
        case .done: return L("Рой завершён", "Swarm complete")
        case .cancelled: return L("Рой отменён", "Swarm cancelled")
        case .failed: return L("Ошибка роя", "Swarm failed")
        case .timeout: return L("Время истекло", "Swarm timed out")
        }
    }

    static func memberStatusLabel(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "idle", "done", "completed", "complete", "finished", "ok", "success":
            return L("Готово", "Done")
        case "running", "active", "working", "in_progress":
            return L("В работе", "Running")
        case "pending", "queued", "waiting":
            return L("Ожидает", "Pending")
        case "failed", "error", "errored":
            return L("Ошибка", "Failed")
        case "cancelled", "canceled":
            return L("Отменён", "Cancelled")
        case "timeout", "timed_out", "timedout":
            return L("Время истекло", "Timed out")
        case let value:
            return value.isEmpty ? L("Нет статуса", "No status") : raw
        }
    }

    static func memberStatusRunning(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "running" || value == "active" || value == "working" || value == "in_progress"
    }

    static func memberStatusBlocked(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "failed" || value == "error" || value == "errored" ||
            value == "blocked" || value == "timeout" || value == "timed_out" || value == "timedout"
    }

    static func swarmRound(_ swarm: SwarmSnapshot) -> String {
        let total = max(swarm.rounds, swarm.round)
        return total > 0
            ? L("Раунд \(swarm.round) из \(total)", "Round \(swarm.round) of \(total)")
            : L("Раунд \(swarm.round)", "Round \(swarm.round)")
    }

    static func swarmProfileTitle(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return L("Исполнитель", "Peer") }
        let pieces = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = pieces.first, let kind = AgentKind(rawValue: String(first)) else { return value }
        var parts = [kind.title]
        if pieces.count > 1 {
            let tail = String(pieces[1])
            let modelAndEffort = tail.split(separator: "#", maxSplits: 1,
                                           omittingEmptySubsequences: true)
            if let model = modelAndEffort.first, !model.isEmpty { parts.append(String(model)) }
            if modelAndEffort.count > 1, !modelAndEffort[1].isEmpty {
                parts.append(String(modelAndEffort[1]))
            }
        }
        return parts.joined(separator: " · ")
    }

    static func latestSwarmEvent(_ swarm: SwarmSnapshot, member: String? = nil) -> String? {
        let candidate = swarm.events.last { event in
            if let member, event.member != member { return false }
            return event.kind != .system
        }
        guard let event = candidate else { return nil }
        guard let text = cleanLine(event.text, limit: 300) else { return nil }
        let author = cleanLine(event.author, limit: 40)
        let who = author.map { "\($0): " } ?? ""
        return "\(event.kind.rawValue) #\(event.seq) · \(who)\(text)"
    }
}
