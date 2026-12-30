import AppKit

/// Each sheet pins its target even when the user switches desks.
struct ProjectChannel: Sendable {
    let id: UUID
    let title, root: String
    let state, tool: URL
    let remote: RemoteTarget?
    private let validTarget: Bool
    private let profiles: [String:String]
    private let path: String
    let swarmAccess: AgentAccess
    var onPlanWrite: (@MainActor @Sendable (Bool) -> Void)?
    fileprivate var verified: RemoteTarget?
    private let guide: String
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor init(_ project:Project, host:Host, swarm:Bool = false) {
        id = project.id
        title = project.title
        root = project.path
        state = host.runtime.reports(id)
        remote = project.remote
        validTarget = project.validStation
        swarmAccess = AgentAccess.current
        guide = AgentGuide.read()
        path = host.runtime.environment["PATH"] ?? "/usr/bin:/bin"
        var installed = [String:String]()
        if swarm && project.remote == nil {
            for kind in AgentKind.allCases where kind.supportsTeam { installed[kind.rawValue] = host.runtime.binary(kind) }
        }
        profiles = installed
        tool = Host.teamHelper ?? URL(fileURLWithPath:"/nonexistent/nekyia-team")
    }

    var localAgents: [AgentKind] {
        AgentKind.allCases.filter { $0.supportsTeam && profiles[$0.rawValue] != nil }
    }

    func call(_ request:[String:Any]) async throws -> [String:Any] {
        guard validTarget else { throw SSHIssue() }
        let input = try JSONSerialization.data(withJSONObject:request)
        let data: Data
        if let onPlanWrite, request["op"] as? String == "plan_update" {
            data = try await Task { @MainActor in
                onPlanWrite(true)
                defer { onPlanWrite(false) }
                return try await send(input)
            }.value
        } else { data = try await send(input) }
        guard let result = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw SSHIssue()}
        if let reason = result["error"] as? String, result["status"] == nil {
            throw Failure(message:reason)
        }
        return result
    }

    private func send(_ input:Data) async throws -> Data {
        try await Task.detached(priority:.userInitiated) { try execute(input) }.value
    }

    private func execute(_ data:Data) throws -> Data {
        guard data.count <= 128*1024, let request = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw Failure(message:L("Слишком большой запрос.","Request too large."))
        }
        if let remote {
            if let verified {
                guard remote.isStation, verified.host == remote.host else { throw SSHIssue() }
                try StationLink.verifyHost(remote.host)
            }
            let transport = try RemoteSSH(verified ?? remote.projectToolsTarget())
            var fields:[String:Any] = ["request":request,"path":root,"project":id.uuidString]
            if request["op"] as? String == "swarm_start" {
                fields["agentAccess"] = swarmAccess.rawValue
                fields["guide"] = guide
            }
            let (reply,stream) = try transport.call("project_channel",fields)
            defer {try? stream.close()}
            guard let count = reply["bytes"] as? Int, (1...2*1024*1024).contains(count) else {throw SSHIssue()}
            return try OpenSSH.read(stream,count)
        }
        let payload:[String:Any] = ["request":request,"state":state.path,"root":root,"profiles":profiles,"agentAccess":swarmAccess.rawValue]
        var line = try JSONSerialization.data(withJSONObject:payload)
        line.append(10)
        let process = Process()
        process.executableURL = tool
        process.arguments = ["desktop"]
        if let op = request["op"] as? String, op == "swarm_start" || op == "team_readiness" {
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = path
            if op == "swarm_start" {
                environment["NEKYIA_AGENT_GUIDE"] = guide
            } else {
                environment = environment.filter { !$0.key.hasPrefix("GIT_") }
            }
            process.environment = environment
        }
        process.standardError = FileHandle.nullDevice
        let source = Pipe(), sink = Pipe()
        process.standardInput = source
        process.standardOutput = sink
        try process.run()
        defer { if process.isRunning {process.terminate()} }
        try source.fileHandleForWriting.write(contentsOf:line)
        try source.fileHandleForWriting.close()
        guard let reply = try sink.fileHandleForReading.readToEnd(), reply.count <= 2*1024*1024 else {throw SSHIssue()}
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(message:L("Не удалось открыть данные проекта.","Could not open project data."))
        }
        return reply
    }
}

@MainActor
final class AgentInboxPanel: NSPanel {
    private let projects: [ProjectChannel]
    private let picker = NSPopUpButton()
    private let sections = NSSegmentedControl(labels:[L("Отзывы","Feedback"),L("Запросы","Requests"),L("Переписка","Messages"),L("Навыки","Skills")],trackingMode:.selectOne,target:nil,action:nil)
    private let log = NSTextView()
    private let hint = caption("",12,.regular,SettingsInk.secondary)
    private var generation = 0
    private let paint:Paint

    init(host:Host, projectID:UUID? = nil, section:Int = 0) {
        paint = host.paint
        projects = host.navigationProjects.map{ProjectChannel($0,host:host)}
        super.init(contentRect:NSRect(x:0,y:0,width:708,height:505),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        title = L("Отзывы агентов","Agent Feedback")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named:.darkAqua)
        let root = Surface()
        contentView = root
        root.layer?.backgroundColor = paint.solid.cgColor
        let heading = caption(title,20,.semibold,paint.text)
        heading.frame = CGRect(x:24,y:20,width:300,height:30)
        for project in projects {
            let item = NSMenuItem(title:project.title,action:nil,keyEquivalent:"")
            item.toolTip = project.root
            picker.menu?.addItem(item)
        }
        if let index = projects.firstIndex(where:{$0.id == (projectID ?? host.commandProject?.id)}) {picker.selectItem(at:index)}
        picker.frame = NSRect(x:348,y:18,width:336,height:32)
        SettingsInk.menu(picker)
        sections.frame = NSRect(x:24,y:64,width:660,height:32)
        sections.segmentDistribution = .fillEqually
        sections.selectedSegment = (0...3).contains(section) ? section : 0
        SettingsInk.segments(sections)
        for control in [picker as NSControl,sections] { control.target = self; control.action = #selector(refresh) }
        let scroll = NSScrollView(frame:NSRect(x:24,y:110,width:660,height:317))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        log.frame = NSRect(origin:.zero,size:scroll.contentSize)
        log.isEditable = false
        log.autoresizingMask = [.width]
        log.textContainer?.widthTracksTextView = true
        log.isVerticallyResizable = true
        log.drawsBackground = false
        log.textContainerInset = NSSize(width:0,height:8)
        scroll.documentView = log
        hint.frame = NSRect(x:24,y:452,width:405,height:24)
        let reload = NSButton(title:L("Обновить","Refresh"),target:self,action:#selector(refresh))
        let close = NSButton(title:L("Закрыть","Close"),target:self,action:#selector(done))
        for button in [reload,close] {SettingsInk.action(button)}
        reload.frame = NSRect(x:438,y:445,width:116,height:34)
        close.frame = NSRect(x:564,y:445,width:120,height:34)
        root.add(heading,picker,sections,scroll,hint,reload,close)
        refresh()
    }

    @objc private func refresh() {
        generation += 1
        let token = generation, index = sections.selectedSegment
        log.string = ""
        hint.stringValue = ""
        guard projects.indices.contains(picker.indexOfSelectedItem) else {
            hint.stringValue = L("Открой проект.","Open a project first.")
            return
        }
        let channel = projects[picker.indexOfSelectedItem]
        let kind = ["feedback","resource","message","skill"][index]
        hint.stringValue = L("Загрузка…","Loading…")
        Task { [weak self] in
            do {
                let response = try await channel.call(["op":"inbox","kind":kind])
                guard let self, generation == token else {return}
                render(response["entries"] as? [[String:Any]] ?? [], section:index)
            } catch {
                guard let self, generation == token else {return}
                hint.stringValue = error.localizedDescription
                hint.toolTip = hint.stringValue
            }
        }
    }

    private func render(_ rows:[[String:Any]],section:Int) {
        let empty = [L("Пока нет отзывов об окружении.","No feedback about the workspace yet."),
                     L("Агенты пока не запрашивали ресурсы.","No requests for more agents or a different model."),
                     L("Пока нет сообщений между агентами.","No messages between agents yet."),
                     L("Пока нет предложений по новым навыкам.","No proposed skills yet.")]
        let result = NSMutableAttributedString()
        func append(_ text:String,_ color:NSColor,_ size:CGFloat) {
            result.append(NSAttributedString(string:text,attributes:[.foregroundColor:color,.font:Prism.font(size,.regular)]))
        }
        if rows.isEmpty {append(empty[section],paint.secondary,14)}
        for entry in rows.reversed() {
            let date = Date(timeIntervalSince1970:entry["time"] as? TimeInterval ?? 0)
            let from = String((entry["from"] as? String ?? "").prefix(10))
            let to = String((entry["to"] as? String ?? "").prefix(10))
            let name = entry["label"] as? String ?? from
            append("\(name)  →  \(to)    ·    \(date.formatted(date:.abbreviated,time:.shortened))\n",paint.secondary,12)
            if let type = entry["type"] as? String, type == "help" || type == "reply",
               let seq = entry[type == "help" ? "seq" : "ref"] as? Int {
                let kind = type == "help" ? L("Просьба о помощи","Help request") : L("Ответ на запрос","Reply to request")
                append("\(kind) #\(seq)\n",paint.secondary,12)
            }
            append((entry["text"] as? String ?? "")+"\n",paint.text,14)
            if let path = entry["artifact"] as? String { append(path + "\n",paint.secondary,13) }
            append("\n",paint.text,14)
        }
        log.textStorage?.setAttributedString(result)
        log.scrollToBeginningOfDocument(nil)
        hint.stringValue = section == 1 ? L("Состав команды меняешь только ты.","Only you can change the roster.") :
            L("Последние сообщения этого проекта.","Recent entries for this project.")
    }
    @objc private func done(){generation += 1; sheetParent?.endSheet(self)}
    override func cancelOperation(_ sender:Any?){done()}
}

extension Host {
    func openSwarm(_ id: UUID, onDismiss: ((Bool) -> Void)? = nil) {
        guard window.attachedSheet == nil, let project = workspace.project(id), project.validStation,
              changingRoles.isEmpty else { return }
        let target = ProjectChannel(project, host:self, swarm:!isFlowPreview)
        func showPanel(_ agents:[AgentKind], for session:ProjectChannel) {
            let roster = project.team?.roster.workersOnly ?? TeamRoster()
            let panel = SwarmPanel(target:session, paint:paint, roster:roster, available:agents)
            var returnToTeam = false
            var openChat: SwarmSnapshot?
            panel.onOpenChat = { openChat = $0 }
            panel.onSnapshot = { [weak self] snapshot in
                self?.swarmChats[id]?.observe(snapshot)
            }
            panel.onReturnToTeam = { returnToTeam = true }
            window.beginSheet(panel) { [weak self] _ in
                DispatchQueue.main.async { [weak self, returnToTeam, openChat] in
                    if let openChat { self?.showSwarmChat(session, openChat) }
                    if let onDismiss { onDismiss(returnToTeam) }
                    else if returnToTeam, let self, canSwitchTeamMode(project) { teamSettings(id) }
                }
            }
        }
        if isFlowPreview { showPanel(AgentKind.allCases.filter(\.supportsTeam), for:target); return }
        guard let remote = target.remote else {
            showPanel(target.localAgents, for:target)
            return
        }
        guard remote.isStation else {showPanel(remote.agents, for:target);return}
        let progress = NSAlert()
        progress.messageText = L("Проверяю агентов Server AI…", "Checking Server AI agents…")
        progress.addButton(withTitle:L("Отмена", "Cancel"))
        var probe: Result<RemoteTarget,Error>?
        progress.beginSheetModal(for:window) { response in
            DispatchQueue.main.async { [probe] in
                guard response == .continue, let probe, self.canSwitchTeamMode(project) else {
                    onDismiss?(true)
                    return
                }
                do {
                    let cpu = try probe.get()
                    var resolved = target
                    resolved.verified = cpu
                    showPanel(cpu.agents, for:resolved)
                } catch {
                    self.info(error.localizedDescription)
                    onDismiss?(true)
                }
            }
        }
        Task {
            let result = await Task.detached(priority:.userInitiated) {
                Result { () -> RemoteTarget in
                    try StationLink.verifyHost(remote.host)
                    let (cpu, path) = try RemoteSSH.probe(host:remote.host, path:target.root)
                    guard path == target.root else { throw SSHIssue() }
                    return cpu
                }
            }.value
            guard window.attachedSheet === progress.window else {return}
            probe = result
            window.endSheet(progress.window,returnCode:.continue)
        }
    }
}
