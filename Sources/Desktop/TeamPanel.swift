import AppKit
import Darwin

struct TeamReport: Decodable, Equatable {
    let id: String
    let profile: AgentKind
    let slot: String?
    let recordedStart: TimeInterval?
    // Existing sort and freshness checks use a nonoptional Unix timestamp.
    // Keep undated reports last without presenting the epoch as a start.
    var started: TimeInterval { recordedStart ?? 0 }
    private(set) var status: String
    let interactive: Bool?
    let terminal: UUID?
    var workerID: UUID? {
        guard interactive == true, live, let terminal, id.utf8.count == 24,
              terminal.uuidString.replacingOccurrences(of:"-",with:"") == "A16E0000" + id.uppercased()
        else { return nil }
        return terminal
    }
    let branch: String?
    let report: String?
    let preview: String?
    let steps: [String]?
    // A partial set of counters is unknown. It must not hide the task or
    // make an entire remote snapshot undecodable.
    private struct ReportUsage: Decodable, Equatable {
        let counters: TokenUsage?
        init(from decoder:Decoder) { counters = try? TokenUsage(from:decoder) }
    }
    private let declaredPaths: Reported<[String]>?
    var assignedPaths: [String] { declaredPaths?.value ?? [] }
    private let reportedUsage: ReportUsage?
    var usage: TokenUsage? { reportedUsage?.counters }
    let samples: [WorkerUsagePoint]?
    let leader: String?
    let model: String?
    let requestedModel: String?
    let effort: String?
    var profileTitle: String {
        ModelChoice(model:requestedModel ?? model,effort:effort).label(profile.title)
    }
    let costUSD: Double?
    let thread: String?
    let workspace: String?
    let finished: TimeInterval?

    let title: String?
    let blocker: String?
    private let terminalHint: Reported<WorkerHint>?
    private let hintAt: Reported<TimeInterval>?
    var hint: WorkerHint? {
        guard running, blocker == nil, replacement == nil else { return nil }
        return terminalHint?.value
    }
    var hintTime: TimeInterval? { hint == nil ? nil : hintAt?.value }
    var inspectTerminal: Bool { hint != nil && workerID != nil }
    let replacement: String?
    let retryOf: String?
    let repliedAt: TimeInterval?
    let messageAt: TimeInterval?
    let helpAt: TimeInterval?
    let resourceAt: TimeInterval?
    // Optional evidence and review metadata (Alpha 47/49). Each field is
    // wrapped so malformed JSON stays unknown instead of dropping the task.
    struct GitHubTask: Decodable, Equatable {
        let url: String?
        var phase: String?
        let error: String?
        let sha: String?
        let pull: Bool?
        let review: Bool?
        var decision: String?
        var link: URL? {
            guard let url, url.utf8.count <= 320,
                  url.range(of: #"^https://github\.com/[\w.-]+/[\w.-]+/(issues|pull)/[1-9][0-9]*\z"#,
                            options:.regularExpression) != nil else { return nil }
            return URL(string:url)
        }
    }
    private let githubValue: Reported<GitHubTask>?
    private let recordedTurn: Reported<UInt64>?
    private var localGitHub: GitHubTask?
    var github: GitHubTask? { localGitHub ?? githubValue?.value }

    // A PR can be reviewed or merged after the author terminal is closed.
    // Linux sends the resolved snapshot. On Mac read the lead's separate
    // ledger without ever altering the original report or trusting old votes.
    private struct PRDecision: Decodable {
        let id, leader, sha, decision: String
        let turn: UInt64
    }

    private mutating func refreshDecision(in directory: URL) {
        guard var task = githubValue?.value, task.pull == true, task.review != true else { return }
        task.decision = nil
        defer { localGitHub = task }
        guard task.phase == "ready", id.utf8.count == 24, id.allSatisfy(\.isHexDigit),
              let sha = task.sha, sha.utf8.count == 40, sha.allSatisfy(\.isHexDigit),
              let turn = recordedTurn?.value, turn > 0, let leader, !leader.isEmpty else { return }
        let dir = open(directory.appendingPathComponent("github-decisions").path,
                       O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { return }
        let file = openat(dir, id + ".json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return }
        defer { close(file) }
        guard fstat(file, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 4096 else { return }
        var bytes = [UInt8](repeating:0, count:Int(info.st_size))
        guard read(file, &bytes, Int(info.st_size)) == info.st_size,
              let entry = try? JSONDecoder().decode(PRDecision.self, from:Data(bytes)),
              entry.id == id, entry.sha == sha, entry.turn == turn, entry.leader == leader,
              ["approved", "reviewing", "changes_requested", "inconclusive", "merged"].contains(entry.decision)
        else { return }
        task.decision = entry.decision
        if entry.decision == "merged" { task.phase = "merged" }
    }
    private let evidenceValue: Reported<TeamEvidence>?
    private let outcomeValue: Reported<TeamOutcome>?
    private let reviewOfValue: Reported<TeamIdentifier>?
    private let reviewedTurnValue: Reported<UInt64>?
    private let revisionFromValue: Reported<TeamIdentifier>?
    var evidence: TeamEvidence? { evidenceValue?.value }
    var outcome: TeamOutcome? { outcomeValue?.value }
    var reviewOf: String? { reviewOfValue?.value?.value }
    var reviewedTurn: UInt64? { reviewedTurnValue?.value }
    var revisionFrom: String? { revisionFromValue?.value?.value }
    private enum CodingKeys: String, CodingKey {
        case id, profile, slot, recordedStart = "started", status, interactive, terminal
        case declaredPaths = "paths"
        case branch, report, preview, steps, reportedUsage = "usage", samples, leader, model, requestedModel, effort
        case costUSD, thread, workspace, finished, title, blocker, replacement, retryOf
        case repliedAt, messageAt, helpAt, resourceAt, terminalHint, hintAt
        case githubValue = "github", recordedTurn = "turns"
        case evidenceValue = "evidence", outcomeValue = "outcome", reviewOfValue = "reviewOf"
        case reviewedTurnValue = "reviewedTurn", revisionFromValue = "revisionFrom"
    }
    var needsHelp: Bool { replacement == nil && (blocker != nil || status == "blocked" || hint != nil) }

    func blockerRequest(now: TimeInterval) -> String? {
        guard needsHelp, hint == nil else { return nil }
        func valid(_ time: TimeInterval?) -> Bool {
            guard let time else { return false }
            return time > 0 && time <= now + 120
        }
        if valid(resourceAt) { return "resources" }
        return valid(helpAt) || valid(messageAt) ? "messages" : nil
    }

    // Keep the feed's newest-first order within each group. An old failure
    // should never push a working terminal out of view.
    var taskRank: Int {
        if live && needsHelp { return 0 }
        if running { return 1 }
        if needsHelp { return 2 }
        return live ? 3 : 4
    }

    static func taskIndex(in tasks: [Self], requested: String?) -> Int? {
        guard let requested else { return tasks.indices.first }
        return tasks.firstIndex { $0.id == requested }
    }

    var taskLabel: String {
        let state: String
        if needsHelp {
            state = blockerLabel ?? L("Заблокировано", "Blocked")
        } else if replacement == nil && (status == "idle" || status == "done") {
            state = decisionLabel ?? mergedLabel ?? (status == "idle" ? L("Ответил", "Replied") : stateLabel)
        } else { state = stateLabel }
        let task = title.flatMap { TeamText.line($0,limit:60)?.text } ?? String(id.prefix(8))
        return "\(state)  ·  \(profile.title)  ·  \(task)"
    }

    var menuLabel: String {
        let state = stateLabel
        let label = title.flatMap { $0.isEmpty ? nil : String($0.prefix(28)) } ?? String(id.prefix(8))
        return "\(state)   ·   \(profileTitle)   ·   \(label)"
    }
    // Mirror the bridge's recovery rule without changing any saved report.
    // A guard holds an exclusive lock even while waiting for another task.
    // Missing, unsafe or unreadable leases never prove a worker has exited.
    private static func releasedLease(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var file = stat(), path = stat()
        guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              file.st_uid == geteuid(), file.st_nlink == 1, file.st_mode & 0o077 == 0,
              // Leave the interval between create_new and the guard's first lock alone.
              file.st_birthtimespec.tv_sec < time(nil) - 1,
              flock(fd, LOCK_SH | LOCK_NB) == 0 else { return false }
        return lstat(url.path, &path) == 0 && file.st_dev == path.st_dev && file.st_ino == path.st_ino
    }

    var leaseID: String? {
        guard live, interactive == true, leader != nil, id.utf8.count == 24,
              id.allSatisfy(\.isHexDigit) else { return nil }
        return id
    }

    static func leaseEnded(_ id: String, in directory: URL) -> Bool {
        releasedLease(directory.appendingPathComponent(".live-" + id))
    }

    // A guard can die without writing a final directory event. Recheck any
    // cached open rows on click. Remote reports belong to another machine.
    func blocksToolRefresh(localDirectory: URL?) -> Bool {
        guard let localDirectory, let leaseID else { return live }
        return !Self.leaseEnded(leaseID,in:localDirectory)
    }

    static func recent(_ directory: URL, limit: Int = 40) -> [Self] {
        (try? readRecent(directory,limit:limit)) ?? []
    }

    static func readRecent(_ directory: URL, limit: Int = 40) throws -> [Self] {
        let files = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        // A long-lived worker stays visible even after 40 newer assignments.
        var leases = Set<String>(), released = Set<String>()
        for url in files {
            let name = url.lastPathComponent
            guard name.hasPrefix(".live-") else { continue }
            let id = name.dropFirst(6)
            guard id.utf8.count == 24, id.allSatisfy(\.isHexDigit) else { continue }
            if releasedLease(url) { released.insert(String(id)) }
            else { leases.insert(String(id) + ".json") }
        }
        // Read the sort keys once per report. Stable sorting preserves directory
        // order for ties, including at the limit before validation and decoding.
        let ranked = files.compactMap { url -> (url: URL, leased: Bool, modified: Date)? in
            guard url.pathExtension == "json" else { return nil }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (url, leases.contains(url.lastPathComponent), modified ?? .distantPast)
        }.sorted {
            if $0.leased != $1.leased { return $0.leased }
            return $0.modified > $1.modified
        }
        return ranked.prefix(limit).compactMap { entry in
            let url = entry.url
            guard let meta = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  meta.isRegularFile == true, meta.isSymbolicLink == false, (meta.fileSize ?? .max) <= 262144,
                  let data = try? Data(contentsOf: url), var job = try? JSONDecoder().decode(Self.self, from: data),
                  job.id + ".json" == url.lastPathComponent else { return nil }
            job.refreshDecision(in:directory)
            if released.contains(job.id), job.interactive == true, job.leader != nil, job.live {
                job.status = job.status == "idle" && job.report != nil ? "done" : "interrupted"
            }
            return job
        }.sorted { $0.started > $1.started }
    }
}

final class TeamPanel: NSPanel, TeamDraftEditor {
    private weak var host: Host?
    private let project: Project
    private let form = Surface()
    private let history = Surface()
    private let plan = Surface()
    private let planFooter = Surface()
    private var planView: TeamPlanView?
    private var bridgeStatus: BridgeStatus?
    private let reportLine = Surface()
    private let efficiency: TeamEfficiencyView
    private let noReports = Surface()
    private let emptyTitle = NSTextField(labelWithString:"")
    private let emptyHelp = NSTextField(labelWithString:"")
    private let firstStep = Surface()
    private var configurationViews: [NSView] = []
    let modeSwitch = TeamPanel.makeModeSwitch()
    private let tabs = NSSegmentedControl(labels: [L("Состав", "Roster"), L("Задания", "Tasks"), L("План", "Plan")], trackingMode: .selectOne, target: nil, action: nil)
    private let leader = NSPopUpButton()
    let permissions = NSSegmentedControl(labels: LeaderMode.allCases.map(\.title),
                                                  trackingMode: .selectOne, target: nil, action: nil)
    private let detail = NSTextField(wrappingLabelWithString:"")
    private var choices: [TeamChoice] = []
    let leadPicker = TeamModelPicker(width:510,effortWidth:164)
    let addRow = FlowButton(L("Добавить", "Add"),.secondary)
    private(set) var rows: [TeamWorkerRow] = []
    private let workerList = NSScrollView()
    private let rowContainer = Surface()
    private let empty = NSTextField(labelWithString:L("Добавь первого исполнителя.", "Add your first worker."))
    private var workerHeaders = [NSTextField]()
    private let capacity = NSTextField(labelWithString:"")
    private var available: Set<AgentKind> = []
    private var savedRoster: TeamRoster?
    var submittedChoice: TeamChoice { choice }
    private var catalogs = [AgentKind:[TeamModel]]()
    private var loading = [AgentKind:Task<Void,Never>]()
    // GitHub requires worktrees. Preserve the user's local-only choice while it is locked.
    private var localIsolation = true
    let isolation = settingsAgentBox(L("Своя ветка и папка для каждого задания", "Separate branch and folder for each task"))
    let pullRequests = settingsAgentBox(L("Публиковать задачи и PR на GitHub", "Publish tasks and PRs to GitHub"))
    private let hint = NSTextField(wrappingLabelWithString: "")
    let commit = FlowButton(L("Применить", "Apply"),.primary)
    private let cancel = FlowButton(L("Закрыть", "Close"),.quiet)
    private let jobs = NSPopUpButton()
    private let report = NSTextView()
    private let stop = FlowButton(L("Остановить задание", "Stop Task"),.secondary)
    private var reports: [TeamReport] = []
    private var availability = ReportAvailability(phase:.loading)
    private weak var temporaryFeed: WorkerFeed?
    private let feedNotice = NSTextField(labelWithString:"")
    private let retryReports = FlowButton("",.secondary)
    private let request = FlowButton("",.secondary)
    private var saving = false { didSet { modeSwitch.isEnabled = !saving && !writingPlan } }
    private var writingPlan = false { didSet { modeSwitch.isEnabled = !saving && !writingPlan } }
    var writingTeamChanges: Bool { saving || writingPlan }
    private var rosterHasDraft = false
    var hasDraft: Bool { Self.hasPendingDraft(roster: rosterHasDraft, plan: planView?.hasDraft == true) }
    static func hasPendingDraft(roster: Bool, plan: Bool) -> Bool { roster || plan }
    private var unavailable = Set<UUID>()
    private var reconnect = Set<UUID>()
    private var presets = [TeamPreset]()
    private var pools = [TeamRoster]()
    private let presetButton = FlowButton(L("Пресеты", "Presets"),.quiet)

    var choice: TeamChoice { choices.indices.contains(leader.indexOfSelectedItem) ? choices[leader.indexOfSelectedItem] : .off }
    var leadKind: AgentKind? {
        switch choice {
        case .off: return nil
        case .new(let k): return k
        case .session(let id): return project.sessions.first(where:{ $0.id == id })?.kind
        }
    }
    var roster: TeamRoster {
        let slots = rows.map(\.slot)
        return TeamRoster(lead:leadPicker.value,slots:slots,
                          sharedLimit:slots == savedRoster?.slots ? savedRoster?.sharedLimit : nil)
    }
    var profiles: [AgentKind] { roster.profiles }
    var mode: LeaderMode {
        get { permissions.selectedSegment == 1 ? .develop : .coordinate }
        set { permissions.selectedSegment = newValue == .develop ? 1 : 0 }
    }

    static func makeModeSwitch() -> NSSegmentedControl {
        let control = NSSegmentedControl(labels:[L("Оркестрация","Orchestration"), L("Рой","Swarm")],
                                         trackingMode:.selectOne, target:nil, action:nil)
        control.selectedSegment = 0
        control.setAccessibilityLabel(L("Режим команды","Team mode"))
        control.toolTip = L("Оркестратор распределяет задания. В рое агенты решают одну задачу вместе, без оркестратора. Переключение не применяет правки состава.",
                            "An orchestrator assigns tasks. In a swarm, peers work on one shared task without a leader. Switching won’t apply roster edits.")
        if usesPrismSettings { SettingsInk.segments(control) }
        control.segmentDistribution = .fillProportionally
        return control
    }

    init(host: Host, project: Project, prefer: UUID?) {
        self.host = host
        self.project = project
        efficiency = TeamEfficiencyView(paint:host.paint)
        super.init(contentRect: NSRect(x:0,y:0,width:800,height:580),
                   styleMask: [.titled,.fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        title = L("Команда", "Team")
        appearance = NSAppearance(named: .darkAqua)
        let body = Surface()
        contentView = body
        body.layer?.backgroundColor = host.paint.solid.cgColor
        let heading = caption(project.title, 18, .bold, host.paint.text)
        heading.frame = CGRect(x:24,y:22,width:204,height:26)
        heading.toolTip = project.path
        modeSwitch.frame = CGRect(x:240,y:19,width:224,height:32)
        modeSwitch.target = self
        modeSwitch.action = #selector(switchMode)
        tabs.frame = CGRect(x:488,y:18,width:288,height:32)
        tabs.segmentDistribution = .fillEqually
        tabs.selectedSegment = 0
        tabs.selectedSegmentBezelColor = host.paint.accent.blended(withFraction: 0.5, of:.black)
        tabs.target = self
        tabs.action = #selector(switchTab)
        form.frame = CGRect(x:24,y:65,width:752,height:452)
        history.frame = form.frame
        history.isHidden = true
        plan.frame = form.frame
        plan.isHidden = true
        planFooter.frame = CGRect(x:0,y:400,width:752,height:52)
        plan.add(planFooter)
        body.add(heading,modeSwitch,tabs,form,history,plan)
        func canLaunch(_ kind:AgentKind) -> Bool {isFlowPreview || project.has(kind,on:host.runtime)}
        available = Set(AgentKind.allCases.filter { $0.supportsTeam && canLaunch($0) })
        func field(_ title:String,_ x:CGFloat,_ width:CGFloat) {
            let title = caption(title,13, .medium,usesPrismSettings ? PrismChrome.secondary : host.paint.text)
            title.frame = CGRect(x:x,y:0,width:width,height:20)
            form.addSubview(title)
        }
        field(L("Оркестратор", "Orchestrator"),0,230)
        field(L("Модель", "Model"),248,310)
        field(L("Рассуждение", "Reasoning"),592,160)
        leader.setAccessibilityLabel(L("Оркестратор", "Orchestrator"))
        leader.frame = CGRect(x:-3,y:22,width:240,height:30)
        leader.cell?.lineBreakMode = .byTruncatingTail
        leadPicker.frame.origin = CGPoint(x:242,y:21)
        leadPicker.onChange = { [weak self] in self?.refresh() }
        leader.autoenablesItems = false
        leader.target = self
        leader.action = #selector(changeLeader)
        func option(_ text: String, _ choice: TeamChoice, _ symbol: String, enabled: Bool = true) {
            let item = NSMenuItem(title:text,action:nil,keyEquivalent:"")
            item.image = glyph(symbol,size:13)
            item.isEnabled = enabled
            leader.menu?.addItem(item)
            choices.append(choice)
        }
        if project.leaderID == nil {
            option(L("Выбери оркестратора", "Choose an Orchestrator"), .off, "person")
        }
        for s in project.sessions where s.kind.canLead {
            let name = s.displayName == s.kind.title ? s.displayName : "\(s.displayName) · \(s.kind.title)"
            option(name, .session(s.id), s.kind.symbol, enabled: canLaunch(s.kind))
        }
        for kind in AgentKind.allCases where kind.canLead && canLaunch(kind) {
            option(L("Новое окно · \(kind.title)", "New Window · \(kind.title)"),.new(kind),"plus", enabled:project.sessions.count < Board.capacity)
        }
        let selected = (prefer ?? project.leaderID).map(TeamChoice.session) ?? .off
        leader.selectItem(at: choices.firstIndex(of:selected) ?? 0)
        savedRoster = project.team?.roster
        let options = selected == project.team.map({ .session($0.leader) }) ? savedRoster?.lead : nil
        leadPicker.configure(leadKind,options ?? ModelChoice.newLead(leadKind),models:models(leadKind))
        permissions.frame = CGRect(x:-2,y:62,width:401,height:30)
        permissions.segmentDistribution = .fillEqually
        permissions.setAccessibilityLabel(L("Права оркестратора", "Orchestrator Permissions"))
        permissions.target = self
        permissions.action = #selector(refresh)
        mode = project.leaderMode
        detail.font = .systemFont(ofSize:12)
        detail.textColor = host.paint.secondary
        detail.frame = CGRect(x:414,y:61,width:338,height:45)
        let divider = Surface()
        divider.layer?.backgroundColor = host.paint.line.cgColor
        divider.frame = CGRect(x:0,y:111,width:752,height:1)
        let allowed = caption(L("Исполнители", "Workers"),14,.semibold,host.paint.text)
        allowed.frame = CGRect(x:0,y:129,width:110,height:23)
        capacity.frame = CGRect(x:119,y:130,width:365,height:21)
        capacity.font = .systemFont(ofSize:13,weight:.medium)
        capacity.textColor = host.paint.accent
        let area = Surface(14)
        area.frame = CGRect(x:0,y:163,width:752,height:197)
        area.layer?.backgroundColor = host.paint.panel.cgColor
        area.layer?.masksToBounds = true
        for (text,x,w) in [(L("Агент", "Agent"),17,148),(L("Модель", "Model"),182,300),(L("Рассуждение", "Reasoning"),501,137),(L("Кол-во", "Count"),646,70)] {
            let label = caption(text,11,.medium,host.paint.secondary)
            label.frame = CGRect(x:x,y:11,width:w,height:16)
            workerHeaders.append(label)
            area.addSubview(label)
        }
        workerList.frame = CGRect(x:0,y:30,width:752,height:162)
        workerList.drawsBackground = false
        workerList.hasVerticalScroller = true
        workerList.autohidesScrollers = true
        workerList.documentView = rowContainer
        empty.alignment = .center
        empty.font = .systemFont(ofSize:13)
        empty.textColor = host.paint.secondary
        empty.frame = CGRect(x:16,y:98,width:720,height:22)
        area.add(workerList,empty)
        form.add(leader,leadPicker,permissions,detail,divider,allowed,capacity,area)
        presets = host.testing ? [] : TeamPreset.read(.standard)
        pools = host.testing ? [] : TeamRoster.savedPools(.standard)
        presetButton.frame = CGRect(x:505,y:122,width:118,height:32)
        presetButton.bezelStyle = .rounded
        presetButton.controlSize = .small
        presetButton.image = glyph("chevron.down",size:10)
        presetButton.imagePosition = .imageTrailing
        presetButton.target = self
        presetButton.action = #selector(presetMenu)
        addRow.frame = CGRect(x:628,y:122,width:127,height:32)
        addRow.bezelStyle = .rounded
        addRow.image = glyph("plus",size:12,weight:.medium)
        addRow.imagePosition = .imageLeading
        addRow.target = self
        addRow.action = #selector(appendRow)
        form.add(presetButton,addRow)
        setRows(savedRoster?.slots ?? [])
        isolation.frame = CGRect(x:0,y:372,width:372,height:25)
        isolation.target = self
        isolation.action = #selector(refresh)
        isolation.toolTip = L("Каждое задание получает отдельную папку и ветку Git. Для GitHub берётся основная ветка origin, иначе HEAD.", "Each task gets its own Git worktree and branch from the default GitHub branch or local HEAD.")
        pullRequests.frame = CGRect(x:380,y:372,width:372,height:25)
        pullRequests.target = self
        pullRequests.action = #selector(togglePullRequests)
        pullRequests.toolTip = L("Через gh создаёт задачу в origin. Изменения из отдельной ветки публикует в PR.", "Creates an issue in origin via gh and publishes changes on a separate branch as a PR.")
        pullRequests.state = (project.team?.github ?? true) ? .on : .off
        localIsolation = project.team?.isolated ?? host.options.isolatedWorkers
        isolation.state = localIsolation || pullRequests.state == .on ? .on : .off
        hint.font = .systemFont(ofSize:12)
        hint.frame = CGRect(x:0,y:408,width:752,height:44)
        form.add(isolation,pullRequests,hint)
        jobs.setAccessibilityLabel(L("Задания", "Tasks"))
        jobs.frame = CGRect(x:-3,y:0,width:757,height:32)
        jobs.target = self
        jobs.action = #selector(selectReport)
        report.setAccessibilityLabel(L("Ход работы и результат", "Task activity and result"))
        let scroll = NSScrollView(frame: CGRect(x:0,y:43,width:752,height:404))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        report.isEditable = false
        report.isSelectable = true
        report.isVerticallyResizable = true
        report.autoresizingMask = [.width]
        report.textContainer?.widthTracksTextView = true
        report.textContainerInset = NSSize(width:10,height:12)
        report.backgroundColor = host.paint.panel
        report.textColor = host.paint.text
        report.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        report.frame = scroll.bounds
        scroll.documentView = report
        history.add(efficiency,jobs,scroll)
        for b in [cancel,commit] { b.target = self; b.bezelStyle = .rounded; body.addSubview(b) }
        cancel.action = #selector(dismiss)
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = CGRect(x:20,y:525,width:107,height:32)
        commit.action = #selector(save)
        commit.frame = CGRect(x:536,y:525,width:244,height:32)
        stop.isHidden = true
        stop.bezelStyle = .rounded
        stop.frame = commit.frame
        stop.target = self
        stop.action = #selector(cancelTask)
        body.addSubview(stop)
        if usesPrismSettings {
            backgroundColor = .black
            body.layer?.backgroundColor = NSColor.black.cgColor
            heading.font = Prism.font(17,.semibold)
            heading.textColor = PrismChrome.text
            heading.frame = CGRect(x:24,y:23,width:204,height:24)
            modeSwitch.frame = CGRect(x:240,y:20,width:224,height:30)
            SettingsInk.segments(tabs)
            tabs.font = Prism.font(13,.medium)
            tabs.setAccessibilityLabel(L("Команда", "Team"))
            tabs.frame = CGRect(x:488,y:20,width:288,height:30)
            let headerRule = Surface()
            headerRule.frame = CGRect(x:24,y:58,width:752,height:1)
            headerRule.layer?.backgroundColor = PrismChrome.hair.cgColor
            body.addSubview(headerRule)
            FlowInk.menu(leader)
            leader.font = Prism.font(13,.medium)
            FlowInk.permissions(permissions)
            permissions.font = Prism.font(13,.medium)
            permissions.frame = CGRect(x:-2,y:65,width:385,height:30)
            detail.font = Prism.font(12)
            detail.textColor = PrismChrome.secondary
            detail.frame = CGRect(x:402,y:64,width:350,height:45)
            divider.layer?.backgroundColor = PrismChrome.hair.cgColor
            allowed.font = Prism.font(13,.medium)
            allowed.textColor = PrismChrome.text
            allowed.frame = CGRect(x:0,y:129,width:110,height:20)
            capacity.font = Prism.font(12)
            capacity.textColor = PrismChrome.secondary
            area.layer?.backgroundColor = NSColor.black.cgColor
            area.layer?.cornerRadius = 0
            area.frame = CGRect(x:0,y:162,width:752,height:195)
            for label in workerHeaders {
                label.textColor = PrismChrome.muted
                label.font = Prism.font(12,.regular)
                label.frame.origin.y = 7
            }
            let headerSeparator = Surface()
            headerSeparator.frame = CGRect(x:0,y:29,width:752,height:1)
            headerSeparator.layer?.backgroundColor = PrismChrome.hair.cgColor
            area.addSubview(headerSeparator)
            workerList.frame = CGRect(x:0,y:30,width:752,height:162)
            presetButton.font = Prism.font(13,.medium)
            presetButton.frame = CGRect(x:505,y:122,width:118,height:30)
            addRow.frame = CGRect(x:636,y:121,width:116,height:30)
            empty.font = Prism.font(13)
            empty.textColor = PrismChrome.secondary
            empty.frame.origin.y = 85
            let formRule = Surface()
            formRule.frame = CGRect(x:0,y:360,width:752,height:1)
            formRule.layer?.backgroundColor = PrismChrome.hair.cgColor
            form.addSubview(formRule)
            isolation.frame = CGRect(x:0,y:373,width:372,height:25)
            pullRequests.frame = CGRect(x:380,y:373,width:372,height:25)
            hint.font = Prism.font(12)
            hint.textColor = PrismChrome.secondary
            FlowInk.menu(jobs)
            jobs.font = Prism.font(13,.medium)
            jobs.frame = CGRect(x:-2,y:0,width:754,height:30)
            reportLine.frame = CGRect(x:0,y:39,width:752,height:1)
            reportLine.layer?.backgroundColor = PrismChrome.hair.cgColor
            history.add(reportLine)
            configurationViews = form.subviews.filter { $0 !== leader && $0 !== presetButton }
            firstStep.frame = CGRect(x:0,y:116,width:752,height:86)
            let crown = NSImageView(frame:CGRect(x:361,y:3,width:30,height:22))
            crown.image = glyph("crown.fill",size:16)
            crown.contentTintColor = PrismChrome.text
            let intro = caption(L("Выбери оркестратора", "Choose an Orchestrator"),17,.semibold,PrismChrome.text)
            intro.frame = CGRect(x:0,y:34,width:752,height:24)
            let tip = leader.itemArray.dropFirst().contains(where: { $0.isEnabled }) ?
                L("Продолжи беседу или начни новую. Затем добавь исполнителей.", "Continue a conversation or start a new one. Then add workers.") :
                L("Нужен установленный CLI с поддержкой оркестрации и свободное окно.", "Install a CLI that supports orchestration and leave a project window free.")
            let guide = caption(tip,13,.regular,PrismChrome.secondary)
            guide.frame = CGRect(x:0,y:63,width:752,height:21)
            intro.alignment = .center
            guide.alignment = .center
            firstStep.add(crown,intro,guide)
            form.add(firstStep)
            report.drawsBackground = false
            report.textContainerInset = NSSize(width:0,height:14)
            report.textColor = PrismChrome.primary
            let footerRule = Surface()
            footerRule.frame = CGRect(x:24,y:511,width:752,height:1)
            footerRule.layer?.backgroundColor = PrismChrome.hair.cgColor
            body.addSubview(footerRule)
            cancel.frame = CGRect(x:24,y:525,width:88,height:32)
            stop.frame = CGRect(x:586,y:525,width:190,height:32)
        }
        noReports.frame = history.bounds
        emptyTitle.font = Prism.font(17,.semibold)
        emptyTitle.textColor = usesPrismSettings ? PrismChrome.text : host.paint.text
        emptyHelp.font = Prism.font(13)
        emptyHelp.textColor = usesPrismSettings ? PrismChrome.secondary : host.paint.secondary
        for (index,label) in [emptyTitle,emptyHelp].enumerated() {
            label.frame = CGRect(x:0,y:192+index*30,width:752,height:24)
            label.alignment = .center
            noReports.add(label)
        }
        history.add(noReports)
        feedNotice.textColor = usesPrismSettings ? PrismChrome.secondary : host.paint.secondary
        feedNotice.font = Prism.font(13,.medium)
        retryReports.title = project.remote == nil ? L("Повторить","Retry") : L("Подключиться","Reconnect")
        retryReports.target = self
        retryReports.action = #selector(connectReports)
        history.add(feedNotice,retryReports)
        request.isHidden = true
        request.frame = CGRect(x:144,y:525,width:192,height:32)
        request.target = self
        request.action = #selector(openRequest)
        body.add(request)
        refresh()
    }
    private func models(_ kind:AgentKind?) -> [TeamModel] {
        guard let kind, let host else { return [] }
        if let existing = catalogs[kind] { return existing }
        let runtime = host.runtime
        let local = TeamModel.cache(kind,environment:runtime.environment)
        catalogs[kind] = local
        guard !host.testing, project.remote == nil, available.contains(kind),
              [.pi,.opencode,.agy,.cursor,.devin,.agentastic].contains(kind) || (kind == .codex && local.isEmpty) else { return local }
        loading[kind] = Task { [weak self] in
            let result = await Task.detached(priority:.utility) {
                TeamModel.discover(kind,runtime:runtime,cached:local)
            }.value
            guard let self, !Task.isCancelled, result != local else { return }
            self.catalogs[kind] = result
            for picker in [self.leadPicker] + self.rows.map(\.picker) where picker.kind == kind {
                picker.configure(kind,picker.value,models:result)
            }
        }
        return local
    }
    @objc private func changeLeader() {
        if leadKind != leadPicker.kind {
            let original = project.team.map { TeamChoice.session($0.leader) }
            let value = choice == original ? project.team?.roster.lead : nil
            leadPicker.configure(leadKind,value ?? ModelChoice.newLead(leadKind),models:models(leadKind))
        }
        refresh()
    }
    private func setRows(_ slots:[TeamSlot]) {
        rowContainer.clear()
        rows.removeAll()
        for slot in slots { insert(slot) }
        layoutRows()
        rowContainer.scroll(.zero)
    }
    private func insert(_ slot:TeamSlot) {
        guard let host else { return }
        let row = TeamWorkerRow(slot,models:models(slot.kind),available:available,paint:host.paint)
        row.onChange = { [weak self] in self?.refresh() }
        row.onHarness = { [weak self] kind in self?.models(kind) ?? [] }
        row.onRemove = { [weak self,weak row] in
            guard let self, let row else { return }
            row.removeFromSuperview()
            self.rows.removeAll { $0 === row }
            self.layoutRows()
            self.refresh()
        }
        rows.append(row)
        rowContainer.addSubview(row)
    }
    private func layoutRows() {
        rowContainer.frame = CGRect(x:0,y:0,width:733,height:max(162,rows.count*40))
        for (index,row) in rows.enumerated() { row.frame.origin = CGPoint(x:0,y:index*40) }
        empty.isHidden = !rows.isEmpty
        if usesPrismSettings { workerHeaders.forEach { $0.isHidden = rows.isEmpty } }
    }
    @objc private func appendRow() {
        let kinds = AgentKind.allCases.filter(available.contains)
        guard let kind = kinds.first(where:{ k in !rows.contains { $0.slot.kind == k && $0.slot.options == .newWorker(k) } }) ?? kinds.first else { return }
        insert(TeamSlot(kind:kind,options:.newWorker(kind)))
        layoutRows()
        if let last = rows.last { last.scrollToVisible(last.bounds) }
        refresh()
    }
    private var selection: TeamPreset? {
        guard let kind = leadKind, available.contains(kind), Set(profiles).isSubset(of:available) else { return nil }
        let value = TeamPreset(leader:kind,roster:roster,isolated:isolation.state == .on || pullRequests.state == .on,
                               mode:mode,github:pullRequests.state == .on)
        return value.valid ? value : nil
    }
    private func savePresets() {
        if host?.testing == false, let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data,forKey:"TeamPresets.v1")
        }
    }
    private func savePools() {
        if host?.testing == false, let data = try? JSONEncoder().encode(pools) {
            UserDefaults.standard.set(data,forKey:"WorkerPools.v1")
        }
    }
    func presetsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title:L("Только исполнители", "Workers Only")))
        let workers = roster.workersOnly
        for pool in pools {
            let canUse = Set(pool.profiles).isSubset(of:available)
            let item = Item(pool.poolLabel + (canUse ? "" : L(" · недоступен", " · unavailable")),selected:pool == workers) { [weak self] in
                guard let self else { return }
                self.savedRoster = pool
                self.setRows(pool.slots)
                self.refresh()
            }
            item.toolTip = pool.slots.map { "\($0.options.label($0.kind.title)) ×\($0.quantity)" }.joined(separator:"\n")
            item.isEnabled = canUse
            menu.addItem(item)
        }
        let savePool = Item(L("Сохранить пул исполнителей", "Save Worker Pool"),icon:"plus") { [weak self] in
            guard let self, workers.validPool, !self.pools.contains(workers) else { return }
            self.pools.append(workers)
            self.savePools()
        }
        savePool.isEnabled = workers.validPool && !pools.contains(workers)
        menu.addItem(savePool)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title:L("Вся команда, права и режим Git", "Full Team, Permissions, and Git Mode")))
        for preset in presets {
            let plan = preset.resolve(in:project,preference:choice,available:available)
            let item = Item(preset.label + (plan == nil ? L(" · недоступен", " · unavailable") : ""),selected:preset == selection) { [weak self] in
                guard let self, let plan, let index = self.choices.firstIndex(of:plan) else { return }
                self.leader.selectItem(at:index)
                self.savedRoster = preset.roster
                self.leadPicker.configure(preset.leader,preset.roster.lead,models:self.models(preset.leader))
                self.setRows(preset.roster.slots)
                self.pullRequests.state = preset.github ? .on : .off
                self.localIsolation = preset.isolated
                self.isolation.state = preset.github || preset.isolated ? .on : .off
                self.mode = preset.mode
                self.refresh()
            }
            item.isEnabled = plan != nil
            menu.addItem(item)
        }
        if !presets.isEmpty { menu.addItem(.separator()) }
        let saveItem = Item(L("Сохранить всю команду", "Save Full Team"), icon:"plus") { [weak self] in
            guard let self, let preset = self.selection, !self.presets.contains(preset) else { return }
            self.presets.append(preset)
            self.savePresets()
        }
        saveItem.isEnabled = selection.map { !presets.contains($0) } ?? false
        menu.addItem(saveItem)
        if !presets.isEmpty || !pools.isEmpty {
            let remove = NSMenuItem(title:L("Удалить пресет", "Delete Preset"),action:nil,keyEquivalent:"")
            let submenu = NSMenu()
            for pool in pools {
                submenu.addItem(Item(pool.poolLabel) { [weak self] in
                    self?.pools.removeAll { $0 == pool }
                    self?.savePools()
                })
            }
            for preset in presets {
                submenu.addItem(Item(preset.label) { [weak self] in
                    self?.presets.removeAll { $0 == preset }
                    self?.savePresets()
                })
            }
            remove.submenu = submenu
            menu.addItem(remove)
        }
        return menu
    }
    @objc private func presetMenu() {
        presetsMenu().popUp(positioning:nil,at:CGPoint(x:0,y:presetButton.bounds.maxY),in:presetButton)
    }
    @objc private func cancelTask() {
        guard let host, let feed = host.feeds[project.id], feed.availability.phase == .current,
              reports.indices.contains(jobs.indexOfSelectedItem),
              let job = feed.jobs.first(where: { $0.id == reports[jobs.indexOfSelectedItem].id }),
              job.live, job.status == reports[jobs.indexOfSelectedItem].status else { return }
        do {
            try host.stopWorker(job,in:project.id)
            stop.isEnabled = false
        } catch {
            displayedReport = nil
            report.string = error.localizedDescription
        }
    }
    private var requestedReport: String?
    private var displayedReport: TeamReport?
    func showReports(job: String? = nil) {
        requestedReport = job
        tabs.selectedSegment = 1
        switchTab()
    }
    func showPlan() {
        guard !saving else { return }
        tabs.selectedSegment = 2
        switchTab()
    }

    private func explainRefreshFailure(_ title: String, _ error: Error) {
        bridgeStatus?.message(title,error.localizedDescription,action:true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle:L("Понятно","OK"))
        alert.beginSheetModal(for:self)
    }

    private func askToRefreshTools() {
        guard let host, let bridgeStatus, let team = project.team, !saving, attachedSheet == nil else { return }
        do {
            if !isFlowPreview { _ = try host.checkedRefreshTarget(project) }
            let alert = NSAlert()
            alert.messageText = L("Обновить инструменты оркестратора?", "Refresh the lead’s tools?")
            alert.informativeText = L(
                "Перезапустится только CLI оркестратора в этой беседе. Несохранённый ввод в терминале пропадёт. Сначала отправь или скопируй его. Остальные терминалы останутся открытыми.",
                "Only the lead CLI will restart in this conversation. Any unsent terminal input will be lost. Send or copy it first. Other terminals stay open.")
            alert.addButton(withTitle:L("Отмена","Cancel"))
            alert.addButton(withTitle:L("Перезапустить CLI","Restart CLI"))
            alert.beginSheetModal(for:self) { [weak self, weak host] answer in
                guard let self, let host, self.sheetParent != nil, !self.saving,
                      answer == .alertSecondButtonReturn, !isFlowPreview, !host.testing else { return }
                self.saving = true
                self.tabs.isEnabled = false
                bridgeStatus.stop()
                bridgeStatus.message(L("Обновляем инструменты…","Refreshing tools…"),
                                     L("Подключаемся к беседе.","Reconnecting to the conversation."))
                Task { @MainActor in
                    defer { self.saving = false; self.tabs.isEnabled = true }
                    do {
                        _ = try host.checkedRefreshTarget(self.project)
                        try await host.configureTeam(self.project.id,choice:.session(team.leader),
                            roster:team.roster,isolated:team.isolated,mode:team.mode,github:team.github,
                            reconnect:[team.leader],refreshTools:true)
                        bridgeStatus.recheckAfterLaunch()
                    } catch {
                        self.explainRefreshFailure(L("Не удалось обновить инструменты","Couldn’t refresh tools"),error)
                    }
                }
            }
        } catch {
            explainRefreshFailure(L("Перезапуск отложен","Restart deferred"),error)
        }
    }

    @objc private func switchMode() {
        guard modeSwitch.selectedSegment == 1 else { return }
        modeSwitch.selectedSegment = 0
        guard !saving, !writingPlan, attachedSheet == nil, let host, host.teamPanel === self,
              host.canSwitchTeamMode(project) else { return }
        sheetParent?.endSheet(self,returnCode:.continue)
    }

    @objc func switchTab() {
        history.isHidden = tabs.selectedSegment != 1
        form.isHidden = tabs.selectedSegment != 0
        plan.isHidden = tabs.selectedSegment != 2
        commit.isHidden = form.isHidden || (usesPrismSettings && !firstStep.isHidden)
        stop.isHidden = true
        request.isHidden = true
        if plan.isHidden {
            planView?.stop()
            bridgeStatus?.stop()
        } else if let host {
            if planView == nil {
                var channel = host.testing || isFlowPreview ? nil : ProjectChannel(project,host:host)
                channel?.onPlanWrite = { [weak self] in self?.writingPlan = $0 }
                let view = TeamPlanView(channel:channel,paint:host.paint,hasTeam:project.team != nil)
                view.lookupReport = { [weak host, id = project.id] job in
                    guard let feed = host?.feeds[id], feed.availability.phase == .current else { return nil }
                    return feed.jobs.first { $0.id == job }
                }
                view.frame = CGRect(x:0,y:0,width:752,height:392)
                view.showReport = { [weak self] job in self?.showReports(job:job) }
                plan.add(view)
                planView = view
                let status = BridgeStatus(project:project,host:host,preview:host.testing || isFlowPreview)
                status.requestRefresh = { [weak self] in self?.askToRefreshTools() }
                planFooter.add(status)
                bridgeStatus = status
            }
            planView?.start()
            bridgeStatus?.reload()
        }
        guard !history.isHidden else { return }
        if isFlowPreview { updateReports([]); return }
        connectReports()
    }

    @objc private func connectReports() {
        guard let host else { return }
        let temporary = project.remote == nil && project.teamLeaderID == nil && host.feeds[project.id] == nil
        host.connectReports(project.id)
        if temporary { temporaryFeed = host.feeds[project.id] }
        refreshReports(project.id)
    }

    func refreshReports(_ id: UUID) {
        guard id == project.id, !isFlowPreview, let host else { return }
        if !plan.isHidden { planView?.refreshAssignment() }
        guard !history.isHidden else { return }
        let feed = host.feeds[id]
        // A project without an orchestrator may never have had a reports directory.
        if feed == nil, project.remote == nil, project.teamLeaderID == nil {
            var info = stat()
            if lstat(host.runtime.reports(id).path,&info) != 0 && errno == ENOENT {
                updateReports([])
                return
            }
        }
        var state = feed?.availability ?? ReportAvailability(phase:.disconnected)
        // The host drops remote subscriptions on sleep. Keep a cached report
        // readable until a replacement subscription gets its first snapshot.
        if project.remote != nil, state.lastSnapshot == nil, let previous = availability.lastSnapshot {
            state.lastSnapshot = previous
            updateReports(reports,state:state)
        } else {
            updateReports(feed?.jobs ?? [],state:state)
        }
    }

    @objc private func openRequest() {
        guard let host, attachedSheet == nil, project.station == nil,
              host.navigationProjects.contains(where: { $0.id == project.id }),
              reports.indices.contains(jobs.indexOfSelectedItem),
              let feed = host.feeds[project.id], feed.availability.phase == .current,
              let row = feed.jobs.first(where: { $0.id == reports[jobs.indexOfSelectedItem].id }) else { return }
        if row.inspectTerminal {
            guard !hasDraft, !saving, !writingPlan, let parent = sheetParent else { return }
            let projectID = project.id
            parent.endSheet(self)
            DispatchQueue.main.async { [weak host] in
                guard let host, host.window.attachedSheet == nil,
                      let current = host.feeds[projectID], current.availability.phase == .current,
                      current.jobs.contains(where: { $0.id == row.id && $0.workerID == row.workerID }) else { return }
                host.navigate(to:.worker(projectID,row.id))
            }
            return
        }
        guard let action = row.blockerRequest(now:Date().timeIntervalSince1970) else { return }
        beginSheet(AgentInboxPanel(host:host,projectID:project.id,section:action == "resources" ? 1 : 2))
    }

    func previewReports(_ list:[TeamReport]) {
        guard isFlowPreview else { return }
        updateReports(list)
    }
    private func updateReports(_ list:[TeamReport],state:ReportAvailability = .init(phase:.current)) {
        availability = state
        let notice = state.notice(remote:project.remote != nil)
        let empty = list.isEmpty
        let showEmpty = empty && notice == nil
        feedNotice.isHidden = notice == nil
        feedNotice.stringValue = notice ?? ""
        feedNotice.alignment = empty ? .center : .left
        feedNotice.frame = empty ? CGRect(x:0,y:186,width:752,height:24) : CGRect(x:0,y:4,width:575,height:24)
        retryReports.isHidden = state.phase != .disconnected
        retryReports.frame = CGRect(x:empty ? 296 : 592,y:empty ? 224 : 0,width:160,height:32)
        let banner: CGFloat = notice == nil ? 0 : 42
        efficiency.frame.origin.y = banner
        let offset = banner + (empty ? 0 : efficiency.frame.height)
        jobs.frame.origin.y = offset
        reportLine.frame.origin.y = offset + 39
        report.enclosingScrollView?.frame = CGRect(x:0,y:offset+43,width:752,height:404-offset)
        efficiency.update(list)
        reports = list.sorted { $0.taskRank < $1.taskRank }
        let labels = reports.map { row in
            let model = row.requestedModel ?? row.model
            return row.taskLabel + (model.map { "  ·  " + $0 } ?? "")
        }
        if jobs.itemTitles != labels {
            jobs.removeAllItems()
            for label in labels {
                jobs.menu?.addItem(NSMenuItem(title:label, action:nil, keyEquivalent:""))
            }
        }
        jobs.isHidden = empty
        report.enclosingScrollView?.isHidden = empty
        reportLine.isHidden = empty
        noReports.isHidden = !showEmpty
        if empty {
            request.isHidden = true
            stop.isHidden = true
            displayedReport = nil
            if showEmpty {
                emptyTitle.stringValue = requestedReport == nil ?
                    L("Заданий пока нет", "No tasks yet") : L("Задание не найдено", "Task not found")
                if requestedReport != nil {
                    emptyHelp.stringValue = L("В последних заданиях нет этого отчёта. Уточни результат у оркестратора.",
                                              "This report is no longer in recent tasks. Ask the orchestrator for the result.")
                } else if project.team == nil {
                    emptyHelp.stringValue = L("Во вкладке «Состав» выбери оркестратора, добавь исполнителя и примени настройки.",
                                              "In Roster, choose an orchestrator, add a worker and apply your settings.")
                } else {
                    emptyHelp.stringValue = L("Попроси оркестратора поручить задание исполнителю. Здесь появятся ход работы и результат.",
                                              "Ask the orchestrator to assign a task to a worker. Progress and results will appear here.")
                }
            }
            return
        }
        // Keep the requested identity through stale snapshots and repeated
        // refreshes. Never substitute another task or offer to stop it.
        guard let index = TeamReport.taskIndex(in:reports,requested:requestedReport) else {
            jobs.select(nil)
            request.isHidden = true
            stop.isHidden = true
            displayedReport = nil
            report.string = state.phase == .current ?
                L("Задания нет среди последних. Выбери другое в списке выше.",
                  "This task is no longer in recent tasks. Choose another from the list above.") :
                L("Задания нет в сохранённых данных.", "This task is missing from the cached reports.")
            return
        }
        jobs.selectItem(at:index)
        selectReport()
    }
    @objc private func selectReport() {
        guard reports.indices.contains(jobs.indexOfSelectedItem) else { return }
        let row = reports[jobs.indexOfSelectedItem]
        requestedReport = row.id
        let action = row.blockerRequest(now:Date().timeIntervalSince1970)
        let canNavigate = availability.phase == .current && project.station == nil && !isFlowPreview
        request.isEnabled = !row.inspectTerminal || !hasDraft
        request.toolTip = request.isEnabled ? nil : L("Сначала закончи правки команды или плана, прежде чем уйти.", "Finish your team or plan edits before leaving this panel.")
        if canNavigate && row.inspectTerminal {
            request.title = L("Открыть терминал", "Open Terminal")
            request.isHidden = history.isHidden
        } else if canNavigate, let action {
            request.title = action == "resources" ? L("К запросам","View requests") : L("К переписке","View messages")
            request.isHidden = history.isHidden
        } else { request.isHidden = true }
        stop.isHidden = history.isHidden || !row.live || availability.phase != .current
        stop.title = row.status == "idle" ? L("Завершить сеанс", "End Session") : L("Остановить", "Stop")
        // Other workers can update continuously while the user reads or
        // copies a finished report. Only replace text that actually changed.
        guard displayedReport != row else { return }
        displayedReport = row
        stop.isEnabled = true
        let date = row.validStart.map { Date(timeIntervalSince1970:$0).formatted(date:.abbreviated,time:.shortened) } ?? "—"
        let duration = row.assignmentInterval.map { TeamEfficiency.duration($0.upperBound - $0.lowerBound) } ?? "—"
        let subject = row.title.flatMap { TeamText.line($0,limit:240)?.text }.map { $0 + "\n" } ?? ""
        let usage = row.meter.map { "\n" + $0.label } ?? ""
        let folder = row.branch ?? L("Папка проекта", "Project folder")
        var context = ""
        if let link = row.github?.link { context += "\n" + link.absoluteString }
        if let error = row.github?.error, let message = TeamText.line(error,limit:240) {
            context += "\nGitHub · " + message.text
        }
        if let hint = row.hint {
            context += "\n" + hint.detail
        } else if row.needsHelp && action == nil {
            context += "\n" + L("Обсуди с оркестратором, что мешает продолжить работу.",
                                 "Ask the orchestrator what the worker needs to continue.")
        }
        if let old = row.retryOf { context += "\n" + L("Предыдущее задание", "Previous task") + "  " + old }
        if let next = row.replacement { context += "\n" + L("Новое задание", "Replacement task") + "  " + next }
        let state = row.needsHelp ? row.blockerLabel ?? L("Заблокировано","Blocked") : row.stateLabel
        let header = "\(subject)\(row.profileTitle)   ·   \(state)\(context)"
        let metadata = "\(date)   ·   \(L("Длительность","Duration")) \(duration)   ·   \(folder)\n\(row.id)\(usage)"
        let details = TeamReportDetails.section(evidence:row.evidence, outcome:row.outcome,
                                                reviewOf:row.reviewOf, reviewedTurn:row.reviewedTurn,
                                                revisionFrom:row.revisionFrom)
        let result = row.running ? (row.hint == nil ? row.text : "") : (row.report.flatMap { $0.isEmpty ? nil : $0 }
            ?? L("Нет текста отчёта.", "No written report available."))
        report.string = [header,result,details,metadata].compactMap { $0 }.joined(separator:"\n\n")
        if let link = row.github?.link {
            let range = (header as NSString).range(of:link.absoluteString)
            if range.location != NSNotFound { report.textStorage?.addAttribute(.link,value:link,range:range) }
        }
        report.scrollToBeginningOfDocument(nil)
    }
    @objc private func togglePullRequests() {
        if pullRequests.state == .on {
            localIsolation = isolation.state == .on
            isolation.state = .on
        } else {
            isolation.state = localIsolation ? .on : .off
        }
        refresh()
    }
    @objc private func refresh() {
        guard let host else { return }
        let active = choice != .off
        if rows.isEmpty { mode = .develop }
        permissions.isEnabled = active
        for (index, role) in LeaderMode.allCases.enumerated() {
            permissions.setEnabled((role == .develop || !rows.isEmpty) && leadKind?.supportsLead(role) == true, forSegment:index)
        }
        if usesPrismSettings {
            let onboarding = !active && project.team == nil && rows.isEmpty
            firstStep.isHidden = !onboarding
            configurationViews.forEach { $0.isHidden = onboarding }
            leader.frame = onboarding ? CGRect(x:186,y:221,width:236,height:30) : CGRect(x:-3,y:22,width:240,height:30)
            presetButton.frame = onboarding ? CGRect(x:440,y:221,width:118,height:30) : CGRect(x:505,y:122,width:118,height:30)
            commit.isHidden = onboarding || form.isHidden
            empty.stringValue = active ? L("Добавь исполнителя и выбери модель.", "Add a worker and choose a model.") : ""
        }
        detail.stringValue = active ? mode.detail : L("Выбери оркестратора, чтобы настроить его права.", "Choose an orchestrator to configure its permissions.")
        if active, let kind = leadKind, [.agy, .cursor, .daimon].contains(kind) {
            detail.stringValue = mode == .coordinate
                ? L("Новая беседа в консоли. Оркестратор передаёт правки и команды исполнителям.",
                    "New console chat. The lead delegates edits and commands.")
                : L("Новая беседа в консоли. Действуют выбранные права доступа.",
                    "New console chat. The selected access policy applies.")
        }
        if active && leadKind?.supportsLead(mode) == false {
            detail.stringValue = L("Этот CLI пока не поддерживает запрет правок. Выбери режим с правом редактирования или другого агента.",
                                   "This CLI cannot enforce Coordinate Only yet. Choose Can Edit Code or another agent.")
        }
        leadPicker.enabled = active && !rows.isEmpty
        leadPicker.toolTip = rows.isEmpty ? L("Добавь исполнителя, чтобы настроить модель команды.", "Add a worker to configure the team model.") : nil
        rows.forEach { $0.enabled = active }
        let pool = roster
        addRow.isEnabled = active && !available.isEmpty && rows.count < TeamRoster.maximum
        capacity.stringValue = pool.slots.isEmpty ? "" : pool.sharedLimit != nil && pool.total > pool.limit ?
            L("До \(pool.limit) одновременно · прежний общий лимит", "Up to \(pool.limit) at once · previous shared limit") :
            (pool.total == 1 ? L("1 место", "1 slot") : L("До \(pool.total) одновременно", "Up to \(pool.total) at once"))
        if pullRequests.state == .on { isolation.state = .on }
        pullRequests.isEnabled = active && !rows.isEmpty
        isolation.isEnabled = active && !rows.isEmpty && pullRequests.state == .off
        // Keep the picker editable so adding a replacement cancels the pending disable.
        let selected = submittedChoice
        let enabling = selected != .off
        let hasWorkers = !pool.slots.isEmpty
        let github = pullRequests.state == .on
        let leaderChanged: Bool
        if case .session(let id) = selected {
            leaderChanged = id != project.leaderID || (project.team != nil && id != project.team?.leader)
        } else if selected == .off {
            leaderChanged = project.hasExplicitLeader
        } else {
            leaderChanged = true
        }
        let settingsChanged: Bool
        if hasWorkers {
            settingsChanged = pool != project.team?.roster ||
                (isolation.state == .on) != (project.team?.isolated ?? false) ||
                mode != (project.team?.mode ?? .develop) ||
                github != (project.team?.github ?? false)
        } else {
            settingsChanged = project.team != nil || mode != project.leaderMode
        }
        let changed = leaderChanged || settingsChanged
        rosterHasDraft = changed || pool.slots != (project.team?.roster.slots ?? [])
        let change = TeamChange(previous:project.team,choice:selected,mode:mode,lead:pool.lead,
                                active:hasWorkers,sessions:project.sessions)
        let running = change.existing.filter { project.remote != nil || SessionSocket(id:$0).exists }
        reconnect = Set(running.filter { id in
            if unavailable.contains(id) { return true }
            guard project.remote == nil else { return false }
            let path = host.runtime.reports(project.id).appendingPathComponent(".bridge-" + id.uuidString.lowercased())
            return !FileManager.default.fileExists(atPath:path.path)
        })
        let reasons = running.compactMap { change.restartReason(for:$0) }
        commit.isEnabled = !saving && changed && (!enabling || !hasWorkers || selection != nil)
        commit.title = enabling ? L("Применить", "Apply") : L("Отключить команду", "Disable Team")
        hint.textColor = usesPrismSettings ? PrismChrome.secondary : host.paint.secondary
        if !enabling && project.team == nil {
            hint.stringValue = L("Без команды каждый терминал работает самостоятельно.", "Without a team, each terminal works independently.")
        } else if enabling && !hasWorkers && reasons.isEmpty && reconnect.isEmpty {
            hint.stringValue = L("Без исполнителей оркестратор работает сам с выбранными правами доступа.", "With no workers, the orchestrator works on its own with the selected access policy.")
        } else if enabling && hasWorkers && profiles.isEmpty {
            hint.stringValue = L("Исполнители работают через свои CLI и используют лимиты твоих аккаунтов.", "Workers run through their CLIs and use your account limits.")
        } else if enabling && hasWorkers && selection == nil {
            hint.textColor = .systemOrange
            if pool.duplicate {
                hint.stringValue = L("Две строки совпадают. Увеличь количество в одной строке или выбери другую модель или уровень.", "Two rows are identical. Increase the count in one row or choose a different model or level.")
            } else if pool.total > TeamRoster.maximum {
                hint.stringValue = L("В команде может быть до \(TeamRoster.maximum) исполнителей. Уменьши количество на \(pool.total-TeamRoster.maximum).", "A team can have up to \(TeamRoster.maximum) workers. Reduce the total by \(pool.total-TeamRoster.maximum).")
            } else {
                hint.stringValue = L("Один из CLI недоступен. Проверь выбор оркестратора и исполнителей.", "One of the CLIs is unavailable. Check the orchestrator and worker selections.")
            }
        } else if changed && (!reasons.isEmpty || !reconnect.isEmpty) {
            commit.title = enabling ? L("Применить и перезапустить", "Apply and Restart") : L("Отключить и перезапустить", "Disable and Restart")
            let reason = reasons.first ?? L("Сеанс запущен без подключения к команде. Нужен один перезапуск CLI.", "The session is running without a team connection. One CLI restart is needed.")
            let warning = project.team != nil && leaderChanged ?
                L("Текущие задания могут прерваться. Сохрани черновики.", "Current tasks may be interrupted. Save your drafts.") :
                L("Дождись ответа и сохрани черновик. Остальные терминалы продолжат работу.", "Wait for the reply and save your draft. Other terminals will keep running.")
            hint.stringValue = reason + " " + warning
        } else if changed && !running.isEmpty {
            commit.title = enabling ? (project.team == nil ? L("Подключить команду", "Connect Team") : L("Применить", "Apply")) : L("Отключить команду", "Disable Team")
            hint.stringValue = enabling ?
                L("Без перезапуска. Ответ и черновик сохранятся. Новые исполнители запускаются только по поручению.", "No restart. The reply and draft are preserved. New workers start only when assigned a task.") :
                L("Терминал останется открытым. Перед отключением заверши исполнителей во вкладке «Задания».", "The terminal will stay open. Before disabling, finish the workers in the Tasks tab.")
        } else {
            hint.stringValue = enabling ? L("Исполнители запускаются по поручению и могут выполнять команды без подтверждения.", "Workers start when assigned a task and can run commands without approval.") : L("Команда будет отключена.", "The team will be disabled.")
        }
        if usesPrismSettings {
            if !enabling && project.team == nil {commit.title = L("Применить", "Apply")}
            let width = min(360,max(150,ceil((commit.title as NSString).size(withAttributes:[.font:Prism.font(13,.semibold)]).width)+36))
            commit.frame = CGRect(x:776-width,y:525,width:width,height:32)
        }
    }
    @objc private func save() {
        guard !writingTeamChanges, attachedSheet == nil, commit.isEnabled, let host else { return }
        guard planView?.hasDraft != true || discardTeamAlert(applying:true).runModal() == .alertSecondButtonReturn else { return }
        if isFlowPreview { sheetParent?.endSheet(self); return }
        let approved = reconnect, selected = submittedChoice, pool = roster
        let separate = isolation.state == .on || pullRequests.state == .on
        let permission = mode, github = pullRequests.state == .on
        saving = true
        commit.isEnabled = false
        tabs.isEnabled = false
        form.subviews.forEach { ($0 as? NSControl)?.isEnabled = false }
        leadPicker.enabled = false
        rows.forEach { $0.enabled = false }
        if selected != .off && !pool.slots.isEmpty && separate {
            hint.stringValue = L("Проверяю Git в папке проекта…", "Checking Git in the project folder…")
            hint.textColor = usesPrismSettings ? PrismChrome.secondary : host.paint.secondary
        }
        Task { @MainActor in
            do {
                try await host.configureTeam(project.id, choice:selected, roster:pool, isolated:separate,
                                             mode:permission, github:github, reconnect:approved)
                saving = false
                sheetParent?.endSheet(self)
            } catch {
                saving = false
                tabs.isEnabled = true
                form.subviews.forEach { ($0 as? NSControl)?.isEnabled = true }
                if let missing = error as? TeamUnavailable { unavailable.insert(missing.id) }
                refresh()
                hint.stringValue = error.localizedDescription
                hint.textColor = .systemOrange
                host.show(host.location, animate:false)
            }
        }
    }
    func invalidate(switchingMode: Bool = false) {
        if let host, let temporaryFeed, host.feeds[project.id] === temporaryFeed,
           host.workspace.project(project.id)?.teamLeaderID == nil {
            host.feeds[project.id] = nil
        }
        planView?.stop()
        bridgeStatus?.stop()
        if !switchingMode { loading.values.forEach { $0.cancel() } }
    }
    @objc func dismiss() { closeTeamEditor() }
    override func cancelOperation(_ sender: Any?) { dismiss() }
}
