import Foundation
import Testing
@testable import Desktop

@Suite struct OverviewBriefTests {
    private func project(_ name: String, leader: Bool = true) -> Project {
        var project = Project(URL(fileURLWithPath: "/tmp/Brief/" + name), color: 0,
                              sessions: [Session("Codex", agent: .codex)])
        if leader {
            project.team = ProjectTeam(leader: project.sessions[0].id, profiles: [.codex], isolated: false)
        }
        return project
    }

    private func station() -> Project {
        StationLink(target: "example", project: "p_abc", session: "s_abc", path: "/tmp/Station",
                    name: "Station", identity: "identity")
            .makeProject(title: "Station", color: 1)
    }

    private func decodeJobs(_ json: String) throws -> [TeamReport] {
        try JSONDecoder().decode([TeamReport].self, from: Data(json.utf8))
    }

    private func snapshot() -> OverviewData {
        OverviewData(name: "Neky", english: true, motion: true, mono: false, welcome: false)
    }

    @Test func briefSurfacesCurrentPromptsAndReviewWithoutCountingReplacedWork() throws {
        let jobs = try decodeJobs(#"""
        [
         {"id":"login","profile":"pi","status":"running","started":40,"terminalHint":"login","hintAt":90,"preview":"private terminal output"},
         {"id":"old","profile":"pi","status":"done","replacement":"pr","blocker":"limit","finished":60},
         {"id":"pr","profile":"codex","status":"idle","retryOf":"old","repliedAt":80,"github":{"phase":"ready","url":"https://github.com/test/project/pull/9"}},
         {"id":"test","profile":"pi","status":"done","finished":70,"outcome":{"checks":[{"name":"build","status":"failed"}]}}
        ]
        """#)
        var data = snapshot()
        data.append(project("Demo"), jobs:jobs, replies:[], unread:false, works:[], seen:[], now:100)
        data.finish()
        let rows = data.brief.items
        #expect(rows.map(\.job) == ["login","pr","test"])
        #expect(rows.allSatisfy { $0.group == .needs && $0.action == "reports" })
        #expect(rows.first?.state == WorkerHint.login.label)
        #expect(rows.dropFirst().first?.state.contains("PR #9") == true)
        let content = try JSONEncoder().encode(data.brief)
        #expect(!String(decoding:content,as:UTF8.self).contains("private terminal output"))
    }

    @Test func githubReviewedPRLeavesTheReviewQueueOnlyForTheExactRevision() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ledger = directory.appendingPathComponent("github-decisions")
        let id = "0123456789abcdef01234567"
        let sha = String(repeating:"a",count:40)
        try FileManager.default.createDirectory(at:ledger,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:directory) }
        let job = directory.appendingPathComponent(id + ".json")
        let record = ledger.appendingPathComponent(id + ".json")
        let raw = #"{"id":"\#(id)","leader":"one","turns":3,"profile":"pi","status":"done","finished":80,"messageAt":65,"helpAt":66,"resourceAt":67,"github":{"pull":true,"phase":"ready","sha":"\#(sha)","decision":"approved","url":"https://github.com/test/project/pull/9"}}"#
        try Data(raw.utf8).write(to:job)
        func set(_ decision: String, leader: String = "one", head: String? = nil, turn: Int = 3) throws {
            let body: [String:Any] = ["leader":leader, "id":id, "turn":turn, "sha":head ?? sha, "decision":decision]
            try JSONSerialization.data(withJSONObject:body).write(to:record,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:record.path)
        }
        func current() throws -> TeamReport { try #require(TeamReport.readRecent(directory).first) }
        #expect(try current().github?.decision == nil)
        try set("merged",leader:"two")
        #expect(try current().github?.phase == "ready")
        try set("merged",head:String(repeating:"b",count:40))
        #expect(try current().github?.phase == "ready")
        try set("merged",turn:2)
        #expect(try current().github?.phase == "ready")
        try set("changes_requested")
        let changes = try current().decisionLabel
        try set("approved")
        #expect(try current().decisionLabel != changes)
        try set("merged")
        let merged = try current()
        #expect(merged.github?.phase == "merged")
        #expect(merged.decisionLabel == nil && merged.stateLabel.contains("PR #9"))
        var data = snapshot()
        data.append(project("Demo"),jobs:[merged],replies:[],unread:false,works:[],seen:[],now:100)
        data.finish()
        #expect(data.brief.items.filter { $0.job == id }.map(\.group) == [.done])
        #expect(try Data(contentsOf:job) == Data(raw.utf8))
        let other = directory.appendingPathComponent("other")
        try FileManager.default.moveItem(at:record,to:other)
        try FileManager.default.createSymbolicLink(at:record,withDestinationURL:other)
        #expect(try current().github?.decision == nil)
        try FileManager.default.removeItem(at:record)
        try FileManager.default.moveItem(at:other,to:record)
        try FileManager.default.moveItem(at:ledger,to:other)
        try FileManager.default.createSymbolicLink(at:ledger,withDestinationURL:other)
        #expect(try current().github?.decision == nil)
    }

    @Test func briefPrioritizesActionableFactsAndKeepsDrillInIDs() throws {
        let web = project("Web")
        let server = project("Server")
        let remote = station()
        let missing = project("Missing")
        let plain = project("Plain", leader: false)

        let webJobs = try decodeJobs(#"""
        [
         {"id":"m1","profile":"codex","status":"running","started":100,"title":"Fix login","messageAt":480,
          "report":"private answer","preview":"private terminal"},
         {"id":"b1","profile":"pi","status":"idle","started":110,"title":"Review schema","blocker":"access",
          "resourceAt":450,"repliedAt":440,"report":"private answer"},
         {"id":"r1","profile":"pi","status":"running","started":120,"title":"Pack release",
          "messageAt":200,"helpAt":210,"resourceAt":470},
         {"id":"old","profile":"pi","status":"done","started":50,"finished":90,"replacement":"m1",
          "title":"Old attempt","messageAt":400},
         {"id":"i1","profile":"codex","status":"idle","started":130,"repliedAt":300,"title":"Check copy"}
        ]
        """#)
        let serverJobs = try decodeJobs(#"""
        [
         {"id":"d1","profile":"codex","status":"done","started":140,"finished":460,"title":"Ship docs"},
         {"id":"d2","profile":"codex","status":"done","started":150,"title":"Done without time"},
         {"id":"x1","profile":"pi","status":"interrupted","started":160,"finished":430,"title":"Build"},
         {"id":"f1","profile":"pi","status":"failed","started":170,"finished":440,"title":"Deploy"},
         {"id":"c1","profile":"pi","status":"cancelled","started":180,"finished":420,"title":"Cleanup"},
         {"id":"u1","profile":"pi","status":"mystery","started":190,"finished":410,"title":"Mystery"},
         {"id":"b2","profile":"pi","status":"done","started":198,"finished":455,"blocker":"limit",
          "resourceAt":452,"title":"Quota"}
        ]
        """#)
        let stationJobs = try decodeJobs(#"""
        [
         {"id":"s1","profile":"codex","status":"running","started":100,"title":"Server task",
          "messageAt":400,"resourceAt":401}
        ]
        """#)

        var data = snapshot()
        data.append(web, jobs: webJobs, replies: [], unread: false, works: [], seen: [], now: 500)
        data.append(server, jobs: serverJobs, replies: [], unread: false, works: [], seen: [], now: 500)
        data.append(remote, jobs: stationJobs, replies: [], unread: false, works: [], seen: [], now: 500)
        data.append(missing, jobs: [], replies: [], unread: false, works: [], seen: [], now: 500,
                    reportsLoaded: false)
        data.append(plain, jobs: [], replies: [], unread: false, works: [], seen: [], now: 500,
                    reportsLoaded: false)
        data.finish()
        let items = data.brief.items

        // Groups: actionable requests and blockers first, then stopped work,
        // ongoing work, completed jobs and finally unknown facts.
        let groups = items.map(\.group)
        #expect(groups == groups.sorted { order($0) < order($1) })
        #expect(Set(groups) == [.needs, .stopped, .ongoing, .done, .unknown])
        #expect(items.first?.group == .needs)

        // Superseded jobs never add work or stale requests.
        #expect(!items.contains { $0.job == "old" })

        let needs = items.filter { $0.group == .needs }
        #expect(needs.compactMap(\.job) == ["m1", "r1", "b2", "b1", "r1", "r1"])
        #expect(needs.map(\.time) == [480, 470, 452, 450, 210, 200])
        let m1 = needs.first { $0.job == "m1" }
        #expect(m1?.action == "messages")
        #expect(m1?.state == L("Сообщение для тебя", "Message for you"))
        #expect(m1?.context == L("В работе", "Running"))
        #expect(m1?.time == 480)
        #expect(m1?.live == true)
        #expect(m1?.task == "Fix login")

        let blocked = needs.first { $0.job == "b1" }
        #expect(blocked?.action == "reports")
        #expect(blocked?.state == L("Нужен доступ", "Access needed"))
        #expect(blocked?.context == L("Ответил · сеанс открыт", "Replied · session open"))
        #expect(blocked?.time == 450)
        #expect(blocked?.live == true)
        #expect(needs.first { $0.job == "b2" }?.time == 452)
        // A blocker also stamps resourceAt; it is shown once as the blocker.
        #expect(!needs.contains { $0.job == "b1" && $0.action == "resources" })
        #expect(needs.first { $0.job == "b2" }?.state == L("Исчерпан лимит", "Limit reached"))
        #expect(needs.first { $0.job == "b2" }?.action == "reports")

        let r1 = needs.filter { $0.job == "r1" }
        #expect(Set(r1.map(\.action)) == ["messages", "resources"])
        #expect(r1.first { $0.state == L("Просьба о помощи", "Help request") }?.action == "messages")
        #expect(r1.first { $0.state == L("Просьба о помощи", "Help request") }?.time == 210)
        #expect(r1.first { $0.action == "resources" }?.time == 470)
        #expect(r1.allSatisfy { $0.live && $0.context == L("В работе", "Running") })

        // Newest actionable items first.
        #expect(needs.first?.job == "m1")

        // Station projects keep their own project view: no inbox requests,
        // and every drill-in falls back to the project itself.
        #expect(!items.contains { $0.id == remote.id && $0.group == .needs })
        let stationItem = items.first { $0.job == "s1" }
        #expect(stationItem?.group == .ongoing)
        #expect(stationItem?.action == "project")
        #expect(stationItem?.state == L("В работе", "Running"))

        // Stopped and completed facts sort newest first and stay informational.
        let stopped = items.filter { $0.group == .stopped }
        #expect(stopped.map(\.job) == ["f1", "x1", "c1"])
        #expect(stopped.map(\.time) == [440, 430, 420])
        #expect(stopped.allSatisfy { !$0.live && $0.action == "reports" })
        #expect(stopped.map(\.state) == [
            L("Ошибка", "Error"), L("Прервано", "Interrupted"), L("Отменено", "Cancelled")
        ])

        let done = items.filter { $0.group == .done }
        #expect(done.map(\.job) == ["d1"])
        #expect(done.first?.time == 460)
        #expect(done.first?.live == false)

        // Running jobs precede idle sessions; blocked jobs live in needs only.
        let ongoing = items.filter { $0.group == .ongoing }
        #expect(ongoing.compactMap(\.job) == ["r1", "m1", "s1", "i1"])
        #expect(ongoing.first?.job == "r1")
        #expect(ongoing.first { $0.job == "i1" }?.state == L("Ответил · сеанс открыт", "Replied · session open"))
        #expect(!ongoing.contains { $0.job == "b1" || $0.job == "b2" })
        #expect(ongoing.allSatisfy { $0.live })

        // Unknown facts are separated instead of guessed.
        let unknown = items.filter { $0.group == .unknown }
        #expect(unknown.contains { $0.job == "u1" && $0.state == L("Неизвестный статус", "Unknown state") && $0.time == 410 })
        #expect(unknown.contains { $0.job == "d2" && $0.state == L("Готово · время неизвестно", "Done · time unknown") && $0.time == nil })
        #expect(!done.contains { $0.job == "d2" })
        let unloaded = unknown.first { $0.id == missing.id }
        #expect(unloaded?.task == nil)
        #expect(unloaded?.job == nil)
        #expect(unloaded?.action == "project")
        #expect(unloaded?.state == L("Отчёты не загружены", "Reports not loaded"))
        #expect(unloaded?.live == true)
        #expect(!items.contains { $0.id == plain.id })

        // The payload never carries report bodies, previews or filesystem paths.
        let payload = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
        #expect(payload.contains("\"brief\""))
        #expect(!payload.contains("private"))
        #expect(!payload.contains("/tmp/"))
    }

    @Test func briefKeepsMissingAndInvalidTimesUnknown() throws {
        let project = project("Times")
        let long = String(repeating: "Я", count: 100)
        let jobs = try decodeJobs(#"""
        [
         {"id":"running","profile":"codex","status":"running","started":0,"title":"Line\nBreak\tTitle"},
         {"id":"future","profile":"pi","status":"done","started":100,"finished":9000,"title":"Future"},
         {"id":"bad","profile":"pi","status":"mystery","started":100,"finished":-5,"title":"Odd"},
         {"id":"unnamed","profile":"pi","status":"idle","started":200,"repliedAt":300,"title":"   "}
        ]
        """#)
        var data = snapshot()
        data.append(project, jobs: jobs, replies: [], unread: false, works: [], seen: [], now: 500)
        data.finish()
        let items = data.brief.items

        // Control characters are stripped, long titles are bounded, and an
        // empty title falls back to the profile label.
        let running = items.first { $0.job == "running" }
        #expect(running?.task == "LineBreakTitle")
        #expect(running?.time == nil)
        #expect(running?.live == true)
        #expect(items.first { $0.job == "unnamed" }?.task == jobs[3].profileTitle)

        // Finished times in the future are not trusted; the job stays unknown.
        let future = items.first { $0.job == "future" }
        #expect(future?.group == .unknown)
        #expect(future?.state == L("Готово · время неизвестно", "Done · time unknown"))
        #expect(future?.time == nil)
        #expect(!items.contains { $0.group == .done })

        let odd = items.first { $0.job == "bad" }
        #expect(odd?.group == .unknown)
        #expect(odd?.time == nil)
        #expect(odd?.state == L("Неизвестный статус", "Unknown state"))

        let longJob = try decodeJobs(#"""
        [{"id":"long","profile":"pi","status":"done","started":10,"finished":400,"title":"\#(long)"}]
        """#)
        var bounded = snapshot()
        bounded.append(project, jobs: longJob, replies: [], unread: false, works: [], seen: [], now: 500)
        #expect(bounded.brief.items.first?.task?.count == 84)
    }

    @Test func briefKeepsRequestsOnClosedJobsForThePeriodFilterOnly() throws {
        let project = project("Closed")
        let jobs = try decodeJobs(#"""
        [
         {"id":"closed","profile":"pi","status":"done","started":100,"finished":430,"messageAt":420,
          "title":"Finished after message"},
         {"id":"open","profile":"codex","status":"idle","started":100,"repliedAt":200,
          "messageAt":150,"title":"Waiting"}
        ]
        """#)
        var data = snapshot()
        data.append(project, jobs: jobs, replies: [], unread: false, works: [], seen: [], now: 500)
        data.finish()
        let needs = data.brief.items.filter { $0.group == .needs }
        let closed = needs.first { $0.job == "closed" }
        #expect(closed?.time == 420)
        #expect(closed?.live == false)
        #expect(closed?.context == nil)
        let open = needs.first { $0.job == "open" }
        #expect(open?.time == 150)
        #expect(open?.live == true)
        #expect(open?.context == L("Ответил · сеанс открыт", "Replied · session open"))
        // A completed job is still listed as completed; the request is its own fact.
        #expect(data.brief.items.contains { $0.group == .done && $0.job == "closed" && $0.time == 430 })
    }

    @Test func briefItemsRoundTripWithExistingNavigationFields() throws {
        let project = project("Encode")
        let jobs = try decodeJobs(#"""
        [{"id":"m1","profile":"codex","status":"running","started":100,"title":"Fix login","messageAt":480}]
        """#)
        var data = snapshot()
        data.append(project, jobs: jobs, replies: [], unread: false, works: [], seen: [], now: 500)
        data.finish()
        let encoded = try JSONEncoder().encode(data)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let brief = try #require(object["brief"] as? [String: Any])
        let rows = try #require(brief["items"] as? [[String: Any]])
        let first = try #require(rows.first)
        #expect(first["group"] as? String == "needs")
        #expect(first["id"] as? String == project.id.uuidString)
        #expect(first["job"] as? String == "m1")
        #expect(first["action"] as? String == "messages")
        #expect(first["icon"] as? String == "team")
        #expect(first["time"] as? Double == 480)
        #expect(first["live"] as? Bool == true)
        #expect(first["rank"] == nil && first["order"] == nil)
        #expect(Set(first.keys).isSubset(of: ["group", "id", "job", "action", "icon", "task",
                                             "state", "context", "time", "live"]))
    }

    @Test func onlyCurrentSnapshotsContributeTasks() throws {
        let remote = station()
        let cached = try decodeJobs(#"[{"id":"job","profile":"pi","status":"running","started":450,"title":"Cached work"}]"#)
        let stamp = Date(timeIntervalSince1970:470)
        func render(_ state: ReportAvailability, _ jobs: [TeamReport]) -> OverviewData {
            var data = snapshot()
            data.append(remote,jobs:jobs,replies:[],unread:false,works:[],seen:[],now:500,availability:state)
            return data
        }

        let loading = render(.init(phase:.loading), [])
        #expect(loading.projects.first?.reportPhase == .loading)
        #expect(loading.brief.items.first?.group == .unknown)
        let offline = render(.init(phase:.disconnected,lastSnapshot:stamp), cached)
        #expect(offline.activity.isEmpty)
        #expect(offline.brief.items.count == 1)
        #expect(offline.brief.items.first?.action == "reconnect")
        #expect(offline.brief.items.first?.state.contains(stamp.formatted(date:.numeric,time:.shortened)) == true)
        #expect(render(.init(phase:.loading,lastSnapshot:stamp),cached).activity.isEmpty)
        #expect(render(.init(phase:.current,lastSnapshot:stamp),cached).brief.items.first?.group == .ongoing)
        let empty = render(.init(phase:.current,lastSnapshot:stamp), [])
        #expect(empty.projects.first?.status == L("Заданий пока нет","No tasks yet"))
        #expect(empty.brief.items.isEmpty)
    }

    @Test func blockersKeepReportAndOnlyLinkToAvailableRequests() throws {
        let jobs = try decodeJobs(#"""
        [
         {"id":"a","profile":"pi","status":"idle","blocker":"limit","resourceAt":480,"messageAt":450},
         {"id":"b","profile":"pi","status":"idle","blocker":"other","helpAt":460,"resourceAt":9000},
         {"id":"c","profile":"pi","status":"idle","blocker":"access"}
        ]
        """#)
        var data = snapshot()
        data.append(project("Requests"),jobs:jobs,replies:[],unread:false,works:[],seen:[],now:500)
        let reports = data.brief.items.filter { $0.action == "reports" }
        #expect(reports.count == 3)
        #expect(reports.compactMap(\.request) == ["resources","messages"])
        let remote = station()
        data.append(remote,jobs:jobs,replies:[],unread:false,works:[],seen:[],now:500)
        #expect(!data.brief.items.contains { $0.id == remote.id && $0.request != nil })
    }

    private func order(_ group: OverviewBrief.Group) -> Int {
        switch group {
        case .needs: return 0
        case .stopped: return 1
        case .ongoing: return 2
        case .done: return 3
        case .unknown: return 4
        }
    }
}
