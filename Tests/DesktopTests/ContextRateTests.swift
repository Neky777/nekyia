import Foundation
import Testing
@testable import Desktop

@Test func solRowsKeepShortAndLongApiChargesWhenBundled() throws {
    let project = StationLink(target:"dev@work",project:"p_5e60bbe8b5ad",session:"s_10b5ceee6895",
                              path:"/home/dev/project",name:"demo",identity:"fixture").makeProject(title:"Demo",color:0)
    let data = Data("""
    [
      {"role":"orchestrator","agent":"codex","started":10,"time":10,"model":"gpt-6.2-sol","aggregate":true,
       "usage":{"input":544001,"cached":540000,"output":2000},"over272k":{"input":272001,"cached":270000,"output":1000}},
      {"role":"worker","agent":"codex","started":10,"time":10,"model":"gpt-6.2-sol","aggregate":true,
       "usage":{"input":544000,"cached":540000,"output":2000},"over272k":{"input":0,"cached":0,"output":0}},
      {"role":"worker","agent":"codex","started":10,"time":10,"model":"gpt-6.2-sol","aggregate":true,
       "usage":{"input":544000,"cached":540000,"output":2000}}
    ]
    """.utf8)
    let rows = try JSONDecoder().decode([StationUsageRow].self,from:data)
    let snapshot = UsageReader(env:[:],projects:[project],reports:[:],remote:[:],
        stationUsage:[project.id:rows]).snapshot().apiEstimates()
    let short = (2.0 * 2000 + 0.10 * 270000 + 10 * 1000)/1e6
    let long = (4.0 * 2001 + 0.20 * 270000 + 15 * 1000)/1e6
    let costs = snapshot.rows.compactMap { $0.meter?.price }.sorted()
    try #require(costs.count == 2)
    #expect(abs(costs[0] - 2*short) < 1e-9)
    #expect(abs(costs[1] - (short+long)) < 1e-9)
    let totals = try #require(snapshot.grouped(by:.model)[UsageKey("gpt-6.2-sol")])
    #expect(totals.input == 1_632_001 && totals.cached == 1_620_000 && totals.output == 6000)
    #expect(totals.priced == 2 && totals.measured == 3)
    var bad = try #require(snapshot.rows.first)
    bad.over272k = StationTokenUsage(input:272001,cached:0,output:100)
    #expect(UsageSnapshot(rows:[bad]).apiEstimates().rows[0].meter?.price == nil)
}
