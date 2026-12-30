import Foundation

/// A single authenticated phone. Keep its navigation, tickets and pending
/// operations separate from the lifetime of the HTTP server and desktop UI.
@MainActor
final class MobileWorkspace {
    typealias Object = MobileGate.Object
    private weak var host:Host?
    private weak var gate:MobileGate?
    private var generation:UUID? = UUID()
    private let push = MobilePush()
    private var canCreate:Bool { parent != nil }
    private var projectID: UUID?
    private var selectionVersion = UUID()
    private weak var observed: SessionView?
    private var lastPush = Date.distantPast
    let writable:Bool
    private var visible: (id:UUID,rows:[String],ticket:String,at:ContinuousClock.Instant)?
    private var plan: TeamPlan?
    private var fetching: Task<Void,Never>?
    private var lastPlan = Date.distantPast
    private var planState = "loading"
    private var jobStates = [UUID:[String:String]]()
    private let parent: MobileProjects.Root?
    private var agents = [AgentKind]()
    private var creation: Object?
    private var creating: Task<Void,Never>?
    private var requests = MobileProjects.CreationHistory()

    init(host:Host,gate:MobileGate,writable:Bool,parent:MobileProjects.Root?) {
        self.host = host
        self.gate = gate
        self.writable = writable
        self.parent = parent
        if parent != nil {
            let favorite = host.favorite
            agents = ([favorite] + AgentKind.allCases.filter { $0 != favorite }).filter { $0 == .zsh || host.runtime.has($0) }
        }
        gate.perform = { [weak self] data in self?.handle(data) ?? ["error":"closed"] }
    }

    func close() {
        generation = nil
        gate?.perform = nil
        creating?.cancel()
        select(nil)
        push.cancel()
    }

    private func observe(_ pane:SessionView?) {
        guard pane == nil || observed !== pane else { return }
        observed?.mobileStopWriting()
        visible = nil
        observed = pane
    }

    private func select(_ id:UUID?) {
        guard projectID != id else { return }
        observe(nil)
        projectID = id
        selectionVersion = UUID()
        fetching?.cancel()
        fetching = nil
        plan = nil
        lastPlan = .distantPast
        planState = "loading"
    }

    private func pane(_ id:UUID) -> SessionView? {
        guard let host, let projectID, host.workspace.owner(id)?.id == projectID,
              let view = host.windows[id], view.available else { return nil }
        return view
    }

    private func notify() {
        guard Date().timeIntervalSince(lastPush) >= 4 else { return }
        lastPush = Date()
        push.notify()
    }

    func alert(session:UUID) {
        if gate?.paired == true, gate?.expired() == false, push.enabled == true,
           host?.workspace.owner(session) != nil, host?.windows[session]?.available == true { notify() }
    }

    func reportsChanged(in id:UUID) {
        guard gate?.paired == true, gate?.expired() == false, push.enabled == true,
              host?.workspace.project(id) != nil, let feed = host?.feeds[id], feed.availability.phase == .current else { return }
        var next = [String:String]()
        for job in feed.jobs { next[job.id] = job.status }
        if let old = jobStates[id], next.contains(where: { key,state in
            old[key] == "running" && state != "running"
        }) { notify() }
        jobStates[id] = next
    }

    private func create(_ message:Object,host:Host) -> Object {
        guard let generation, let parent, !host.examples || host.testing else { return ["error":"readonly"] }
        let request:MobileProjects.Request
        do { request = try MobileProjects.Request(message,root:parent,agents:agents) }
        catch { return ["error":"invalid"] }
        switch requests.match(request) {
        case .current: return ["ok":true]
        case .consumed: return ["error":"exists"]
        case .new: break
        }
        guard creating == nil, host.changingRoles.isEmpty else { return ["error":"busy"] }
        let runtime = host.runtime
        let reference = message["request"] as? String ?? request.request.uuidString
        guard let folder = parent.child(request.name), !host.hasFolder(folder) else { return ["error":"exists"] }
        requests.accept(request)
        creation = ["request":reference,"status":"pending"]
        creating = Task { [weak self,weak host] in
            guard let self, self.generation == generation, self.gate?.expired() == false else { return }
            defer { if self.generation == generation { self.creating = nil } }
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    guard request.agent == .zsh || runtime.has(request.agent) else { throw MobileProjects.Failure.invalid }
                    let folder = try parent.makeFolder(request.name)
                    return ProjectCreation(runtime:runtime).setup(folder:folder,repo:nil)
                }.value
                guard let host, self.generation == generation, self.gate?.expired() == false,
                      !Task.isCancelled else { return }
                let outcome = try host.includeFromMobile(result.folder,kind:request.agent)
                var reply:Object = ["request":reference,"status":"done","project":outcome.project.uuidString]
                if !outcome.started {
                    reply["warning"] = L("Проект создан. Проверь запуск терминала на Mac.", "Project created. Check terminal startup on your Mac.")
                } else if result.issue != nil {
                    reply["warning"] = L("Проект создан без Git.", "Project created without Git.")
                }
                self.creation = reply
            } catch {
                guard self.generation == generation else { return }
                let code = (error as? MobileProjects.Failure)?.rawValue ?? "failed"
                self.creation = ["request":reference,"status":"failed","error":code]
            }
        }
        return ["ok":true]
    }

    private func handle(_ message:Object) -> Object {
        guard let host, !host.stopped, generation != nil, gate?.paired == true, gate?.expired() == false else {
            return ["error":"closed"]
        }
        let action = message["action"] as? String
        let tab = message["tab"] as? String
        switch action {
        case "subscribe":
            guard !push.enabled, let endpoint = message["endpoint"] as? String, let key = message["p256dh"] as? String,
                  let auth = message["auth"] as? String,
                  push.subscribe(endpoint:endpoint,p256dh:key,auth:auth) else { return ["error":"subscription"] }
            for id in host.feeds.keys { reportsChanged(in:id) }
            return ["ok":true]
        case "unsubscribe":
            push.cancel()
            jobStates.removeAll()
            return ["ok":true]
        case "create": return create(message,host:host)
        case "state" where tab == "projects":
            select(nil)
            let list = MobileProjects.list(host.navigationProjects) { host.windows[$0]?.available == true }
            var result:Object = ["projects":list, "write":writable, "create":canCreate,
                                 "push":push.enabled, "pushKey":push.publicKey,
                                 "agents":agents.map { ["id":$0.rawValue,"name":$0.title] },
                                 "parent":parent?.url.lastPathComponent ?? ""]
            result["creation"] = creation
            return result
        default: break
        }
        guard let raw = message["project"] as? String, let id = UUID(uuidString:raw),
              let p = host.workspace.project(id) else { return ["error":"project"] }
        // Mutations can never switch projects. A late request from another tab
        // cannot reuse a ticket or a plan revision for a different project.
        if action == "state" { select(id) }
        guard projectID == id else { return ["error":"stale"] }
        let selection = (message["id"] as? String).flatMap(UUID.init(uuidString:))
        switch action {
        case "send":
            guard let input = message["text"] as? String, MobileTerminal.input(input) != nil else { return ["error":"input"] }
            let last = visible
            visible = nil
            guard writable, let last, last.id == selection, last.ticket == message["ticket"] as? String,
                  last.at.duration(to:.now) < .seconds(6), let view = pane(last.id), observed === view,
                  !last.rows.isEmpty, last.rows == view.mobileRows(), view.mobileSend(input) else { return ["error":"stale"] }
            return ["ok":true]
        case "step":
            guard writable, fetching == nil, let plan, planState == "ready",
                  plan.revision == message["revision"] as? Int,
                  let row = plan.steps.first(where: { $0.id == message["step"] as? String }),
                  let raw = message["status"] as? String, let next = TeamPlan.Status(rawValue:raw),
                  next != row.status, [.running,.blocked,.done].contains(next) else { return ["error":"stale"] }
            requestPlan(p,host,edit:(plan,row,next))
            return ["ok":true]
        case "state": break
        default: return ["error":"invalid"]
        }

        let list:[Object] = p.sessions.map { s in
            let view = host.windows[s.id]
            let live = view?.available == true
            return ["id":s.id.uuidString, "name":s.displayName, "kind":s.kind.title, "live":live,
                    "leader":s.id == p.leaderID, "status":live ? (view?.activity.label ?? "") : AgentActivity.offline.label]
        }
        var result:Object = ["project":p.title, "write":writable, "sessions":list,
                             "push":push.enabled, "pushKey":push.publicKey]
        if tab == "team" {
            observe(nil)
            if p.teamLeaderID != nil, host.feeds[id] == nil, !host.wakeRecovery.sleeping { host.connectReports(id) }
            let feed = host.feeds[id]
            result["fresh"] = feed?.availability.phase == .current
            let workers:[Object] = (feed?.jobs ?? []).prefix(40).map { job in
                ["id":job.id,"title":job.title ?? job.profile.title,"agent":job.profileTitle,"status":job.stateLabel,
                 "report":String((job.report ?? job.preview ?? "").prefix(4096))]
            }
            result["workers"] = workers
        } else if tab == "plan" {
            observe(nil)
            if fetching == nil && Date().timeIntervalSince(lastPlan) > 6 { requestPlan(p,host) }
            result["planState"] = planState
            if let plan {
                let steps:[Object] = plan.steps.map { ["id":$0.id,"title":$0.title,"status":$0.status.rawValue,
                    "ready":plan.ready.contains($0.id)] }
                result["plan"] = ["title":plan.title ?? "", "steps":steps,"revision":plan.revision] as Object
            }
        } else {
            let session = p.sessions.first(where:{ $0.id == selection }) ??
                p.sessions.first(where:{ $0.id == p.leaderID && host.windows[$0.id]?.available == true }) ??
                p.sessions.first(where:{ host.windows[$0.id]?.available == true }) ?? p.sessions.first
            guard let session else { observe(nil); return result }
            result["current"] = session.id.uuidString
            guard let view = pane(session.id) else {
                observe(nil)
                result["rows"] = [String]()
                result["canSend"] = false
                return result
            }
            observe(view)
            let rows = view.mobileRows()
            let same = visible?.id == session.id && visible?.rows == rows
            let ticket = same ? (visible?.ticket ?? UUID().uuidString) : UUID().uuidString
            result["canSend"] = writable && !rows.isEmpty && view.mobileCanWrite
            if !same || message["seen"] as? String != ticket { result["rows"] = rows }
            result["ticket"] = ticket
            visible = (session.id,rows,ticket,.now)
        }
        return result
    }

    private func requestPlan(_ p:Project,_ host:Host,edit:(TeamPlan,TeamPlan.Row,TeamPlan.Status)? = nil) {
        let version = selectionVersion
        guard let generation else { return }
        let channel = ProjectChannel(p,host:host)
        if edit != nil { planState = "saving" }
        fetching = Task { [weak self] in
            guard let self, self.generation == generation, self.selectionVersion == version else { return }
            defer {
                if self.generation == generation, self.selectionVersion == version {
                    self.fetching = nil
                    self.lastPlan = Date()
                }
            }
            do {
                let updated:TeamPlan
                if let (current,row,next) = edit {
                    let detail:TeamPlan.Detail = try await channel.planReply(["op":"plan_detail","id":row.id])
                    guard self.generation == generation, self.selectionVersion == version, self.gate?.expired() == false, self.writable,
                          self.host?.workspace.project(p.id) != nil, detail.matches(current,row),
                          let request = detail.update(next,note:"") else { throw CancellationError() }
                    updated = try await channel.planReply(request)
                } else {
                    updated = try await channel.planReply(["op":"plan_resume"])
                }
                guard self.generation == generation, self.selectionVersion == version else { return }
                self.plan = updated
                self.planState = "ready"
            } catch {
                guard self.generation == generation, self.selectionVersion == version else { return }
                self.planState = edit == nil ? "unavailable" : "changed"
            }
        }
    }
}
