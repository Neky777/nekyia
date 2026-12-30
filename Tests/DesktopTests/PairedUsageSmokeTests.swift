import Foundation
import Testing
@testable import Desktop

// Explicit, read-only smoke test for the single owner-paired station. Runs
// the same request and aggregation as the button in Statistics. Never attaches.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PRISM_TEST_PAIRED_USAGE"] == "1"))
func readPairedUsageFromStatistics() throws {
    let links = try StationLink.list()
    guard links.count == 1, let link = links.first else {
        Issue.record("Expected one verified station")
        return
    }
    let project = link.makeProject(title: "Paired", color: 0)
    let reader = UsageReader(env: [:], projects: [project], reports: [:], remote: [:])
    let snapshot = reader.includingRemoteHistory().apiEstimates()
    #expect(snapshot.unavailableHosts.isEmpty)
    #expect(snapshot.sessions[project.sessions[0].id] == .measured)
    let totals = UsageTotals(snapshot.rows)
    #expect(totals.measured > 0)
    #expect(totals.input >= totals.cached)
    #expect(totals.output > 0)
    let groups = snapshot.grouped(by: .role)
    #expect(groups[UsageKey("orchestrator")]?.measured ?? 0 > 0)
    let models = Set(snapshot.rows.filter { $0.meter != nil }.compactMap(\.model))
    #expect(!models.isEmpty)
    let sol = snapshot.rows.filter { $0.model == "gpt-6.2-sol" && $0.meter != nil }
    if !sol.isEmpty {
        let prices = UsageTotals(sol)
        #expect(prices.measured == prices.priced)
        print("Server AI Sol measured",prices.measured,"priced",prices.priced,"USD",prices.cost)
    }
    print("Server AI measured \(totals.measured), unknown \(totals.unmeasured), models \(models.count), priced \(totals.priced)")
}
