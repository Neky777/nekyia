import AppKit

struct TokenUsage: Decodable, Equatable {
    let input, cached, output: Int
}

// The guard never stores terminal text. Only known codes can reach UI or alerts.
enum WorkerHint: String, Decodable {
    case setup, login, permission, possibleLimit = "possible_limit", quiet

    var label: String {
        switch self {
        case .setup: return L("Первый запуск", "Setup prompt")
        case .login: return L("Запрос входа", "Sign-in prompt")
        case .permission: return L("Запрос разрешения", "Permission prompt")
        case .possibleLimit: return L("Возможен лимит", "Possible usage limit")
        case .quiet: return L("Нет видимых изменений 5 мин", "No visible progress for 5 min")
        }
    }
    var detail: String {
        switch self {
        case .setup: return L("Проверь настройки первого запуска в терминале.", "Check the first-run setup in the worker terminal.")
        case .login: return L("Похоже, CLI ждёт входа в аккаунт. Войди в терминале исполнителя.", "The CLI appears to be waiting for sign-in. Continue in the worker terminal.")
        case .permission: return L("Проверь, что именно агент просит разрешить.", "Review the request in the worker terminal before granting access.")
        case .possibleLimit: return L("Проверь лимит в терминале. Исполнитель остался в своей сессии.", "Check the limit in the terminal. The worker still owns this task.")
        case .quiet: return L("Команда может всё ещё выполняться. Сессия открыта.", "A command may still be running. The session is open.")
        }
    }
}

extension TeamReport {
    var running: Bool { status == "running" }
    var live: Bool { running || status == "idle" }
    var blockerLabel: String? {
        switch blocker {
        case "limit": return L("Исчерпан лимит", "Limit reached")
        case "access": return L("Нужен доступ", "Access needed")
        case "connection": return L("Нет соединения", "Connection issue")
        case .some: return L("Нужна помощь", "Needs help")
        case nil: return hint?.label
        }
    }
    var stateLabel: String {
        if replacement != nil { return L("Передано другому агенту", "Reassigned") }
        if let blockerLabel { return blockerLabel }
        if let decisionLabel { return decisionLabel }
        if let mergedLabel { return mergedLabel }
        return ["running":L("В работе", "Running"), "idle":L("Ответил · сеанс открыт", "Replied · session open"), "done":L("Готово", "Done"), "failed":L("Ошибка", "Error"), "cancelled":L("Отменено", "Cancelled"), "interrupted":L("Прервано", "Interrupted")][status] ?? status
    }
    var mergedLabel: String? {
        guard replacement == nil, blocker == nil, status == "idle" || status == "done",
              github?.phase == "merged", let link = github?.link,
              link.pathComponents.dropLast().last == "pull" else { return nil }
        return L("PR #\(link.lastPathComponent) влит", "PR #\(link.lastPathComponent) merged")
    }
    var decisionLabel: String? {
        guard replacement == nil, blocker == nil, status == "idle" || status == "done" else { return nil }
        if outcome?.checks?.contains(where: { $0.status == .failed }) == true {
            return L("Ошибка проверки", "Check failed")
        }
        if outcome?.verdict == .changesRequested { return L("Нужны правки", "Changes requested") }
        if outcome?.verdict == .inconclusive { return L("Проверка не завершена", "Review inconclusive") }
        if github?.phase == "ready", let link = github?.link, link.pathComponents.dropLast().last == "pull" {
            let pr = "PR #\(link.lastPathComponent)"
            switch github?.decision {
            case "approved": return L("\(pr) одобрен", "\(pr) approved")
            case "changes_requested": return L("\(pr) · нужны правки", "\(pr) · changes requested")
            case "inconclusive": return L("\(pr) · проверка не завершена", "\(pr) · review inconclusive")
            case "reviewing": return L("\(pr) на проверке", "\(pr) in review")
            default: return L("\(pr) ждёт проверки", "\(pr) ready for review")
            }
        }
        return nil
    }
    var activity: String {
        let names = ["started":L("Сессия открыта", "Session opened"),"working":L("В работе", "Working"),"command":L("Выполняет команду", "Running a command"),
                     "commandDone":L("Команда завершена", "Command finished"),"read":L("Читает проект", "Reading the project"),"search":L("Ищет в сети", "Searching the web"),
                     "edit":L("Меняет файлы", "Editing files"),"message":L("Ответ", "Reply"),"tool":L("Вызывает инструмент", "Calling a tool"),"toolDone":L("Вызов завершён", "Tool call finished")]
        return (steps ?? []).compactMap { names[$0] }.suffix(6).map { "›  " + $0 }.joined(separator:"\n")
    }
    var text: String {
        if !running { return report ?? stateLabel }
        if let hint { return hint.label }
        let pending = activity.isEmpty ? L("›  Ожидаю вывод \(profile.title)", "›  Waiting for \(profile.title) output") : activity
        if let preview, !preview.isEmpty { return pending + "\n\n" + preview }
        return pending
    }

    func stop(in directory: URL) throws {
        guard live, id.utf8.count == 24, id.allSatisfy(\.isHexDigit) else { return }
        let url = directory.appendingPathComponent(id + ".cancel")
        do { try Data().write(to:url,options:.withoutOverwriting) }
        catch CocoaError.fileWriteFileExists { return }
    }
}

// Only a validated snapshot from the current subscription establishes freshness.
// A reconnect can still display the previous snapshot, including a known empty one.
struct ReportAvailability: Equatable {
    enum Phase: String, Encodable { case loading, current, disconnected }
    var phase: Phase
    var lastSnapshot: Date?

    func notice(remote: Bool) -> String? {
        let state: String
        switch phase {
        case .current: return nil
        case .loading:
            state = lastSnapshot == nil ? L("Загрузка заданий…", "Loading tasks…") : L("Обновление…", "Refreshing…")
        case .disconnected:
            state = remote ? L("Нет связи", "Disconnected") : L("Отчёты недоступны", "Reports unavailable")
        }
        guard let lastSnapshot else { return state }
        let stamp = lastSnapshot.formatted(date:.numeric,time:.shortened)
        return state + L(" · данные на \(stamp)", " · last updated \(stamp)")
    }
}

// The worker writes reports by atomic rename. One directory source per enabled
// team catches starts, progress and finishes even when its project is hidden.
@MainActor
final class WorkerFeed {
    private struct Snapshot: Decodable {
        let jobs: [TeamReport]
        let answer: String?
    }
    let leader: UUID?
    private var lastAnswer: String?
    // The notification file contains only a turn token, never the model's output.
    nonisolated static func receipt(_ directory:URL, _ leader:UUID?) -> String? {
        guard let leader else { return nil }
        let file = directory.appendingPathComponent(".reply-" + leader.uuidString.lowercased())
        let fd = open(file.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0, info.st_size == 24 else { return nil }
        var bytes = [UInt8](repeating:0,count:24)
        guard read(fd,&bytes,24) == 24 else { return nil }
        return String(decoding:bytes,as:UTF8.self)
    }
    let project: UUID
    private let directory: URL
    private var source: DispatchSourceFileSystemObject?
    private var watch: Task<Void,Never>?
    private var remote: RemoteTarget?
    private var refreshing = false
    private var dirty = false
    private(set) var availability = ReportAvailability(phase:.loading)
    private var leaseIDs = [String]()
    private var idleLeases = false
    private var leaseCheck: Task<Void,Never>?
    private var alerts = TeamAlerts()
    private var inbox = TeamAlertInbox()
    private weak var host: Host?
    private(set) var jobs = [TeamReport]()
    private(set) var hidden: Set<String>
    private var key: String { "Workers.v1." + project.uuidString }

    init?(_ id: UUID, host: Host) {
        self.host = host
        project = id
        leader = isPrism ? host.workspace.project(id)?.teamLeaderID : nil
        directory = host.runtime.reports(id)
        hidden = []
        if !host.testing { hidden = Set(UserDefaults.standard.stringArray(forKey:key) ?? []) }
        if let target = host.workspace.project(id)?.remote {
            remote = target
            follow(target,id:id)
            return
        }
        let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.delete,.rename],queue:.main)
        self.source = source
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.reload() }
        lastAnswer = Self.receipt(directory,leader)
        if let leader { host.observeReceipt(leader, token:lastAnswer, baseline:true) }
        source.resume()
        reload()
    }
    deinit {
        source?.cancel()
        watch?.cancel()
        leaseCheck?.cancel()
        // Sleep and explicit reattachment can remove the feed before watchEnded.
        if remote != nil {
            Task { @MainActor [weak host, project] in
                guard let host, !host.stopped else { return }
                host.reportUpdate(project)
            }
        }
    }

    private func transition(_ phase: ReportAvailability.Phase) {
        guard let host, host.feeds[project] === self, availability.phase != phase else { return }
        availability.phase = phase
        host.reportUpdate(project)
    }

    func reconnect() {
        if let remote, watch == nil {
            follow(remote,id:project)
            transition(.loading)
        }
    }
    private func follow(_ target: RemoteTarget, id: UUID) {
        let leader = self.leader, station = host?.workspace.project(id)?.station
        watch = Task.detached(priority:.utility) { [weak self] in
            do {
                var request = ["project":id.uuidString]
                if let leader { request["replyFor"] = leader.uuidString.lowercased() }
                let stream: FileHandle
                if let station {
                    stream = try station.watch()
                } else {
                    let (reply,channel) = try RemoteSSH(target).call("watch",request)
                    guard reply["watch"] as? Bool == true else { throw SSHIssue() }
                    stream = channel
                }
                var first = true
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let header = try OpenSSH.read(stream,4,timeout:first ? 25000 : -1)
                        let count = header.reduce(0) { ($0 << 8) | Int($1) }
                        guard (2...8*1024*1024).contains(count) else { throw SSHIssue() }
                        let bytes = try OpenSSH.read(stream,count)
                        let snapshot = bytes.first == 91
                            ? Snapshot(jobs:try JSONDecoder().decode([TeamReport].self,from:bytes),answer:nil)
                            : try JSONDecoder().decode(Snapshot.self,from:bytes)
                        let rows = snapshot.jobs
                        guard rows.count <= 40, Set(rows.map(\.id)).count == rows.count,
                              rows.allSatisfy({ $0.id.utf8.count == 24 && $0.id.allSatisfy(\.isHexDigit) }) else { throw SSHIssue() }
                        if Task.isCancelled { break }
                        await self?.accept(rows.sorted { $0.started > $1.started },answer:snapshot.answer,baseline:first)
                        first = false
                    }
                } onCancel: { shutdown(stream.fileDescriptor,SHUT_RDWR) }
            } catch { /* Keep the last reports until the next successful attachment. */ }
            await self?.watchEnded()
        }
    }
    private func watchEnded() {
        watch = nil
        transition(.disconnected)
    }
    private func accept(_ items:[TeamReport],answer:String?,baseline:Bool = false,help:[TeamAlert] = []) {
        guard let host, host.feeds[project] === self else { return }
        let initialized = availability.lastSnapshot != nil
        let restored = availability.phase != .current
        availability = ReportAvailability(phase:.current,lastSnapshot:Date())
        let changed = !initialized || items != jobs
        if isPrism && (changed || baseline || !help.isEmpty) {
            let events = alerts.observe(items,baseline:baseline,now:Date().timeIntervalSince1970,help:help,remote:remote != nil)
            host.teamBanners(events,in:project)
        }
        // After sleep the previous views can outlive the subscription. An
        // empty first snapshot must remove workers that finished offline.
        if changed {
            let running = Set(jobs.filter(\.running).map(\.id))
            let finished = initialized && items.contains { running.contains($0.id) && !$0.running }
            jobs = items
            hidden.formIntersection(Set(items.map(\.id)))
            host.workerUpdate(project)
            if finished && !isPrism { host.completionSound() }
        } else if restored {
            host.reportUpdate(project)
        }
        if remote == nil && (changed || restored) { checkLeases() }
        if let leader, let answer, answer.utf8.count == 24, answer.allSatisfy(\.isHexDigit), lastAnswer != answer {
            lastAnswer = answer
            host.observeReceipt(leader,token:answer,baseline:baseline)
            if !baseline { host.receivedAnswer(leader, in:project) }
        }
        if baseline, answer == nil, let leader {host.observeReceipt(leader,token:nil,baseline:true)}
    }

    // flock release produces no directory event. Probe only the open guards,
    // then let the normal snapshot reader confirm a release and reorder rows.
    private func checkLeases() {
        let ids = jobs.compactMap(\.leaseID)
        // Idle workers still have a directory watch and a synchronous
        // liveness check on use. Only silent guard deaths need this fallback.
        let idle = !jobs.contains { $0.running && $0.leaseID != nil }
        guard ids != leaseIDs || idle != idleLeases else { return }
        leaseIDs = ids
        idleLeases = idle
        leaseCheck?.cancel()
        guard !ids.isEmpty else { leaseCheck = nil; return }
        leaseCheck = Task.detached(priority:.utility) { [weak self, directory] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(idle ? 4 : 1)) } catch { return }
                if ids.contains(where: { TeamReport.leaseEnded($0, in:directory) }) {
                    await self?.reload()
                }
            }
        }
    }
    func seedLocalAlerts() {
        guard remote == nil else { return }
        inbox = TeamAlertInbox()
        reload()
    }
    func reload() {
        if remote != nil { reconnect(); return }
        if availability.phase == .disconnected { transition(.loading) }
        dirty = true
        guard !refreshing else { return }
        refreshing = true
        Task { @MainActor [weak self,directory] in
            while let self, self.dirty {
                self.dirty = false
                try? await Task.sleep(for:.milliseconds(70))
                // This snapshot covers events delivered during the wait. Events
                // arriving while it reads must still request another pass.
                let coalesced = self.dirty
                self.dirty = false
                let enabled = self.host?.allowsAgentBanners == true
                let (snapshot, cursor, help) = await Task.detached(priority:.utility) { [leader = self.leader, previous = self.inbox] in
                    var cursor = previous
                    let help = enabled ? cursor.refresh(directory) : []
                    let rows = try? TeamReport.readRecent(directory)
                    return (rows.map { Snapshot(jobs:$0,answer:Self.receipt(directory,leader)) },cursor,help)
                }.value
                guard let snapshot else {
                    // Preserve the pending retry if the directory read failed.
                    if coalesced { self.dirty = true }
                    self.leaseCheck?.cancel()
                    self.leaseIDs = []
                    self.transition(.disconnected)
                    continue
                }
                if enabled { self.inbox = cursor }
                self.accept(snapshot.jobs,answer:snapshot.answer,help:help)
            }
            self?.refreshing = false
        }
    }
    func setHidden(_ value: Bool, job: String) {
        guard jobs.contains(where: { $0.id == job }) else { return }
        if value { hidden.insert(job) } else { hidden.remove(job) }
        if host?.testing == false { UserDefaults.standard.set(Array(hidden),forKey:key) }
        host?.workerUpdate(project)
    }
}

extension Host {
    var workerProjects: [UUID] {
        if (examples && !isCanvasLab && !isStudioCheck) || location == .overview { return [] }
        if case .project(let id) = location { return canvasLeader(id) != nil ? [id] : [] }
        return workspace.projects.filter { p in
            if deskWorkers.hasPin(p.id,desk:workspace.desk.id) { return true }
            if let leader = canvasLeader(p.id) {
                return window?.canvas?.onDesk == true ? workspace.pins.contains(leader) : current.displayed.contains(leader)
            }
            return false
        }.map(\.id)
    }
    func syncWorkers() {
        guard !examples else { return }
        let projects = Set(workspace.projects.filter { $0.teamLeaderID != nil }.map(\.id))
        feeds = feeds.filter { projects.contains($0.key) && (!isPrism || $0.value.leader == workspace.project($0.key)?.teamLeaderID) }
        if isPrism {
            unreadReplies.formIntersection(workspace.projects.compactMap { $0.teamLeaderID })
            root.refreshReplyDots(self)
        }
        for id in projects {
            // Opening the overview alone must never dial a saved server.
            if workspace.project(id)?.remote != nil && (wakeRecovery.sleeping || !workerProjects.contains(id)) { continue }
            if let feed = feeds[id] { feed.reconnect() }
            else if let feed = WorkerFeed(id,host:self) {
                feeds[id] = feed
                reportUpdate(id)
            }
        }
    }
    // Called only by explicit Tasks / retry actions. Overview rendering never dials.
    func connectReports(_ project: UUID) {
        guard workspace.project(project) != nil else { return }
        if let feed = feeds[project] {
            if feed.availability.phase == .disconnected { feed.reload() }
        } else {
            feeds[project] = WorkerFeed(project,host:self)
            reportUpdate(project)
        }
    }
    func reportUpdate(_ project: UUID) {
        mobile?.reportsChanged(in:project)
        root.overview.dashboard?.schedule()
        if let popup = teamPopover, popup.isShown, let summary = popup.contentViewController?.view as? TeamSummary,
           summary.projectID == project { summary.reload() }
        teamPanel?.refreshReports(project)
    }
    func workerUpdate(_ project: UUID) {
        if isPrism { root.refreshReplyDots(self) }
        reportUpdate(project)
        let wasVisible = workerProjects.contains(project)
        if let feed = feeds[project] {
            deskWorkers.reconcile(project:project,live:Set(feed.jobs.compactMap(\.workerID)))
        }
        guard wasVisible || workerProjects.contains(project) else { return }
        root.refreshWorkers(self)
    }
    func workerMenu() -> NSMenu {
        let menu = NSMenu()
        for id in workerProjects {
            guard let project = workspace.project(id), let feed = feeds[id] else { continue }
            menu.addItem(.sectionHeader(title: project.title))
            for (index,row) in feed.jobs.enumerated() where index < 12 || row.live || feed.hidden.contains(row.id) {
                if isPrism, let worker = row.workerID {
                    let title = onDesk(worker,project:id) ? L("Убрать со стола", "Remove from Desk") : L("На мой стол", "Add to My Desk")
                    menu.addItem(Item(title + " · " + row.menuLabel,icon:"pin") { [weak self] in
                        self?.toggleWorkerPin(worker,project:id)
                    })
                }
                let visible = root.workers.onScreen(row.id)
                menu.addItem(Item(row.menuLabel, icon: visible ? "eye" : "eye.slash") { [weak feed, weak self] in
                    if !visible { self?.root.workers.prefer(row.id) }
                    feed?.setHidden(visible,job:row.id)
                })
            }
            menu.addItem(Item(L("Все задания…", "All Tasks…"),icon:"list.bullet") { [weak self] in
                self?.teamSettings(id)
                self?.teamPanel?.showReports()
            })
        }
        return menu
    }
    func observeReceipt(_ leader:UUID, token:String?, baseline:Bool) {
        guard usesDashboard, !examples else {return}
        let old = overviewReceipts
        overviewReceipts.observe(leader,token:token,baseline:baseline,at:Date().timeIntervalSince1970)
        if old != overviewReceipts { saveReceipts() }
        if baseline, overviewReceipts.unread.contains(leader) {
            if window.isKeyWindow,let view = windows[leader],!view.isHidden,window.firstResponder === view.term {
                markRead(leader)
            } else {
                unreadReplies.insert(leader)
                root.refreshReplyDots(self)
                root.overview.dashboard?.schedule()
            }
        }
    }
    private func saveReceipts() {
        guard !testing && !examples else {return}
        overviewReceipts.keep(Set(workspace.projects.compactMap(\.teamLeaderID)))
        if let bytes = try? JSONEncoder().encode(overviewReceipts) {
            UserDefaults.standard.set(bytes,forKey:"Prism.replies.v1")
        }
    }
    var hasReplies: Bool { !unreadReplies.isEmpty }
    func receivedAnswer(_ id:UUID, in project:UUID) {
        guard isPrism, workspace.project(project)?.teamLeaderID == id else { return }
        mobile?.alert(session:id)
        windows[id]?.answerArrived()
        completionSound()
        if window.isKeyWindow, let view = windows[id], !view.isHidden, window.firstResponder === view.term { markRead(id); return }
        let firstUnread = unreadReplies.insert(id).inserted
        if firstUnread { agentBanner(id,state:.reply) }
        root.overview.dashboard?.schedule()
        if location == .overview { root.overview.refresh(id) }
        root.refreshReplyDots(self)
    }
    func markRead(_ id:UUID) {
        if overviewReceipts.unread.contains(id) {
            overviewReceipts.read(id)
            saveReceipts()
        }
        if unreadReplies.remove(id) != nil {
            clearAgentBanner(id,state:.reply)
            root.refreshReplyDots(self)
        }
    }
    func windowDidBecomeKey(_ notification:Notification) {
        guard isPrism, let term = window.firstResponder as? InputTerminal, let id = term.pane?.id else { return }
        markRead(id)
    }
    func completionSound() {
        guard !testing, options.completionSound else { return }
        completionCue?.play()
    }

    func stopWorker(_ job: TeamReport, in project: UUID) throws {
        guard let target = workspace.project(project)?.remote else {
            try job.stop(in:runtime.reports(project))
            return
        }
        let station = workspace.project(project)?.station
        Task {
            do {
                try await Task.detached {
                    if let station {
                        let released:Bool = try station.read("release",extra:job.id)
                        guard released else { throw SSHIssue() }
                        return
                    }
                    let (reply,_) = try RemoteSSH(target).call("cancel",["project":project.uuidString,"job":job.id])
                    guard reply["cancelled"] as? Bool == true else { throw SSHIssue() }
                }.value
            } catch { info(L("Не удалось остановить задание на Linux. \(error.localizedDescription)", "Couldn't stop the task on Linux. \(error.localizedDescription)")) }
        }
    }
    func resumeWorker(_ job: TeamReport, in projectID: UUID) {
        guard !job.live, job.profile == .codex, let thread = job.thread,
              let project = workspace.project(projectID), project.remote == nil else { return }
        var url = project.url
        if job.branch != nil {
            guard let key = job.workspace, key.utf8.count == 24, key.allSatisfy(\.isHexDigit) else { return }
            url = runtime.reports(projectID).appendingPathComponent("worktrees").appendingPathComponent(key)
        }
        guard CodexHistory.resolve(thread,in:url,env:runtime.environment) == thread else {
            info(L("Этой сессии нет в локальной истории Codex.", "This session isn't in the local Codex history."))
            return
        }
        let folder = url.resolvingSymlinksInPath().standardizedFileURL
        let target: UUID
        let sid: UUID
        if let match = workspace.projects.first(where: { $0.remote == nil && $0.path == folder.path }) {
            target = match.id
            if let existing = match.sessions.first(where: { $0.codexMarker.map { CodexHistory.resolve($0,in:folder,env:runtime.environment) == thread } == true }) {
                show(.project(target),focus:existing.id)
                return
            }
            guard let new = workspace.addTerminal(target,kind:.codex) else { info(L("В проекте уже 20 окон.", "The project already has 20 windows.")); return }
            sid = new
        } else {
            let session = Session("Codex",agent:.codex)
            sid = session.id
            target = workspace.include(Project(folder,color:project.color,sessions:[session]))
        }
        _ = workspace.recordMarker(thread,for:sid)
        if let title = job.title, !title.isEmpty { workspace.rename(sid,title) }
        feeds[projectID]?.setHidden(true,job:job.id)
        show(.project(target),focus:sid)
    }
}
