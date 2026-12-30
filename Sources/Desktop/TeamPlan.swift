import Foundation

/// The summary groups pending steps by readiness. Only detail has the
/// dependency checks and checkpoint history needed to edit a step.
struct TeamPlan: Decodable, Equatable {
    enum Status: String, Decodable {
        case pending, running, blocked, interrupted, done
    }

    struct Row: Decodable, Equatable {
        let id, title: String
        let status: Status
        let job: String?
        let checkpoints: Int
    }

    let revision: Int
    let title: String?
    let steps: [Row]
    let ready, blocked, running, interrupted, done: [String]

    // The bridge puts both pending dependencies and explicit blocks in
    // "blocked". Only an explicit block calls for intervention.
    var blockedCount: Int { steps.lazy.filter { $0.status == .blocked }.count }
    var waitingCount: Int { max(0, blocked.count - blockedCount) }

    func selection(_ id: String?) -> Row? {
        if let id, let row = steps.first(where: { $0.id == id }) { return row }
        if let blocked = steps.first(where: { $0.status == .blocked }) { return blocked }
        let focus = interrupted.first ?? running.first ?? ready.first ?? blocked.first
        return steps.first { $0.id == focus } ?? steps.first
    }

    struct Checkpoint: Decodable, Equatable {
        let revision: Int
        let status: Status
        let job, note: String?
        let artifacts: [String]?
    }

    struct Detail: Decodable, Equatable {
        struct Step: Decodable, Equatable {
            let id: String
            let status: Status
            let deps, unmet: [String]
            let checkpoints: [Checkpoint]
        }
        let revision: Int
        let step: Step

        func matches(_ plan: TeamPlan, _ row: Row) -> Bool {
            revision == plan.revision && step.id == row.id && step.status == row.status &&
                step.checkpoints.count == row.checkpoints
        }

        // Mirror run_plan.rs, including the slots reserved for resume and finish.
        func permits(_ next: Status) -> Bool {
            let count = step.checkpoints.count
            switch (step.status, next) {
            case (.pending, .running), (.blocked, .running), (.interrupted, .running):
                return step.unmet.isEmpty && count < 31
            case (.pending, .blocked), (.running, .blocked):
                return count < 30
            case (.running, .done):
                return count < 32
            case (.running, .running):
                return count < 31
            case (.blocked, .blocked), (.interrupted, .interrupted):
                return count < 30
            default:
                return false
            }
        }

        static func validNote(_ note: String) -> Bool {
            note.utf8.count <= 512 && !note.unicodeScalars.contains {
                $0.properties.generalCategory == .control || $0 == "\u{2028}" || $0 == "\u{2029}"
            }
        }

        func update(_ next: Status, note: String) -> [String:Any]? {
            let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard permits(next), Self.validNote(text), next != step.status || !text.isEmpty else { return nil }
            var request: [String:Any] = ["op":"plan_update", "id":step.id,
                                         "revision":revision, "status":next.rawValue]
            if !text.isEmpty { request["note"] = text }
            return request
        }
    }
}
