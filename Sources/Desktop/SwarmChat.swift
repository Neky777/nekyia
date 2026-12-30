import AppKit
import SQLite3

// Read counts only. OpenCode can update tools without repainting the CLI.
enum SwarmToolCounts {
    struct Target: Sendable {
        let job: String
        let session: String
        let folder: String

        init?(_ report: TeamReport, root: String, reports: URL) {
            guard report.profile == .opencode, report.running, let terminal = report.workerID else { return nil }
            let key = terminal.uuidString.lowercased().replacingOccurrences(of:"-", with:"")
            session = "ses_" + key.prefix(26)
            guard report.thread == nil || report.thread == session else { return nil }
            job = report.id
            folder = report.branch == nil ? root : reports.appendingPathComponent("worktrees").appendingPathComponent(job).path
        }
    }

    static func read(_ jobs: [Target], db: String) -> [String:Int] {
        guard !jobs.isEmpty, jobs.count <= TeamRoster.maximum else { return [:] }
        let placeholders = Array(repeating: "(?,?)", count: jobs.count).joined(separator:",")
        let sql = """
          WITH wanted(id,folder) AS (VALUES \(placeholders))
          SELECT s.id, (SELECT count(*) FROM session_part p WHERE p.session_id=s.id AND p.type='tool')
          FROM wanted w JOIN session_v2 s ON s.id=w.id AND s.directory=w.folder
          """
        var result = [String:Int]()
        let code = HistoryStore.select(db, sql, jobs.flatMap { [$0.session,$0.folder] }) { row in
            guard let bytes = sqlite3_column_text(row,0) else { return }
            let session = String(cString:bytes)
            let matches = jobs.filter { $0.session == session }
            if matches.count == 1, let job = matches.first {
                result[job.job] = Int(sqlite3_column_int64(row,1))
            }
        }
        return code == SQLITE_DONE ? result : [:]
    }
}

extension SwarmSnapshot {
    // A slot can be reused. Only the published member ID identifies the job.
    func liveMember(_ job: TeamReport, run: String) -> SwarmMember? {
        guard !id.isEmpty, id == run, status == .running, live, chat, job.workerID != nil,
              let member = members.first(where: { $0.id == job.id }),
              member.status == "running" || member.status == "idle" else { return nil }
        return member
    }

    func workerActivity(_ member: SwarmMember, job: TeamReport, now: TimeInterval) -> String {
        if let blocker = job.blockerLabel { return blocker }
        if member.status == "idle" || !job.running {
            return member.report != nil || job.report?.isEmpty == false
                ? L("Отчёт получен", "Reported") : L("Ответил", "Replied")
        }
        // Events carry sequence numbers, not timestamps. The clock measures
        // elapsed job time only, never time since a message or a tool call.
        let post = events.last { $0.kind == .peer && $0.member == member.id && $0.round == round && $0.seq > 0 }
        let label = post.map { event in L("Чат #\(event.seq)", "Chat #\(event.seq)") }
            ?? (round > 0 ? L("Раунд \(round)", "Round \(round)") : job.stateLabel)
        guard let start = job.recordedStart, start > 0, now >= start, now - start < 86400 else { return label }
        let elapsed = Int(now - start)
        return label + String(format: "  ·  %d:%02d", elapsed / 60, elapsed % 60)
    }
}

/// One chat per opened swarm. The desktop mounts only the current project's
/// view. The same view keeps its reply target, selection and unsent draft.
@MainActor
final class SwarmChat {
    private weak var host: Host?
    private let target: ProjectChannel
    private(set) var snapshot: SwarmSnapshot
    let view = SwarmChatView()
    private(set) var expanded = true
    private var readThrough = 0
    private var monitor: Task<Void, Never>?
    private var revision = 0
    private var sending = false
    private var sendError: String?
    private var statusError: String?
    private var tools = [String:Int]()

    func activity(for member: SwarmMember, job: TeamReport) -> String {
        guard statusError == nil, host?.feeds[id]?.availability.phase == .current else {
            return L("Нет данных", "Unavailable")
        }
        if job.running, member.status == "running", job.blockerLabel == nil, let n = tools[job.id] {
            return L("Вызовов: \(n)", "\(n) tool calls")
        }
        return snapshot.workerActivity(member, job: job, now: Date().timeIntervalSince1970)
    }

    var id: UUID { target.id }
    var unread: Int {
        snapshot.events.lazy.filter { $0.kind == .peer && $0.seq > self.readThrough }.count
    }

    init(host: Host, target: ProjectChannel, snapshot: SwarmSnapshot) {
        self.host = host
        self.target = target
        self.snapshot = snapshot
        view.onClose = { [weak self] in self?.toggle() }
        view.onDetails = { [weak self] in
            guard let self, !sending, let host = self.host, !host.examples, !host.testing, current else { return }
            host.openSwarm(id)
        }
        view.onRead = { [weak self] seq in
            guard let self, current, expanded, view.window?.isKeyWindow == true,
                  view.window?.attachedSheet == nil, seq > readThrough else { return }
            readThrough = min(seq, self.snapshot.eventSeq)
            self.host?.root.updateSwarmBadge()
        }
        view.onSend = { [weak self] text, to, reply in
            self?.send(text, to: to, reply: reply)
        }
        view.onWorker = { [weak self] run, event in
            self?.revealWorker(run, event: event)
        }
    }

    func matches(_ project: Project) -> Bool {
        project.id == id && project.validStation && project.path == target.root && project.remote == target.remote
    }
    private var current: Bool {
        guard let host, (!host.examples || host.testing), host.location == .project(id),
              host.swarmChats[id] === self, let project = host.workspace.project(id) else { return false }
        return matches(project)
    }

    func toggle() {
        guard current, let host else { return }
        expanded.toggle()
        host.root.mountSwarm(self)
        if expanded { view.focusComposer() }
        else if let focus = host.current.focus {
            _ = host.window.makeFirstResponder(host.windows[focus]?.term)
        }
    }

    func reveal() {
        expanded = true
        host?.root.mountSwarm(self)
        view.focusComposer()
    }

    func visibleRead() {
        if expanded && current { view.markVisibleRead() }
    }

    private func workerTargets(_ run: String) -> [TeamReport] {
        guard current, expanded, statusError == nil, let host,
              let feed = host.feeds[id], feed.availability.phase == .current,
              host.workerProjects.contains(id) else { return [] }
        return feed.jobs.filter { job in
            guard snapshot.liveMember(job, run: run) != nil else { return false }
            // Hidden workers have no view until explicitly revealed.
            guard let pane = host.root.workers.terminal(job.id) else { return true }
            return pane.id == job.workerID && (!pane.started || pane.opening || pane.available)
        }
    }

    private func revealWorker(_ run: String, event: SwarmEvent) {
        guard let host, host.root.swarmChat === self, host.window.attachedSheet == nil,
              event.kind == .peer, let member = event.member, snapshot.events.contains(event),
              let job = workerTargets(run).first(where: { $0.id == member }),
              job.blocksToolRefresh(localDirectory: target.remote == nil ? host.runtime.reports(id) : nil)
        else { return }
        host.navigate(to: .worker(id, job.id))
    }

    func refreshWorkerLinks() {
        guard current, expanded else { return }
        let ids = Set(workerTargets(snapshot.id).map(\.id))
        view.setWorkerLinks(ids, counts:tools.filter { ids.contains($0.key) })
    }

    private func render() {
        guard current else { return }
        host?.root.workers.refreshSwarm(id)
        if expanded {
            view.render(project: target.title, snapshot: snapshot, sending: sending,
                        error: sendError ?? statusError)
            refreshWorkerLinks()
        }
        host?.root.updateSwarmBadge()
    }

    /// The details sheet already refreshes itself. Reuse those results while
    /// it owns focus, and resume the lighter desktop monitor upon dismissal.
    func observe(_ next: SwarmSnapshot) {
        // The details sheet can discover a replacement run while polling is paused.
        guard next.id == snapshot.id else {
            if current { host?.forgetSwarm(id) }
            return
        }
        guard next.eventSeq >= snapshot.eventSeq,
              next.status != .running || (snapshot.status == .running && next.round >= snapshot.round) else { return }
        revision &+= 1
        snapshot = next
        statusError = nil
        render()
        if next.status != .running { pause() }
    }

    func pause() {
        monitor?.cancel()
        monitor = nil
    }

    func resume() {
        guard current, let window = host?.window else { pause(); return }
        // A newly mounted pane already has a snapshot, even while AppKit is
        // restoring focus after the sheet. Visibility gates polling only.
        render()
        guard window.occlusionState.contains(.visible), !window.isMiniaturized else { pause(); return }
        guard monitor == nil, snapshot.status == .running, host?.testing == false else { return }
        monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.current, self.snapshot.status == .running else { return }
                if !self.sending && self.host?.window.attachedSheet == nil {
                    await self.poll()
                }
                let delay = self.target.remote != nil ? 4500 : (self.expanded ? 1200 : 2500)
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
        }
    }

    private func toolCounts(_ next: SwarmSnapshot) async -> [String:Int] {
        guard next.id == snapshot.id, next.status == .running, target.remote == nil,
              let host, let feed = host.feeds[id], feed.availability.phase == .current else { return [:] }
        let reports = host.runtime.reports(id)
        let targets = feed.jobs.compactMap { job -> SwarmToolCounts.Target? in
            guard next.liveMember(job, run:next.id)?.status == "running" else { return nil }
            return SwarmToolCounts.Target(job, root:target.root, reports:reports)
        }
        guard !targets.isEmpty else { return [:] }
        let env = host.runtime.environment
        let base = env["XDG_DATA_HOME"] ?? (env["HOME"] ?? NSHomeDirectory()) + "/.local/share"
        return await Task.detached(priority:.utility) {
            SwarmToolCounts.read(targets, db:base + "/opencode/opencode.db")
        }.value
    }

    private func poll() async {
        let epoch = revision
        do {
            let raw = try await target.call(["op":"swarm_status"])
            guard current, !Task.isCancelled, epoch == revision else { return }
            let next = try SwarmSnapshot(raw)
            let counts = await toolCounts(next)
            guard current, !Task.isCancelled, epoch == revision else { return }
            tools = counts
            observe(next)
        } catch {
            guard current, !Task.isCancelled, epoch == revision else { return }
            statusError = L("Не удалось обновить чат. Повторяю…", "Could not refresh chat. Retrying…")
            render()
        }
    }

    private func send(_ text: String, to: String, reply: Int?) {
        guard current, expanded, !sending, snapshot.status == .running, snapshot.live,
              snapshot.chat, !text.isEmpty, text.utf8.count <= 2000,
              to == "all" || snapshot.members.contains(where: { $0.id == to }) else { return }
        if let reply, !snapshot.events.contains(where: { $0.seq == reply }) {
            sendError = L("Исходное сообщение уже вне ленты. Сними ответ и отправь снова.",
                          "The original message has left the chat. Clear the reply and send again.")
            render()
            return
        }
        var request: [String:Any] = ["op":"swarm_chat", "id":snapshot.id, "text":text,
                                    "request":UUID().uuidString, "to":to]
        if let reply { request["replyTo"] = reply }
        guard host?.testing == false else { return }
        revision &+= 1
        sendError = nil
        sending = true
        render()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sending = false; self.render() }
            do {
                let next = try SwarmSnapshot(try await self.target.call(request))
                guard next.id == self.snapshot.id else { throw SSHIssue() }
                self.view.didSend()
                self.observe(next)
            } catch {
                self.sendError = L("Проверь ленту перед повторной отправкой. ", "Check the chat before retrying. ") + error.localizedDescription
            }
        }
    }
}

extension Host {
    func forgetSwarm(_ id: UUID) {
        swarmChats.removeValue(forKey: id)?.pause()
        root.workers.refreshSwarm(id)
        if root.swarmChat?.id == id { root.mountSwarm(nil) }
    }

    func showSwarmChat(_ target: ProjectChannel, _ next: SwarmSnapshot) {
        let id = target.id
        guard !examples || testing, let project = workspace.project(id), project.validStation,
              target.root == project.path, target.remote == project.remote, next.chat else { return }
        let chat: SwarmChat
        if let existing = swarmChats[id], existing.matches(project), existing.snapshot.id == next.id {
            chat = existing
            chat.observe(next)
        } else {
            forgetSwarm(id)
            chat = SwarmChat(host: self, target: target, snapshot: next)
            swarmChats[id] = chat
        }
        if location != .project(id) { show(.project(id), animate:false) }
        if location == .project(id) { chat.reveal() }
    }
}


final class SwarmBadge: NSTextField {
    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        alignment = .center
        font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        textColor = .black
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.cornerRadius = 7
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
