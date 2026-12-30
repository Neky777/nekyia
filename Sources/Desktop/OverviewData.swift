import Foundation

// The journal only retains turn receipts, never terminal text, prompts or answers.
struct OverviewReceipts: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let leader:UUID, token:String, time:TimeInterval
    }
    private(set) var latest = [UUID:String]()
    private(set) var unread = Set<UUID>()
    private(set) var history = [Entry]()

    mutating func observe(_ leader:UUID, token:String?, baseline:Bool, at time:TimeInterval) {
        let previous = latest[leader]
        if let token, token.utf8.count == 24, token.allSatisfy(\.isHexDigit), token != previous {
            latest[leader] = token
            if !baseline || previous != nil {
                unread.insert(leader)
                history.append(Entry(leader:leader,token:token,time:time))
                if history.count > 200 { history.removeFirst(history.count-200) }
            }
        } else if baseline && previous == nil {
            latest[leader] = ""
        }
    }
    mutating func read(_ id:UUID) { unread.remove(id) }
    mutating func keep(_ ids:Set<UUID>) {
        latest = latest.filter{ids.contains($0.key)}
        unread.formIntersection(ids)
        history.removeAll{!ids.contains($0.leader)}
    }
}

struct OverviewData: Encodable, Equatable, Sendable {
    // Pass only the display facts the builder needs across the actor boundary.
    // Live sessions, paths and workspace state stay with the host.
    struct ProjectInfo: Sendable {
        let id:UUID, title:String, leaderID:UUID?, leader:String?
        let sessionCount:Int, remote:Bool, station:Bool, pinned:Bool, lastOpened:Date?

        init(_ project:Project) {
            id = project.id
            title = project.title
            let lead = project.teamLeaderID
            leaderID = lead
            leader = lead.flatMap { id in project.sessions.first{$0.id == id}?.kind.title }
            sessionCount = project.sessions.count
            remote = project.remote != nil
            station = project.station != nil
            pinned = project.pinnedAt != nil
            lastOpened = project.lastOpened
        }
    }
    struct Row:Encodable, Equatable {
        let id:UUID, title:String, icon:String, status:String
        let time:Double?
        var reportPhase:ReportAvailability.Phase?
    }
    struct Update:Encodable, Equatable {
        let id:UUID, action:String, icon:String, detail:String, time:Double
        var card:String? = nil
        var complete = false
        var job: String? = nil
        var outcome: String? = nil
        var tokens: Int? = nil
        var cost: Double? = nil
    }
    struct Art:Sendable {
        let id:String, time:Double
    }
    var projects = [Row]()
    var activity = [Update]()
    var attention = [Update]()
    var brief = OverviewBrief()
    let name:String?
    let english:Bool
    let motion:Bool
    let mono:Bool
    let welcome:Bool
    var theme = "graphite"

    static func clean(_ input:String)->String {
        String(input.unicodeScalars.filter{!CharacterSet.controlCharacters.contains($0)}
            .map(String.init).joined().trimmingCharacters(in:.whitespacesAndNewlines).prefix(32))
    }
    static func newer(_ a:Update,_ b:Update)->Bool {
        if a.time != b.time { return a.time > b.time }
        return a.id < b.id
    }

    mutating func append(_ p:Project, jobs:[TeamReport], replies:[OverviewReceipts.Entry], unread:Bool,
                         works:[Art], seen:Set<String>, now:TimeInterval,
                         reportsLoaded:Bool = true, availability:ReportAvailability? = nil) {
        append(ProjectInfo(p),jobs:jobs,replies:replies,unread:unread,works:works,seen:seen,now:now,
               reportsLoaded:reportsLoaded,availability:availability)
    }

    mutating func append(_ p:ProjectInfo, jobs:[TeamReport], replies:[OverviewReceipts.Entry], unread:Bool,
                         works:[Art], seen:Set<String>, now:TimeInterval,
                         reportsLoaded:Bool = true, availability:ReportAvailability? = nil) {
        let loaded = availability.map { $0.phase == .current } ?? reportsLoaded
        // Do not count cached tasks as active work, new requests or measured totals.
        let jobs = loaded ? jobs : []
        let unavailable = p.leaderID != nil && !loaded
        let id = p.id
        let week = now - 7*86400
        let remote = p.remote
        let firstEvent = activity.count
        let leader = p.leader ?? L("Оркестратор","Orchestrator")
        for reply in replies where reply.time >= week {
            activity.append(Update(id:id, action:"reply", icon:"lead", detail:L("\(leader) ответил","\(leader) replied"),time:reply.time))
        }
        if unread {
            attention.append(Update(id:id,action:"reply",icon:"lead", detail:L("Новый ответ от \(leader)","New reply from \(leader)"),
                                    time:replies.last?.time ?? 0))
        }
        let unseen = works.lazy.filter { !seen.contains($0.id) }
        let firstUnseen = unseen.first
        if let art = firstUnseen {
            let count = seen.isEmpty ? works.count : unseen.count
            attention.append(Update(id:id,action:"art",icon:"artboard",
                                    detail:L("Новые работы на холсте · \(count)",count == 1 ? "New work on the canvas" : "\(count) new works on the canvas"),
                                    time:art.time,card:art.id))
        }
        for art in works.prefix(40) where art.time >= week {
            activity.append(Update(id:id,action:"art",icon:"artboard",detail:L("На холсте появилась работа","New work added to the canvas"),time:art.time,card:art.id))
        }
        // Pass only routing IDs, presentation labels and validated counters to WebKit.
        // Keep reports, drafts, channel text and filesystem paths in the native views.
        for job in jobs {
            let task = job.title?.trimmingCharacters(in:.whitespacesAndNewlines)
            let name = task.flatMap { $0.isEmpty ? nil : String($0.prefix(84)) } ?? job.profile.title
            if !p.station {
                for (action, stamp, label) in [
                    ("messages", job.messageAt, L("Сообщение для тебя", "Message for you")),
                    ("resources", job.resourceAt, L("Запрос ресурсов", "Resource request"))
                ] {
                    guard let stamp, stamp >= week, stamp <= now + 120 else {continue}
                    activity.append(Update(id:id,action:action,icon:"team",detail:"\(label) · \(name)",
                                         time:stamp,job:job.id,outcome:"review"))
                }
            }
            let time = job.hintTime ?? job.finished ?? (job.running ? nil : job.repliedAt) ?? job.started
            guard time >= week, time <= now+120 else { continue }
            let retried = job.replacement != nil
            let blocked = job.needsHelp || job.decisionLabel != nil
            let failed = job.status == "failed" || job.status == "interrupted"
            let completed = job.status == "done" && job.finished != nil && !blocked && !retried
            let desc: String
            let outcome: String
            if retried {
                desc = L("Передано другому агенту", "Reassigned")
                outcome = "other"
            } else if blocked || failed {
                desc = job.stateLabel
                outcome = "review"
            } else if job.running {
                desc = L("В работе","Running")
                outcome = "running"
            } else {
                desc = job.stateLabel
                outcome = completed || job.status == "idle" ? "returned" : "other"
            }
            let meter = job.meter
            activity.append(Update(id:id,action:!p.station ? "reports" : "project",icon:"team",
                                 detail:"\(desc) · \(name)",time:time,complete:completed,job:job.id,
                                 outcome:outcome,tokens:meter.map { $0.input + $0.output },cost:meter?.price))
        }
        if let opened = p.lastOpened?.timeIntervalSince1970, opened >= week {
            activity.append(Update(id:id,action:"project",icon:"open",detail:L("Открыт проект","Project opened"),time:opened))
        }
        // finish() orders the combined feed once. Only a maximum is needed here.
        let newest = activity[firstEvent...].lazy.map(\.time).max()
        let active = jobs.lazy.filter(\.running).count
        let latest = jobs.max{($0.finished ?? $0.started)<($1.finished ?? $1.started)}
        let status:String
        if unavailable {
            status = availability?.notice(remote:remote) ?? L("Отчёты не загружены", "Reports not loaded")
        } else if unread {status = L("Новый ответ","New reply")}
        else if firstUnseen != nil {status = L("На холсте есть новое","New on canvas")}
        else if active > 0 {status = L("Заданий в работе · \(active)","In progress · \(active)")}
        else if let latest, now-(latest.finished ?? latest.started)<86400 {
            status = latest.profile.title + " · " + latest.stateLabel
        } else if p.leaderID != nil && jobs.isEmpty {
            status = L("Заданий пока нет","No tasks yet")
        } else {
            let count = p.sessionCount
            status = L("Сессий · \(count)",count == 1 ? "1 session" : "\(count) sessions")
        }
        let icon = remote ? "server" : (p.leaderID != nil ? "lead" : !works.isEmpty ? "artboard" : p.pinned ? "pin" : "agents")
        projects.append(Row(id:id,title:p.title,icon:icon,status:status,
                            time:newest ?? p.lastOpened?.timeIntervalSince1970,
                            reportPhase:unavailable ? (availability?.phase ?? .disconnected) : nil))
        brief.add(p,jobs:jobs,loaded:loaded,now:now,availability:availability)
    }
    mutating func finish() {
        attention.sort(by:Self.newer)
        activity.sort(by:Self.newer)
        brief.finish()
    }
}
