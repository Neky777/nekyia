import Foundation
import Testing
@testable import Desktop

private let stationLink = StationLink(target:"dev@work",project:"p_5e60bbe8b5ad",
    session:"s_10b5ceee6895",path:"/home/dev/project",name:"demo",identity:"fixture")

@Test func stationUsageDecodesCountersModelsAndUnmeasuredRows() throws {
    let rows = try JSONDecoder().decode([StationUsageRow].self,from:Data("""
    [
      {"role":"orchestrator","agent":"codex","started":100,"time":101,
       "model":"gpt-6.3-astra","requestedModel":"gpt-6","aggregate":false,"usage":{"input":100,"cached":40,"output":20}},
      {"role":"worker","agent":"codex","started":100,"time":102,
       "model":"gpt-6.1-sol","usage":{"input":50,"cached":10,"output":5},"aggregate":true},
      {"role":"worker","agent":"codex","started":103,"time":103,
       "requestedModel":"gpt-6.3-astra","aggregate":true}
    ]
    """.utf8))
    #expect(rows.count == 3)
    #expect(rows[0].meter?.input == 100 && rows[0].meter?.cached == 40 && rows[0].meter?.output == 20)
    #expect(rows[0].aggregate == false && rows[1].aggregate == true)
    #expect(rows[1].model == "gpt-6.1-sol" && rows[2].usage == nil && rows[2].meter == nil)
    #expect(rows[2].requestedModel == "gpt-6.3-astra")
    var invalid = StationUsageRow(role:"worker",agent:.codex,started:1,time:1,model:"m",
        requestedModel:nil,usage:StationTokenUsage(input:10,cached:11,output:1),aggregate:false)
    #expect(invalid.meter == nil)
    invalid = StationUsageRow(role:"worker",agent:.codex,started:1,time:1,model:"m",
        requestedModel:nil,usage:StationTokenUsage(input:10,cached:4,output:1),aggregate:false)
    #expect(invalid.meter?.input == 10 && invalid.meter?.cached == 4 && invalid.meter?.output == 1)
}

@Test func stationUsageRowsReplaceLiveJobsWithoutDoubleCounting() throws {
    let link = stationLink
    let project = link.makeProject(title:"Demo",color:0)
    let rows = try JSONDecoder().decode([StationUsageRow].self,from:Data("""
    [
      {"role":"orchestrator","agent":"codex","started":100,"time":101,
       "model":"gpt-6.3-astra","usage":{"input":100,"cached":40,"output":20},"aggregate":false},
      {"role":"worker","agent":"codex","started":100,"time":102,
       "model":"gpt-6.1-sol","usage":{"input":50,"cached":10,"output":5},"aggregate":true},
      {"role":"worker","agent":"codex","started":103,"time":103,
       "requestedModel":"gpt-6.3-astra","aggregate":true}
    ]
    """.utf8))
    let job = try JSONDecoder().decode(TeamReport.self,from:Data("""
    {"id":"111122223333444455556666","profile":"codex","started":100,"status":"done",
     "usage":{"input":999,"cached":0,"output":0}}
    """.utf8))
    let snapshot = UsageReader(env:[:],projects:[project],reports:[:],
        remote:[project.id:[job]],stationUsage:[project.id:rows]).snapshot()
    #expect(snapshot.sessions[project.sessions[0].id] == .measured)
    let totals = UsageTotals(snapshot.rows)
    #expect(snapshot.rows.count == 3 && totals.measured == 2 && totals.unmeasured == 1)
    #expect(totals.input == 150 && totals.cached == 50 && totals.output == 25)
    #expect(snapshot.rows.filter { $0.role == .orchestrator }.count == 1)
    #expect(snapshot.rows.filter { $0.role == .worker }.count == 2)
    #expect(snapshot.rows.allSatisfy { $0.projectID == project.id && $0.device == "dev@work" })
    #expect(snapshot.rows.allSatisfy { $0.leaderID == project.leaderID })
    let unmeasured = try #require(snapshot.rows.first { $0.meter == nil })
    #expect(unmeasured.model == "gpt-6.3-astra")
    #expect(unmeasured.date == Date(timeIntervalSince1970:103))
    let byModel = snapshot.grouped(by:.roleModel)
    #expect(byModel[UsageKey("gpt-6.3-astra",role:.orchestrator)]?.cached == 40)
    #expect(byModel[UsageKey("gpt-6.3-astra",role:.worker)]?.unmeasured == 1)
    #expect(byModel[UsageKey("gpt-6.1-sol",role:.worker)]?.output == 5)
    let grouped = snapshot.grouped(by:.role)
    #expect(grouped[UsageKey("orchestrator")]?.input == 100)
    #expect(grouped[UsageKey("worker")]?.input == 50)
}
