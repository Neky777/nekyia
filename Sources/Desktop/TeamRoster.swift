import Foundation

struct ModelChoice: Codable, Hashable, Sendable {
    var model: String?
    var effort: String?

    static let particle = "agentastic:particle"
    static let particleLevels = ["none","low","high","max"]

    static func newLead(_ kind: AgentKind?) -> ModelChoice {
        kind == .agentastic ? newWorker(.agentastic) : ModelChoice()
    }

    static func newWorker(_ kind: AgentKind) -> ModelChoice {
        switch kind {
        case .devin: return ModelChoice(model:"swe-2-1-max")
        case .agentastic: return ModelChoice(model:particle, effort:"max")
        default: return ModelChoice()
        }
    }

    static func validID(_ value: String) -> Bool {
        guard (1...160).contains(value.utf8.count), value.first != "-", value.first != "/" else { return false }
        return value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
                "._:/+-@[]".utf8.contains($0)
        }
    }

    func valid(for kind: AgentKind) -> Bool {
        if let model, !Self.validID(model) { return false }
        if let effort {
            guard kind.reasoningLevels.contains(effort) else { return false }
            if (kind == .opencode || kind == .cursor) && model == nil { return false }
            if kind == .agentastic, model == nil || model == Self.particle || model == "agentastic:code-free",
               !Self.particleLevels.contains(effort) { return false }
            if kind == .cursor, let model, model.contains("[") || model.contains("]") { return false }
        }
        return kind.supportsTeam
    }

    func label(_ harness: String) -> String {
        ([harness] + [model,effort].compactMap { $0 }).joined(separator:" · ")
    }
}

extension AgentKind {
    var reasoningLevels: [String] {
        switch self {
        case .codex: return ["none","minimal","low","medium","high","xhigh","max","ultra","persistent"]
        case .pi: return ["off","minimal","low","medium","high","xhigh","max"]
        case .claude: return ["low","medium","high","xhigh","max"]
        case .agy: return ["none","low","medium","high","xhigh","max"]
        case .opencode: return ["none","minimal","low","medium","high","xhigh","max"]
        case .cursor: return ["low","medium","high"]
        case .agentastic: return ["none","minimal","low","medium","high","xhigh","max","pro"]
        case .daimon: return ["low","medium","high","xhigh","max","persistent"]
        case .devin, .zsh: return []
        }
    }
}

struct TeamSlot: Codable, Equatable, Sendable {
    let kind: AgentKind
    var options = ModelChoice()
    var quantity = 1
}

struct TeamRoster: Codable, Equatable, Sendable {
    static let maximum = 20
    var lead = ModelChoice()
    var slots: [TeamSlot] = []
    var sharedLimit: Int?
    var total: Int { slots.reduce(0) { $0 + $1.quantity } }
    var limit: Int { min(sharedLimit ?? Self.maximum, total) }

    // A checkbox in Preview 14 allowed this harness to take all four jobs.
    static func legacy(_ profiles: [AgentKind]) -> Self {
        Self(slots:profiles.map { TeamSlot(kind:$0,quantity:4) },sharedLimit:4)
    }
    var profiles: [AgentKind] {
        var seen = Set<AgentKind>()
        return slots.map(\.kind).filter { seen.insert($0).inserted }
    }
    var duplicate: Bool {
        var seen = [AgentKind:Set<ModelChoice>]()
        return slots.contains { !seen[$0.kind,default:[]].insert($0.options).inserted }
    }
    var validPool: Bool {
        (1...Self.maximum).contains(slots.count) &&
            slots.allSatisfy { $0.options.valid(for:$0.kind) && (1...Self.maximum).contains($0.quantity) } &&
            !duplicate && (sharedLimit == nil ? total <= Self.maximum : sharedLimit == 4)
    }
    func valid(for kind: AgentKind) -> Bool {
        kind.canLead && lead.valid(for:kind) && validPool
    }

    var workersOnly: TeamRoster { TeamRoster(slots:slots,sharedLimit:sharedLimit) }
    var poolLabel: String {
        slots.map { slot in
            let name = slot.options.model.map { TeamModel(id:$0,levels:[]).title.components(separatedBy:" · ")[0] }
            let label = [slot.kind.title,name,slot.options.effort].compactMap { $0 }.joined(separator:" ")
            return "\(slot.quantity)× \(label)"
        }.joined(separator:"  ·  ")
    }
    static func savedPools(_ defaults: UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey:"WorkerPools.v1"),
              let pools = try? JSONDecoder().decode([Self].self,from:data) else { return [] }
        return pools.filter(\.validPool).map(\.workersOnly)
    }
}
