import Foundation

// Presets never store a session ID, a path or a credential. Reuse the chosen
// session if possible. A different project's leader cannot be imported.
typealias TeamPreset = TeamConfiguration<AgentKind>

extension TeamPreset {
    var label: String {
        let names = roster.slots.map { "\($0.options.label($0.kind.title)) ×\($0.quantity)" }.joined(separator:", ")
        return L("\(roster.lead.label(leader.title)) → \(names)  ·  до \(roster.limit)  ·  \(mode.title)", "\(roster.lead.label(leader.title)) → \(names)  ·  up to \(roster.limit)  ·  \(mode.title)") + (isolated ? "  ·  Git" : "") + (github ? "  ·  PR" : "")
    }
    var valid: Bool {
        leader.supportsLead(mode) && roster.valid(for:leader)
    }
    func resolve(in project: Project, preference: TeamChoice, available: Set<AgentKind>) -> TeamChoice? {
        guard valid,
              project.remote == nil || (leader.supportsRemote && profiles.allSatisfy(\.supportsRemote)),
              available.contains(leader), Set(profiles).isSubset(of:available) else { return nil }
        func existing(_ id: UUID?) -> TeamChoice? {
            guard let id, project.sessions.contains(where: { $0.id == id && $0.kind == leader }) else { return nil }
            return .session(id)
        }
        if case let .session(id) = preference, let match = existing(id) { return match }
        if preference == .new(leader), project.sessions.count < Board.capacity { return preference }
        if let match = existing(project.team?.leader) ?? existing(project.board.focus) { return match }
        let candidates = project.sessions.filter { $0.kind == leader }
        if candidates.count == 1 { return .session(candidates[0].id) }
        // Do not restart an arbitrary one of several indistinguishable agents.
        return project.sessions.count < Board.capacity ? .new(leader) : nil
    }
    static func read(_ prefs: UserDefaults) -> [Self] {
        guard let data = prefs.data(forKey:"TeamPresets.v1"),
              let list = try? JSONDecoder().decode([Self].self,from:data) else { return [] }
        return list.filter(\.valid)
    }
}
