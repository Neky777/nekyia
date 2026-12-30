import Foundation
import Testing
@testable import Desktop

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
    utc.date(from: DateComponents(year:year,month:month,day:day,hour:hour))!
}

private func makeEntry(_ date: Date, device: String = "Этот Mac", project: String = "Alpha",
                   projectID: UUID? = nil, agent: AgentKind = .codex, model: String? = "m1",
                   worker: Bool = false, leaderID: UUID? = nil,
                   input: Int? = 10, cached: Int? = 2, output: Int? = 3,
                   price: Double? = nil) -> UsageEntry {
    UsageEntry(date:date,device:device,project:project,agent:agent,model:model,worker:worker,
        meter:Meter(input,cached,output,price),projectID:projectID,leaderID:leaderID)
}

private func makeJob(_ id: String, profile: AgentKind = .pi, status: String = "running",
                 started: TimeInterval = 1, usage: (Int,Int,Int)? = nil,
                 leader: String? = nil, extra: [String:Any] = [:]) throws -> TeamReport {
    var row: [String:Any] = ["id":id,"profile":profile.rawValue,"started":started,"status":status]
    if let usage { row["usage"] = ["input":usage.0,"cached":usage.1,"output":usage.2] }
    if let leader { row["leader"] = leader }
    for (key,value) in extra { row[key] = value }
    return try JSONDecoder().decode(TeamReport.self,from:JSONSerialization.data(withJSONObject:row))
}

@Test func filtersSeparatePeriodProjectDeviceAgentAndRole() throws {
    let first = Project(URL(fileURLWithPath:"/tmp/usage-alpha",isDirectory:true),color:0,
                        sessions:[Session("Lead",agent:.codex)])
    let remote = RemoteTarget(host:"lab",architecture:"aarch64",agents:[.zsh,.pi,.claude])
    let second = Project(URL(fileURLWithPath:"/srv/usage-beta",isDirectory:true),color:1,
                         sessions:[Session("Shell",agent:.zsh)],remote:remote)
    let now = utcDate(2026,1,10,12)
    let leader = UUID()
    let rows = [
        makeEntry(utcDate(2026,1,10,10),project:first.title,projectID:first.id,agent:.codex,input:10,cached:4,output:2,price:0.20),
        makeEntry(utcDate(2026,1,8,9),project:first.title,projectID:first.id,agent:AgentKind.pi,worker:true,leaderID:leader,input:20,cached:5,output:3,price:0.10),
        makeEntry(utcDate(2025,12,21,9),device:"lab",project:second.title,projectID:second.id,agent:.claude,worker:false,leaderID:leader,input:30,cached:6,output:4,price:0.30),
        makeEntry(utcDate(2025,12,1,9),device:"lab",project:second.title,projectID:second.id,agent:.codex,input:40,cached:7,output:5)
    ]
    let snapshot = UsageSnapshot(rows:rows)

    let today = UsageReport(snapshot:snapshot,projects:[first,second],filter:UsageFilter(period:.today),now:now,calendar:utc)
    #expect(today.rows.count == 1 && today.totals.input == 10 && today.totals.output == 2)
    #expect(today.coverage.records == 1 && today.coverage.measured == 1)

    let week = UsageReport(snapshot:snapshot,projects:[first,second],filter:UsageFilter(period:.week),now:now,calendar:utc)
    #expect(week.rows.count == 2)
    #expect(week.totals.input == 30 && week.totals.cached == 9 && week.totals.output == 5)
    #expect(week.totals.count == 2 && week.totals.measured == 2 && week.totals.priced == 2)
    #expect(week.totals.knownCost != nil && abs((week.totals.knownCost ?? 0) - 0.30) < 0.000001)

    let month = UsageReport(snapshot:snapshot,projects:[first,second],filter:UsageFilter(period:.month),now:now,calendar:utc)
    #expect(month.rows.count == 3)
    let all = UsageReport(snapshot:snapshot,projects:[first,second],filter:UsageFilter(period:.all),now:now,calendar:utc)
    #expect(all.rows.count == 4)

    let byProject = UsageReport(snapshot:snapshot,projects:[first,second],
                                filter:UsageFilter(period:.all,projectID:second.id),now:now,calendar:utc)
    #expect(byProject.rows.count == 2 && byProject.rows.allSatisfy { $0.projectID == second.id })
    #expect(byProject.filtered.loads.isEmpty)

    let byDevice = UsageReport(snapshot:snapshot,projects:[first,second],
                               filter:UsageFilter(period:.all,device:"lab"),now:now,calendar:utc)
    #expect(byDevice.rows.count == 2 && byDevice.rows.allSatisfy { $0.device == "lab" })

    let byAgent = UsageReport(snapshot:snapshot,projects:[first,second],
                              filter:UsageFilter(period:.all,agent:AgentKind.pi),now:now,calendar:utc)
    #expect(byAgent.rows.count == 1 && byAgent.rows.first?.agent == AgentKind.pi)

    let workers = UsageReport(snapshot:snapshot,projects:[first,second],
                              filter:UsageFilter(period:.all,role:.worker),now:now,calendar:utc)
    #expect(workers.rows.count == 1 && workers.rows.allSatisfy { $0.worker } && workers.rows.first?.agent == AgentKind.pi)

    let orchestrators = UsageReport(snapshot:snapshot,projects:[first,second],
                                    filter:UsageFilter(period:.all,role:.orchestrator),now:now,calendar:utc)
    #expect(orchestrators.rows.count == 1 && orchestrators.rows.first?.agent == AgentKind.claude)
    let solo = UsageReport(snapshot:snapshot,projects:[first,second],
                           filter:UsageFilter(period:.all,role:.solo),now:now,calendar:utc)
    #expect(solo.rows.count == 2 && solo.rows.allSatisfy { !$0.worker && $0.leaderID == nil })

    let agents = all.grouped(by:.agent)
    #expect(agents[UsageKey(AgentKind.codex.rawValue)]?.input == 50)
    #expect(agents[UsageKey(AgentKind.pi.rawValue)]?.unmeasured == 0)
    let projects = all.grouped(by:.project)
    #expect(projects[UsageKey(first.title,first.id)]?.count == 2)
}

@Test func costCoverageDistinguishesUnknownPartialAndComplete() throws {
    let rows = [
        makeEntry(utcDate(2026,1,10),input:10,cached:2,output:3,price:0.25),
        makeEntry(utcDate(2026,1,10),input:20,cached:4,output:5,price:nil),
        UsageEntry(date:utcDate(2026,1,10),device:"Этот Mac",project:"Alpha",agent:.codex,
                   model:nil,worker:false,meter:nil,projectID:nil,leaderID:nil)
    ]
    let totals = UsageTotals(rows)
    #expect(totals.count == 3 && totals.measured == 2 && totals.priced == 1)
    #expect(totals.unmeasured == 1 && totals.unpriced == 1 && totals.missingPrices == 2)
    #expect(totals.costState == .partial)
    #expect(totals.knownCost != nil && abs((totals.knownCost ?? 0) - 0.25) < 0.000001)
    let fields = totals.fields
    #expect(fields[0] == "30" && fields[1] == "6" && fields[2] == "8")
    #expect(fields[3].hasSuffix("*"))
    #expect(totals.coverageFields[0].hasSuffix("*") && totals.coverageFields[2].hasSuffix("*"))

    let unknown = UsageTotals([makeEntry(utcDate(2026,1,10),price:nil)])
    #expect(unknown.costState == .unknown && unknown.knownCost == nil && unknown.fields[3] == "—")
    #expect(unknown.coverageFields[0] == "10" && unknown.coverageFields[3] == "—")

    let complete = UsageTotals([makeEntry(utcDate(2026,1,10),price:0.4)])
    #expect(complete.costState == .complete && complete.knownCost == 0.4)
    #expect(!complete.fields[3].hasSuffix("*"))

    let empty = UsageTotals([])
    #expect(empty.costState == .none && empty.fields == ["—","—","—","—"])
    #expect(empty.coverageFields == ["—","—","—","—"])
}

@Test func coverageTracksSessionsAndUnavailableHostsPerFilter() throws {
    let localLead = Session("Lead",agent:.codex)
    let localPi = Session("Pi",agent:AgentKind.pi)
    let remoteTarget = RemoteTarget(host:"lab",architecture:"aarch64",agents:[.zsh,.claude])
    let remoteLead = Session("Claude",agent:.claude)
    let local = Project(URL(fileURLWithPath:"/tmp/usage-local",isDirectory:true),color:0,sessions:[localLead,localPi,Session("Shell",agent:.zsh)])
    let remote = Project(URL(fileURLWithPath:"/srv/usage-remote",isDirectory:true),color:1,sessions:[remoteLead],remote:remoteTarget)
    var snapshot = UsageSnapshot(rows:[makeEntry(utcDate(2026,1,10),projectID:local.id)])
    snapshot.sessions = [localLead.id:.measured, localPi.id:.missing, remoteLead.id:.remoteSession]
    snapshot.unavailableHosts = ["lab","other"]
    let filter = UsageFilter(period:.all,projectID:local.id)
    let coverage = snapshot.coverage(of:snapshot.rows,projects:[local,remote],filter:filter)
    #expect(coverage.records == 1 && coverage.measured == 1)
    #expect(coverage.sessionMeasured == 1 && coverage.sessionMissing == 1)
    #expect(coverage.sessionRemote == 0 && coverage.sessions == 2)
    #expect(coverage.unavailableHosts.isEmpty)

    let remoteCoverage = snapshot.coverage(of:[],projects:[local,remote],filter:UsageFilter(period:.all,device:"lab"))
    #expect(remoteCoverage.sessionRemote == 1 && remoteCoverage.sessionMeasured == 0)
    #expect(remoteCoverage.unavailableHosts == ["lab"])
    let noRows = snapshot.coverage(of:[],projects:[local,remote],filter:UsageFilter(period:.all))
    #expect(noRows.sessionMeasured == 1 && noRows.sessionMissing == 1 && noRows.sessionRemote == 1)
    let unknown = UsageCoverage(records:0,measured:0,priced:0,sessionMeasured:0,sessionMissing:0,
                                sessionRemote:0,sessionUnsupported:0,unavailableHosts:[])
    #expect(unknown.costState == .none)
}

@Test func dailyActivitySkipsDaysWithoutCountersButKeepsRealZeroDays() throws {
    let now = utcDate(2026,1,10,12)
    let rows = [
        makeEntry(utcDate(2026,1,10,9),input:10,cached:2,output:3,price:0.2),
        makeEntry(utcDate(2026,1,9,9),input:nil,cached:nil,output:nil,price:nil),
        makeEntry(utcDate(2026,1,8,9),input:5,cached:1,output:2,price:nil),
        makeEntry(utcDate(2026,1,7,9),input:0,cached:0,output:0,price:nil)
    ]
    let snapshot = UsageSnapshot(rows:rows)
    let report = UsageReport(snapshot:snapshot,filter:UsageFilter(period:.week),now:now,calendar:utc)
    #expect(report.activities.map(\.date) == [utcDate(2026,1,7),utcDate(2026,1,8),utcDate(2026,1,10)])
    let byDay = Dictionary(uniqueKeysWithValues:report.activities.map { ($0.date,$0.totals) })
    #expect(byDay[utcDate(2026,1,10)]?.input == 10 && byDay[utcDate(2026,1,10)]?.output == 3)
    #expect(byDay[utcDate(2026,1,8)]?.input == 5 && byDay[utcDate(2026,1,8)]?.priced == 0)
    #expect(byDay[utcDate(2026,1,7)]?.measured == 1 && byDay[utcDate(2026,1,7)]?.input == 0)
    #expect(byDay[utcDate(2026,1,9)] == nil)
    #expect(report.activities.first?.totalTokens == 0)
    #expect(report.activities.last?.totalTokens == 13)

    let series = snapshot.daily(days:4,through:now,calendar:utc)
    #expect(series.count == 4 && series.map { $0.1.measured } == [1,1,0,1])
    #expect(series[2].1.fields == ["—","—","—","—"])
}

@Test func snapshotDeduplicatesJobsAndReportsRealAgentLoad() throws {
    let lead = Session("Lead",agent:.codex)
    var project = Project(URL(fileURLWithPath:"/tmp/team-usage",isDirectory:true),color:0,
                          sessions:[lead,Session("Pi",agent:AgentKind.pi)])
    project.team = ProjectTeam(leader:lead.id,roster:TeamRoster(slots:[TeamSlot(kind:.pi,quantity:3)],sharedLimit:nil),isolated:false)
    let running = try makeJob("000000000000000000000001",status:"running",usage:(10,4,2))
    let idle = try makeJob("000000000000000000000002",status:"idle",usage:(5,1,1))
    let done = try makeJob("000000000000000000000003",status:"done",usage:(7,7,7))
    let reader = UsageReader(env:[:],projects:[project],reports:[:],remote:[project.id:[running,running,idle,done]])
    let snapshot = reader.snapshot()
    let totals = UsageTotals(snapshot.rows)
    #expect(snapshot.rows.count == 3 && snapshot.rows.filter(\.worker).count == 3)
    #expect(totals.input == 22 && totals.cached == 12 && totals.output == 10)
    let load = try #require(snapshot.loads.first)
    #expect(snapshot.loads.count == 1)
    #expect(load.projectID == project.id && load.device == "Этот Mac")
    #expect(load.running == 1 && load.idle == 1 && load.active == 2)
    #expect(load.capacity == 3 && load.free == 1)
    #expect(load.agents == [UsageAgentLoad(agent:AgentKind.pi,running:1,idle:1)])

    let remoteTarget = RemoteTarget(host:"lab",architecture:"aarch64",agents:[.zsh,.pi])
    let remoteProject = Project(URL(fileURLWithPath:"/srv/usage",isDirectory:true),color:1,
                                sessions:[Session("Shell",agent:.zsh)],remote:remoteTarget)
    let remoteJob = try makeJob("000000000000000000000004",status:"running",usage:(1,0,1))
    let remoteSnapshot = UsageReader(env:[:],projects:[remoteProject],reports:[:],remote:[remoteProject.id:[remoteJob]]).snapshot()
    let remoteLoad = try #require(remoteSnapshot.loads.first)
    #expect(remoteLoad.device == "lab" && remoteLoad.projectTitle.contains("lab"))
    #expect(remoteLoad.running == 1 && remoteLoad.idle == 0)
    #expect(remoteLoad.capacity == nil && remoteLoad.free == nil)

    let filtered = UsageReport(snapshot:snapshot,projects:[project],
                               filter:UsageFilter(period:.all,projectID:project.id,agent:AgentKind.pi),now:utcDate(2026,1,10),calendar:utc)
    #expect(filtered.loads.first?.capacity == 3 && filtered.loads.first?.running == 1)
    let worker = UsageReport(snapshot:snapshot,projects:[project],
                             filter:UsageFilter(period:.all,role:.worker),now:utcDate(2026,1,10),calendar:utc)
    #expect(worker.loads.first?.capacity == 3)
    let solo = UsageReport(snapshot:snapshot,projects:[project],
                           filter:UsageFilter(period:.all,role:.solo),now:utcDate(2026,1,10),calendar:utc)
    #expect(solo.loads.isEmpty)
}

@Test func localIncludingRemoteHistoryStaysOfflineAndPreservesTotals() throws {
    let project = Project(URL(fileURLWithPath:"/tmp/usage-offline",isDirectory:true),color:0)
    let row = try makeJob("000000000000000000000005",status:"done",usage:(4,1,2))
    let reader = UsageReader(env:[:],projects:[project],reports:[:],remote:[project.id:[row]])
    let plain = reader.snapshot()
    let history = reader.includingRemoteHistory()
    #expect(history.unavailableHosts.isEmpty)
    #expect(UsageTotals(history.rows).input == UsageTotals(plain.rows).input)
    #expect(history.rows.count == plain.rows.count)
    #expect(history.loads == plain.loads)
}

@Test func quotasAppearOnlyWhenRelevantAndActive() throws {
    let observed = utcDate(2026,1,10,10)
    let now = utcDate(2026,1,10,12)
    let quota = QuotaReading(limit:"codex",period:"primary",windowMinutes:300,
                             usedPercent:31.5,observed:observed,resets:utcDate(2026,1,10,15))
    let expired = QuotaReading(limit:"codex",period:"secondary",windowMinutes:10080,
                               usedPercent:50,observed:observed,resets:utcDate(2026,1,10,11))
    let snapshot = UsageSnapshot(rows:[makeEntry(observed,projectID:UUID())],limits:[quota,expired])
    let all = UsageReport(snapshot:snapshot,filter:UsageFilter(period:.all),now:now,calendar:utc)
    #expect(all.quotas.count == 1 && all.quotas.first?.period == "primary")
    #expect(all.quotas.first?.remainingPercent == 68.5)
    let pi = UsageReport(snapshot:snapshot,filter:UsageFilter(period:.all,agent:AgentKind.pi),now:now,calendar:utc)
    #expect(pi.quotas.isEmpty)
    let remote = UsageReport(snapshot:snapshot,filter:UsageFilter(period:.all,device:"lab"),now:now,calendar:utc)
    #expect(remote.quotas.isEmpty)
    let codexLocal = UsageReport(snapshot:snapshot,filter:UsageFilter(period:.all,agent:.codex),now:now,calendar:utc)
    #expect(codexLocal.quotas.count == 1)
}

@Test func taskTextsNeverEnterUsageSnapshotOrReport() throws {
    let project = Project(URL(fileURLWithPath:"/tmp/usage-privacy",isDirectory:true),color:0)
    let secretTitle = "SECRET_TASK_TITLE"
    let secretReport = "SECRET_REPORT_BODY"
    let secretPreview = "SECRET_PREVIEW_OUTPUT"
    let row = try makeJob("000000000000000000000006",profile:.pi,status:"running",usage:(8,2,3),
                      extra:["title":secretTitle,"report":secretReport,"preview":secretPreview,
                             "steps":["started","command"],"branch":"secret-branch"])
    let snapshot = UsageReader(env:[:],projects:[project],reports:[:],remote:[project.id:[row]]).snapshot()
    let report = UsageReport(snapshot:snapshot,projects:[project],filter:UsageFilter(period:.all),
                             now:utcDate(2026,1,10),calendar:utc)
    let serialized = String(describing:snapshot) + String(describing:report) + String(describing:report.coverage)
    #expect(!serialized.contains(secretTitle))
    #expect(!serialized.contains(secretReport))
    #expect(!serialized.contains(secretPreview))
    #expect(!serialized.contains("secret-branch"))
    #expect(report.totals.input == 8 && report.loads.first?.running == 1)
}

@Test func usagePeriodIncludesLocalMidnightAcrossSpringDST() throws {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = try #require(TimeZone(identifier:"America/Los_Angeles"))
    // March 7 midnight is 08:00 UTC. The switch to PDT takes place on March 8.
    let start = utcDate(2026,3,7,8)
    let now = utcDate(2026,3,13,12)
    let rows = [makeEntry(start.addingTimeInterval(-1)),makeEntry(start),makeEntry(now),
                makeEntry(now.addingTimeInterval(1)),makeEntry(now,agent:.pi)]
    let all = UsageSnapshot(rows:rows)
    let week = UsageFilter(period:.week,agent:.codex)
    #expect(all.filtered(week,now:now,calendar:calendar).rows.map(\.date) == [start, now])
    for period in UsagePeriod.allCases {
        let filter = UsageFilter(period:period,agent:.codex)
        let single = rows.filter { filter.includes($0,now:now,calendar:calendar) }
        #expect(all.filtered(filter,now:now,calendar:calendar).rows.map(\.date) == single.map(\.date))
    }
    #expect(all.filtered(UsageFilter(period:.all),now:now,calendar:calendar).rows.count == rows.count)
}
