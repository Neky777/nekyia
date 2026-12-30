import Foundation
import SQLite3
import Testing
@testable import Desktop

struct SwarmWorkerTests {
    let first = "000000000000000000000001"
    let second = "000000000000000000000002"

    func job(_ id: String, status: String = "running", terminal: String? = nil) throws -> TeamReport {
        let uuid = "a16e0000-0000-0000-0000-" + (terminal ?? id).suffix(12)
        let row: [String: Any] = ["id": id, "terminal": uuid, "interactive": true,
                                  "profile": "opencode", "status": status, "started": 100]
        return try JSONDecoder().decode(TeamReport.self, from: JSONSerialization.data(withJSONObject: row))
    }

    func snapshot(status: String = "running", member: String = "running", live: Bool = true) throws -> SwarmSnapshot {
        let events: [[String: Any]] = [
            ["kind":"peer", "member":second, "seq":1, "round":1, "author":"2", "text":"Previous round"],
            ["kind":"peer", "member":first, "seq":2, "round":2, "author":"1", "text":"Update"],
            ["kind":"user", "to":first, "seq":3, "round":2, "author":"User", "text":"Reply"]
        ]
        return try SwarmSnapshot(["id":"run", "status":status, "chat":true, "live":live,
            "round":2, "eventSeq":3, "events":events, "members":[
                ["id":first, "name":"Jack", "profile":"opencode", "status":member],
                ["id":second, "name":"Grace", "profile":"opencode", "status":member, "report":member == "idle" ? "Complete" : ""]
            ]])
    }

    @Test func toolCountsStayWithTheOpenCodeSessionAndDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let db = dir.appendingPathComponent("test.sqlite").path
        let root = dir.path
        let target = try #require(SwarmToolCounts.Target(try job(first), root:root, reports:dir))
        let other = try #require(SwarmToolCounts.Target(try job(first), root:"/elsewhere", reports:dir))
        #expect(SwarmToolCounts.read([target], db:db).isEmpty)
        var handle: OpaquePointer?
        try #require(sqlite3_open(db,&handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        let sql = """
            CREATE TABLE session_v2(id TEXT, directory TEXT);
            CREATE TABLE session_part(session_id TEXT, type TEXT);
            INSERT INTO session_v2 VALUES ('\(target.session)','\(root)');
            INSERT INTO session_part VALUES ('\(target.session)','tool'), ('\(target.session)','text'), ('other','tool');
            """
        try #require(sqlite3_exec(handle,sql,nil,nil,nil) == SQLITE_OK)
        #expect(SwarmToolCounts.read([target],db:db) == [first:1])
        #expect(SwarmToolCounts.read([other],db:db).isEmpty)
        #expect(SwarmToolCounts.read([target, target],db:db).isEmpty)
    }

    @Test func onlyCurrentInteractiveWorkersMatch() throws {
        let run = try snapshot()
        let jack = try job(first)
        let grace = try job(second)
        #expect(run.liveMember(jack, run: "run")?.name == "Jack")
        #expect(run.liveMember(grace, run: "run")?.name == "Grace")
        #expect(run.liveMember(jack, run: "old") == nil)
        let closed = try job(first, status: "done")
        let wrongTerminal = try job(first, terminal: second)
        let finished = try snapshot(status: "done")
        let departed = try snapshot(member: "failed")
        let offline = try snapshot(live: false)
        #expect(run.liveMember(closed, run: "run") == nil)
        #expect(run.liveMember(wrongTerminal, run: "run") == nil)
        #expect(finished.liveMember(jack, run: "run") == nil)
        #expect(departed.liveMember(jack, run: "run") == nil)
        #expect(offline.liveMember(jack, run: "run") == nil)
    }

    @Test func activityUsesOnlyThisPeersCurrentRoundPostsAndJobTime() throws {
        let run = try snapshot()
        let jack = try job(first)
        let grace = try job(second)
        let posted = run.workerActivity(run.members[0], job: jack, now: 165)
        #expect(posted == L("Чат #2", "Chat #2") + "  ·  1:05")
        let noPost = run.workerActivity(run.members[1], job: grace, now: 99)
        #expect(noPost == L("Раунд 2", "Round 2"))
        let replied = try job(first, status: "idle")
        #expect(run.workerActivity(run.members[0], job: replied, now: 165) == L("Ответил", "Replied"))
        let reported = try snapshot(member: "idle")
        #expect(reported.workerActivity(reported.members[1], job: grace, now: 165) == L("Отчёт получен", "Reported"))
    }
}
