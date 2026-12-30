import Foundation

struct StationTokenUsage: Decodable, Equatable, Sendable {
    let input, cached, output: Int
}

/// One flat, bounded usage row returned by the bound station Engine.
/// `usage == nil` means the report had no trustworthy counters, never zero.
struct StationUsageRow: Decodable, Equatable, Sendable {
    let role: String
    let agent: AgentKind
    let started: TimeInterval
    let time: TimeInterval
    let model: String?
    let requestedModel: String?
    let usage: StationTokenUsage?
    let aggregate: Bool
    // Included in usage, never counted a second time. Nil on older stations.
    var over272k: StationTokenUsage? = nil

    var meter: Meter? {
        guard let usage else { return nil }
        return Meter(usage.input, usage.cached, usage.output)
    }
}
