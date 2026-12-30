import Foundation
import Testing
import WorkspaceKit
@testable import Desktop

private func worker(_ n: Int, _ status: String = "idle") throws -> TeamReport {
    let id = String(format:"%024x",n)
    let uuid = "a16e0000-0000-0000-0000-" + id.suffix(12)
    let json = """
    {"id":"\(id)","terminal":"\(uuid)","interactive":true,"profile":"pi","status":"\(status)","started":\(n)}
    """
    return try JSONDecoder().decode(TeamReport.self,from:Data(json.utf8))
}
private func mixedProject(_ count: Int) -> Project {
    let sessions = (0..<count).map { Session(String($0),agent:.codex) }
    var p = Project(URL(fileURLWithPath:"/tmp/preview-20"),color:0,sessions:sessions)
    p.team = ProjectTeam(leader:sessions[0].id,profiles:[.pi],isolated:false)
    return p
}

@Test func mixedDeskReorderHideRestoreAndReleasePreservesOwnership() throws {
    let p = mixedProject(3), id = p.id
    var ws = Workspace()
    _ = ws.include(p)
    let lead = p.sessions[0].id
    ws.pin(lead)
    let jobs = try [id:[worker(1),worker(2),worker(3,"done")]]
    let a = try #require(jobs[id]?[0].workerID)
    let b = try #require(jobs[id]?[1].workerID)
    var desk = try #require(DeskLayout(workspace:ws,at:.project(id),jobs:jobs))
    #expect(desk.workers == [a:id,b:id])
    let ok = desk.edit {
        $0.move(b,before:lead)
        $0.hide(a)
        $0.resize(.column(1),point:CGPoint(x:512,y:0),size:CGSize(width:1250,height:810))
        $0.expand(b)
    }
    #expect(ok && desk.board.zoom == b && desk.board.order.first == b)
    #expect(desk.board.hidden == [a])
    let suite = "preview-layout-" + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName:suite))
    defer { prefs.removePersistentDomain(forName:suite) }
    var store = try DeskLayouts.read(prefs,examples:false)
    #expect(store.items.isEmpty)
    let key = try store.save(desk,name:" Рабочая ")
    #expect(throws: DeskLayouts.Issue.duplicate) { try store.save(desk,name:"рабочая") }
    try store.write(prefs,examples:false)
    let restored = try #require(DeskLayouts.read(prefs,examples:false).items.first)
    #expect(restored.id == key && restored.name == "Рабочая")
    #expect(DeskLayout(workspace:ws,at:.project(id),jobs:jobs,restoring:restored.layout) == desk)
    let later = try [id:[worker(2,"done"),worker(4)]]
    let updated = try #require(DeskLayout(workspace:ws,at:.project(id),jobs:later,restoring:restored.layout))
    #expect(updated.valid && updated.board.zoom == nil && updated.board.order.count == 4)
    #expect(!updated.board.order.contains(a) && !updated.board.order.contains(b))
    #expect(DeskLayout(workspace:ws,at:.personal,jobs:jobs,restoring:desk) == nil)
    #expect(DeskLayout(workspace:ws,at:.personal,jobs:jobs)?.board.order == [lead,a,b])
    #expect(ws.valid && ws.pins == [lead] && ws.project(id)?.sessions.count == 3)
    ws.unpin(lead)
    let single = try #require(DeskLayout(workspace:ws,at:.personal,jobs:jobs,pinnedWorkers:[b]))
    #expect(single.board.order == [b] && ws.personal.order.isEmpty)
    #expect(DeskLayout(workspace:ws,at:.personal,jobs:jobs,restoring:single) == single)
    #expect(DeskLayout(workspace:ws,at:.personal,jobs:[:],restoring:single)?.board.order == [])
    store.remove(key)
    #expect(store.items.isEmpty)
}

@Test func fullDeskRetainsOverflowAndNeverCreatesGhostSessions() throws {
    let p = mixedProject(20)
    var ws = Workspace()
    _ = ws.include(p)
    let jobs = try (1...10).map { try worker($0) }
    var desk = try #require(DeskLayout(workspace:ws,at:.project(p.id),jobs:[p.id:jobs]))
    #expect(desk.overflow.count == 10)
    let workerID = try #require(jobs.first?.workerID)
    desk.reveal(workerID)
    #expect(desk.board.focus == workerID && desk.valid && desk.overflow.count == 10)
    #expect(!desk.edit { $0.remove(workerID) })
    let empty = try #require(DeskLayout(workspace:ws,at:.project(p.id),jobs:[:],restoring:desk))
    #expect(empty.board.order == p.board.order && empty.overflow.isEmpty)
    #expect(ws.valid && ws.session(workerID) == nil)
}

@Test func workspaceRepairsCorruptionAndRejectsInvalidCheckpoint() throws {
    let suite = "preview-recovery-" + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName:suite))
    defer { prefs.removePersistentDomain(forName:suite) }
    let journal = WorkspaceJournal(prefs:prefs,key:"Folders.v1")
    var ws = Workspace()
    let project = mixedProject(2)
    _ = ws.include(project)
    try journal.save(ws)
    let id = project.sessions[1].id
    ws.pin(id)
    try journal.save(ws)
    let broken = Data([9,8,7])
    prefs.set(broken,forKey:"Folders.v1")
    let repaired = try #require(journal.restore())
    #expect(repaired.pins == [id] && repaired.projects.first?.id == project.id)
    #expect(prefs.dictionaryRepresentation().contains { $0.key.hasPrefix("Folders.v1.unreadable.") && $0.value as? Data == broken })
    ws.edit(.project(project.id)) { $0.add(UUID()) }
    #expect(throws: (any Error).self) { try journal.save(ws) }
    #expect(journal.restore()?.pins == [id])
    #expect(WorkspaceJournal(prefs:prefs,key:"Examples.v1").restore() == nil)
}

@Test func timedWorkerMetersAndPartialCostsStaySeparateAcrossDaysAndProjects() throws {
    let lead = UUID()
    let data = """
    {"id":"job","interactive":true,"profile":"pi","status":"done","started":1,"finished":176000,"leader":"\(lead)",
     "usage":{"input":120,"cached":70,"output":7},"costUSD":0.01,"samples":[
      {"time":86401,"model":"v1","usage":{"input":80,"cached":50,"output":5},"costUSD":0.01},
      {"time":172801,"model":"v2","usage":{"input":40,"cached":20,"output":2}}]}
    """
    let job = try JSONDecoder().decode(TeamReport.self,from:Data(data.utf8))
    let p = mixedProject(1)
    let other = Project(URL(fileURLWithPath:"/other/preview-20"),color:1)
    let snap = UsageReader(env:[:],projects:[p,other],reports:[:],remote:[p.id:[job,job],other.id:[try worker(2)]]).snapshot()
    var utc = Calendar(identifier:.gregorian)
    utc.timeZone = TimeZone(secondsFromGMT:0)!
    let series = snap.daily(days:4,through:Date(timeIntervalSince1970:260000),calendar:utc)
    #expect(series.map { $0.1.input } == [0,80,40,0])
    #expect(snap.grouped(by:.project).count == 2)
    #expect(snap.grouped(by:.team)[UsageKey(p.title,lead)]?.input == 120)
    #expect(snap.grouped(by:.model)[UsageKey("v2")]?.cached == 20)
    let totals = UsageTotals(snap.rows)
    #expect(totals.output == 7 && totals.cacheShare == 70.0 / 120.0)
    #expect(totals.knownCost == 0.01 && totals.missingPrices == 2)
    #expect(UsageTotals([]).knownCost == nil)
}

@Test func quotaExpiryAndLocalCalendarBoundaries() throws {
    func reading(_ percent: Double,_ date: Double) -> [QuotaReading] {
        QuotaReading.read(["primary":["used_percent":percent,"resets_at":100.0],
                           "secondary":["used_percent":120.0]],time:Date(timeIntervalSince1970:date))
    }
    let snapshot = UsageSnapshot(limits:reading(33,20)+reading(22,10))
    #expect(snapshot.quotas(at:Date(timeIntervalSince1970:30)).first?.remainingPercent == 67)
    #expect(snapshot.quotas(at:Date(timeIntervalSince1970:100)).isEmpty)
    var cal = Calendar(identifier:.gregorian)
    cal.timeZone = try #require(TimeZone(identifier:"America/Los_Angeles"))
    let end = try #require(cal.date(from:DateComponents(year:2026,month:3,day:9,hour:8)))
    let days = snapshot.daily(days:3,through:end,calendar:cal)
    #expect(days[2].0.timeIntervalSince(days[1].0) == 23*3600)
}
