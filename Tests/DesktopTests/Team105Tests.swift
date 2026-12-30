import Foundation
import Testing
@testable import Desktop

@Test func devinCatalogUsesVariantIDsAndKeepsMaxFirst() {
    let json = #"{"families":[{"variants":[{"model_uid":"swe-2-1-low"},{"model_uid":"swe-2-1-max"},{"model_uid":"--bad option"},{"model_uid":"swe-2-1-max"}]}]}"#
    let list = TeamModel.parse(json, for:.devin, cached:[])
    #expect(list.map(\.id) == ["swe-2-1-max","swe-2-1-low"])
    #expect(list.allSatisfy { $0.levels.isEmpty })
    #expect(TeamModel.cache(.devin, environment:[:]).first?.id == "swe-2-1-max")
    #expect(AgentKind.devin.canLead)
}
