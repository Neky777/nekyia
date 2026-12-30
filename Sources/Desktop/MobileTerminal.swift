import Foundation
import LabTerm

/// Only the live screen crosses this boundary. Keep the same row count and
/// indentation even when the desktop reader is looking through scrollback.
enum MobileTerminal {
    static let maxRows = 512
    static let maxLineBytes = 4096
    // Match the mobile input's maxlength. Even the largest UTF-8 expansion
    // fits in a single 32 KiB SessionChannel packet.
    static let maxInputUnits = 4096

    private static func control(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0...31, 127...159, 0x2028, 0x2029: return true
        default: return false
        }
    }

    static func line(_ text: String) -> String {
        if text.utf8.count <= maxLineBytes, !text.unicodeScalars.contains(where: control) {
            guard text.last?.isWhitespace == true else { return text }
            guard let end = text.lastIndex(where: { !$0.isWhitespace }) else { return "" }
            return String(text[...end])
        }
        var result = ""
        for character in text {
            let part = String(character)
            guard result.utf8.count + part.utf8.count <= maxLineBytes else { break }
            if part.unicodeScalars.contains(where: control) { result.append(" ") }
            else { result.append(character) }
        }
        while result.last?.isWhitespace == true { result.removeLast() }
        return result
    }

    static func line(_ row: TerminalContentRowSnapshot) -> String {
        // Preserve wide-cell geometry and use SwiftTerm's continuation rules.
        var cells = row.cells
        for (index, cell) in row.cells.enumerated() where !cell.isBlank {
            let a = cell.attribute
            let same = a.fg == a.bg && a.fg != .defaultColor && a.fg != .defaultInvertedColor
            guard same || a.style.contains(.invisible) else { continue }
            cells[index] = TerminalCellSnapshot(text: cell.width == 2 ? "  " : " ", width: cell.width, attribute: .empty)
        }
        return line(TerminalContentRowSnapshot(absoluteRow: row.absoluteRow, cells: cells).text)
    }

    static func input(_ text: String) -> [UInt8]? {
        // Several agents use a leading ! to switch to shell mode.
        guard text.utf16.count <= maxInputUnits, !text.unicodeScalars.contains(where: control),
              let first = text.unicodeScalars.first(where: {
                  !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
              }), first != "!" else { return nil }
        // One channel input frame, including Return. There must never be a
        // pending Return that could land on a new attachment or a local draft.
        return Array(text.utf8) + [13]
    }

    /// The desktop activity badge is debounced. Also check the parser's
    /// current footer, and require positive evidence of an empty composer.
    static func ready(_ rows: [String], kind: AgentKind, activity: AgentActivity) -> Bool {
        guard kind != .zsh, activity == .idle || activity == .reply,
              AgentActivity.footer(rows, kind: kind) == .idle else { return false }
        let lines = rows.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let end = lines.lastIndex(where: { !$0.isEmpty }) else { return false }
        let tail = lines[max(0, end - 6)...end]
        guard !tail.contains(where: { row in
            let value = row.lowercased()
            return value.contains("enter to confirm") || value.contains("enter to select")
                || value.contains("esc to cancel") || value.contains("permission required")
                || value.contains("esc to reject") || value.contains("enter to submit")
        }) else { return false }

        if kind == .pi, let lower = tail.lastIndex(where: rule), lower >= 2 {
            return rule(lines[lower - 2]) && lines[lower - 1].isEmpty
        }
        if kind == .opencode, let hint = tail.lastIndex(where: { $0.contains("tab agents") || $0.contains("ctrl+p commands") }) {
            // OpenCode frames the editor with a left rail and a model row.
            let body = lines[..<hint].filter { $0.hasPrefix("┃") }.map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }
            guard let model = body.lastIndex(where: { $0.hasPrefix("Build ") || $0.hasPrefix("Plan ") }),
                  model > 0, model == body.count - 1 else { return false }
            return body[..<model].allSatisfy { $0.isEmpty }
        }
        guard let prompt = tail.lastIndex(where: { row in
            guard let marker = row.first else { return false }
            return "›❯>".contains(marker)
        }) else { return false }
        let value = lines[prompt]
        // Codex draws the dim placeholder in the terminal grid. Match only its
        // exact empty prompt in combination with a known status/footer row.
        let below = tail[(prompt + 1)...]
        let codexPlaceholder = kind == .codex && value.first == "›" &&
            value.dropFirst().trimmingCharacters(in: .whitespaces) == "Ask Codex to do anything" &&
            below.contains { $0.contains("? for shortcuts") || $0.lowercased().hasPrefix("gpt-") }
        guard value == "›" || value == "❯" || value == ">" || codexPlaceholder else { return false }
        // A blank first line of a multiline draft is still a draft.
        return below.allSatisfy { row in
            row.isEmpty || rule(row) || row.contains("? for shortcuts") ||
                row.contains("context left") || row.lowercased().hasPrefix("gpt-") || row.hasPrefix("⏵⏵") ||
                (kind == .codex && row.hasSuffix("f2 to view") && row.contains("warning"))
        }
    }

    private static func rule(_ row: String) -> Bool {
        row.count >= 6 && row.allSatisfy { $0 == "─" || $0 == "━" }
    }
}

// A key can be on its way to the agent before its echo reaches the grid.
// Remember only the fact of editing, never the local or mobile text.
final class MobileInput {
    private var draft = false
    private var quietUntil: ContinuousClock.Instant?
    private var lastRead: ContinuousClock.Instant
    private var approved = false

    init(now: ContinuousClock.Instant = .now) { lastRead = now }

    func offer(_ empty: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        lastRead = now
        approved = empty && !draft && (quietUntil.map { now >= $0 } ?? true)
        return approved
    }

    // MobileShare also compares the displayed rows and consumes the ticket.
    // Never synthesize a fresh approval on the send path after a reconnect.
    func consume(now: ContinuousClock.Instant = .now) -> Bool {
        defer { approved = false }
        return approved && now < lastRead.advanced(by: .seconds(6))
    }

    func submitted(now: ContinuousClock.Instant = .now) {
        approved = false
        draft = false
        quietUntil = now.advanced(by: .seconds(1))
    }

    // Drop the observer after mobile stops reading this pane. There is no
    // timer or output subscription. UI input and checks share the main actor.
    func observe(_ bytes: ArraySlice<UInt8>, now: ContinuousClock.Instant = .now) -> Bool {
        guard now < lastRead.advanced(by: .seconds(15)) else { return false }
        guard let first = bytes.first else { return true }
        approved = false
        if bytes.count == 1, first == 13 || first == 3 || first == 21 {
            submitted(now: now)
        } else if first != 27 || bytes.starts(with: "\u{1b}[200~".utf8) {
            draft = true
        } else {
            // Focus reports, protocol replies and navigation are not text.
            // Allow a history recall or editing key time to repaint the prompt.
            quietUntil = now.advanced(by: .milliseconds(500))
        }
        return true
    }
}
