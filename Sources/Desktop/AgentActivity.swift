import Foundation

/// Signals in order of priority for a folded project. An open process by
/// itself is never evidence of a turn, nor is arbitrary output or typing.
enum AgentActivity: Int, Equatable, Sendable {
    case idle, working, reply, offline, failed, waiting

    var label: String {
        switch self {
        case .idle: return L("В покое", "Idle")
        case .working: return L("Работает", "Working")
        case .reply: return L("Новый ответ", "New reply")
        case .waiting: return L("Ждёт ввода", "Waiting for input")
        case .failed: return L("Ошибка", "Error")
        case .offline: return L("Нет связи", "Disconnected")
        }
    }

    static func aggregate(_ items: [Self]) -> Self {
        items.max { $0.rawValue < $1.rawValue } ?? .idle
    }

    static func badge(_ state: Self, runningTeam: Bool, unread: Bool) -> Self {
        if state == .offline || state == .failed || state == .waiting { return state }
        if unread { return .reply }
        return runningTeam ? .working : state
    }

    /// Only look for CLI chrome in the live footer. No output is logged,
    /// retained in the activity state, or included in notifications.
    static func footer(_ rows: [String], kind: AgentKind) -> Self {
        var reader = AgentFooter()
        return reader.classify(rows,kind:kind)
    }

    static func next(_ items:[(UUID,Self)],after focus:UUID?) -> UUID? {
        let sorted = items.filter { $0.1 != .idle }.enumerated().sorted {
            if $0.element.1 == $1.element.1 { return $0.offset < $1.offset }
            return $0.element.1.rawValue > $1.element.1.rawValue
        }.map { $0.element.0 }
        guard let i = sorted.firstIndex(where:{ $0 == focus }) else {return sorted.first}
        return sorted[(i+1) % sorted.count]
    }

    static func banner(for state: Self, leader: Bool, enabled: Bool, background: Bool) -> Bool {
        enabled && background && (state == .waiting || (leader && state == .reply))
    }
}

/// The CLI redraws a small part of the footer on each tick. Remember only
/// process-local digests and decisions for the previous frame, never its text.
struct AgentFooter {
    private struct Row {
        let menu:Bool
        let question:Bool
        let command:AgentActivity?

        init(_ text:String, kind:AgentKind) {
            let line = text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            // All known prompts include an ASCII space except the Pi spinner.
            guard line.utf8.contains(0x20) || kind == .pi else {
                menu = false
                question = false
                command = nil
                return
            }
            let esc = line.contains("esc ")
            let enter = line.contains("enter ")
            let submit = enter && line.contains("enter to submit")
            menu = submit || (enter && (line.contains("enter to confirm") ||
                line.contains("enter to select") || line.contains("enter для подтверждения"))) ||
                (esc && (line.contains("esc to cancel") || line.contains("esc to reject"))) ||
                line.hasPrefix("› 1. ") || line.hasPrefix("❯ 1. ") || line.hasPrefix("1. yes, proceed") ||
                line.contains("tab to switch")
            question = (submit && line.contains("esc to")) ||
                line.hasPrefix("permission required") || line.hasPrefix("permission requested") ||
                (line.contains("you ") && (line.contains("would you like to run") ||
                    line.contains("would you like to make") || line.contains("do you want to proceed") ||
                    line.contains("do you want to allow"))) ||
                line.contains("allow once") || line.contains("yes, proceed") ||
                line.contains("submit answer") || line.contains("submit response") ||
                line.contains("разрешить выполнение") || line.contains("подтвердить выполнение")
            command = Self.command(line,kind:kind,esc:esc)
        }

        private static func command(_ line:String,kind:AgentKind,esc:Bool) -> AgentActivity? {
            if line.hasPrefix("worked for ") || line.hasPrefix("• worked for ") ||
                line.hasPrefix("✻ worked for ") { return .idle }
            if line.hasPrefix("› ") || line.hasPrefix("❯ ") || line.hasPrefix("$ ") { return nil }
            if esc && (line.contains("esc to interrupt") || line.contains("esc чтобы прервать") ||
                line.contains("esc для остановки") || line.contains("esc to abort") ||
                (kind == .opencode && line.contains("esc interrupt"))) { return .working }
            if kind == .pi && line.contains("working") && line.first.map({ "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏".contains($0) }) == true {
                return .working
            }
            return nil
        }
    }
    // Up to fourteen rows around the cursor plus five at the bottom.
    private static let capacity = 20
    private var previous = [Int:Row]()
    private var agent:AgentKind?

    mutating func classify(_ rows:[String], kind:AgentKind) -> AgentActivity {
        if agent != kind {
            previous.removeAll()
            agent = kind
        }
        guard kind != .zsh else {return .idle}
        var menu = false, question = false
        var last = AgentActivity.idle
        var next = [Int:Row](minimumCapacity:min(Self.capacity,rows.count))
        for text in rows where !text.isEmpty {
            var hash = Hasher()
            var bytes = text
            bytes.withUTF8 { hash.combine(bytes:UnsafeRawBufferPointer($0)) }
            let key = hash.finalize()
            let row = previous[key] ?? next[key] ?? Row(text,kind:kind)
            if next.count < Self.capacity {next[key] = row}
            menu = menu || row.menu
            question = question || row.question
            if menu && question { break }
            if let signal = row.command { last = signal }
        }
        previous = next
        return menu && question ? .waiting : last
    }
}
