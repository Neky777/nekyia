import Foundation

/// Optional evidence and review metadata carried by a team job record.
///
/// `TeamEvidence` lists paths observed by the bridge; it never attributes them
/// to a worker. `TeamOutcome` contains claims made by the worker and is not
/// verified by NEKYIA. Both tolerate malformed or oversized JSON so a bad
/// field can neither drop a task nor fail an entire remote snapshot. A missing
/// field stays unknown; an older record decodes exactly as before.

/// Wraps a present optional record field. A malformed value becomes nil
/// instead of failing `TeamReport` decoding.
struct Reported<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) {
        value = try? Value(from: decoder)
    }
}

extension Reported: Equatable where Value: Equatable {}

/// Single-line display text with a hard scalar bound.
enum TeamText {
    struct Line: Equatable {
        let text: String
        let clipped: Bool
    }

    /// Drops format controls such as bidi overrides, turns any other control
    /// or whitespace run into one space, trims the ends and keeps at most
    /// `limit` Unicode scalars. Clipped text ends in an ellipsis. Returns nil
    /// when nothing visible remains.
    static func line(_ raw: String, limit: Int) -> Line? {
        guard limit > 0 else { return nil }
        var out = String.UnicodeScalarView()
        var count = 0
        var gap = false
        var clipped = false
        for scalar in raw.unicodeScalars {
            let category = scalar.properties.generalCategory
            if category == .format { continue }
            if category == .control || scalar.properties.isWhitespace {
                if count > 0 { gap = true }
                continue
            }
            if gap {
                if count >= limit {
                    clipped = true
                    break
                }
                out.append(" ")
                count += 1
                gap = false
            }
            if count >= limit {
                clipped = true
                break
            }
            out.append(scalar)
            count += 1
        }
        guard count > 0 else { return nil }
        let text = String(out)
        guard clipped else { return Line(text: text, clipped: false) }
        var shortened = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(max(0, limit - 2)) {
            shortened.append(scalar)
        }
        shortened.append("…")
        return Line(text: String(shortened), clipped: true)
    }
}

private struct RawString: Decodable {
    let text: String?

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.singleValueContainer() else {
            text = nil
            return
        }
        text = try? container.decode(String.self)
    }
}

struct TeamEvidence: Equatable {
    static let maxStatus = 48
    static let maxFiles = 32
    static let maxPath = 240

    /// Bridge status such as `ok`, `partial`, or `unavailable`.
    let status: String
    let shared: Bool
    /// Relative paths observed in the workspace, in report order, without duplicates.
    let files: [String]
    /// Truncation flag sent by the bridge; nil when the field was absent.
    let truncated: Bool?
    /// True when decoding dropped or shortened entries because of its bounds.
    let clipped: Bool

    var isTruncated: Bool { truncated == true || clipped }
}

extension TeamEvidence: Decodable {
    private enum CodingKeys: String, CodingKey { case status, files, truncated, scope }

    init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: CodingKeys.self)
        let rawStatus = try object.decode(String.self, forKey: .status)
        guard let status = TeamText.line(rawStatus, limit: Self.maxStatus)?.text else {
            throw DecodingError.dataCorruptedError(forKey: .status, in: object,
                                                   debugDescription: "empty evidence status")
        }
        // Missing or non-array files make the evidence unknown: an absent list
        // must not read as "zero changes".
        var source = try object.nestedUnkeyedContainer(forKey: .files)
        var files = [String]()
        var seen = Set<String>()
        var clipped = false
        var examined = 0
        while !source.isAtEnd {
            if examined >= Self.maxFiles {
                clipped = true
                break
            }
            examined += 1
            if try source.decodeNil() {
                clipped = true
                continue
            }
            let raw = try source.decode(RawString.self)
            guard let text = raw.text, let line = TeamText.line(text, limit: Self.maxPath) else {
                clipped = true
                continue
            }
            if line.clipped { clipped = true }
            if seen.insert(line.text).inserted { files.append(line.text) }
        }
        self.status = status
        self.shared = (try? object.decode(String.self, forKey: .scope)) == "shared"
        self.files = files
        self.truncated = try? object.decode(Bool.self, forKey: .truncated)
        self.clipped = clipped
    }
}

private struct RawCheck: Decodable {
    let name: String?
    let status: String?

    private enum Keys: String, CodingKey { case name, status }

    init(from decoder: Decoder) throws {
        guard let object = try? decoder.container(keyedBy: Keys.self) else {
            name = nil
            status = nil
            return
        }
        name = try? object.decode(String.self, forKey: .name)
        status = try? object.decode(String.self, forKey: .status)
    }
}

struct TeamOutcome: Equatable {
    enum Verdict: String, Equatable {
        case approved
        case changesRequested = "changes_requested"
        case inconclusive
    }

    enum CheckStatus: String, Equatable {
        case passed, failed, skipped
    }

    struct Check: Equatable {
        let name: String
        let status: CheckStatus
    }

    // Matches the bridge limit: up to eight single-line labels of 240 bytes.
    static let maxChecks = 8
    static let maxRemaining = 8
    static let maxName = 240
    static let maxItem = 240

    /// nil means unknown: no checks were reported. An empty array is an
    /// explicit report that there were none.
    let checks: [Check]?
    /// nil means unknown: no remaining-work list was reported.
    let remaining: [String]?
    /// nil when the verdict is missing or outside the known set.
    let verdict: Verdict?
    /// True when decoding dropped or shortened checks because of its bounds.
    let checksClipped: Bool
    /// True when decoding dropped or shortened remaining items because of its bounds.
    let remainingClipped: Bool

    var clipped: Bool { checksClipped || remainingClipped }
}

extension TeamOutcome: Decodable {
    private enum CodingKeys: String, CodingKey { case checks, remaining, verdict }
    private struct UnknownOutcome: Error {}

    init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: CodingKeys.self)

        var verdict: Verdict?
        if let raw = try? object.decode(String.self, forKey: .verdict),
           let line = TeamText.line(raw, limit: 32) {
            verdict = Verdict(rawValue: line.text.lowercased())
        }

        var checks: [Check]?
        var checksClipped = false
        if object.contains(.checks), (try? object.decodeNil(forKey: .checks)) != true,
           var source = try? object.nestedUnkeyedContainer(forKey: .checks) {
            var list = [Check]()
            var examined = 0
            while !source.isAtEnd {
                if list.count >= Self.maxChecks || examined >= Self.maxChecks * 2 {
                    checksClipped = true
                    break
                }
                examined += 1
                if try source.decodeNil() {
                    checksClipped = true
                    continue
                }
                let raw = try source.decode(RawCheck.self)
                guard let rawName = raw.name,
                      let name = TeamText.line(rawName, limit: Self.maxName),
                      let rawStatus = raw.status,
                      let statusLine = TeamText.line(rawStatus, limit: 16),
                      let status = CheckStatus(rawValue: statusLine.text.lowercased()) else {
                    checksClipped = true
                    continue
                }
                if name.clipped { checksClipped = true }
                list.append(Check(name: name.text, status: status))
            }
            // Every entry was unusable: checks are unknown, not empty.
            checks = list.isEmpty && checksClipped ? nil : list
        }

        var remaining: [String]?
        var remainingClipped = false
        if object.contains(.remaining), (try? object.decodeNil(forKey: .remaining)) != true,
           var source = try? object.nestedUnkeyedContainer(forKey: .remaining) {
            var list = [String]()
            var examined = 0
            while !source.isAtEnd {
                if list.count >= Self.maxRemaining || examined >= Self.maxRemaining * 2 {
                    remainingClipped = true
                    break
                }
                examined += 1
                if try source.decodeNil() {
                    remainingClipped = true
                    continue
                }
                let raw = try source.decode(RawString.self)
                guard let text = raw.text, let line = TeamText.line(text, limit: Self.maxItem) else {
                    remainingClipped = true
                    continue
                }
                if line.clipped { remainingClipped = true }
                list.append(line.text)
            }
            remaining = list.isEmpty && remainingClipped ? nil : list
        }

        // An empty or entirely unreadable outcome is unknown, not a claim.
        guard verdict != nil || checks != nil || remaining != nil else { throw UnknownOutcome() }
        self.verdict = verdict
        self.checks = checks
        self.remaining = remaining
        self.checksClipped = checksClipped && checks != nil
        self.remainingClipped = remainingClipped && remaining != nil
    }
}

/// A bounded single-line job reference used by `reviewOf` and `revisionFrom`.
struct TeamIdentifier: Decodable, Equatable {
    static let maxLength = 64
    let value: String

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let line = TeamText.line(raw, limit: Self.maxLength), !line.clipped,
              !line.text.contains(" ") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "invalid team identifier"))
        }
        value = line.text
    }
}

/// Builds the compact evidence and review block for the Team → Tasks report.
enum TeamReportDetails {
    /// Returns nil when the record predates these fields or carries none, so
    /// the previous report layout stays byte-for-byte unchanged.
    static func section(evidence: TeamEvidence?, outcome: TeamOutcome?,
                        reviewOf: String?, reviewedTurn: UInt64?,
                        revisionFrom: String?) -> String? {
        var blocks = [String]()

        var review = [String]()
        if let reviewOf {
            if let reviewedTurn {
                review.append(L("Проверка задания \(reviewOf)   ·   ход \(String(reviewedTurn))",
                                "Review of task \(reviewOf)   ·   turn \(String(reviewedTurn))"))
            } else {
                review.append(L("Проверка задания \(reviewOf)", "Review of task \(reviewOf)"))
            }
        } else if let reviewedTurn {
            review.append(L("Проверен ход \(String(reviewedTurn))", "Reviewed turn \(String(reviewedTurn))"))
        }
        if let revisionFrom {
            review.append(L("Доработка после проверки \(revisionFrom)",
                            "Revision after review \(revisionFrom)"))
        }
        if !review.isEmpty { blocks.append(review.joined(separator: "\n")) }

        if let evidence { blocks.append(evidenceBlock(evidence)) }
        if let outcome { blocks.append(outcomeBlock(outcome, review: reviewOf != nil)) }
        return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n")
    }

    private static func evidenceBlock(_ evidence: TeamEvidence) -> String {
        var lines = [L("Изменения за время задания", "File changes during this task")]
        var status = statusLabel(evidence.status)
        let rawStatus = evidence.status.lowercased()
        let unobserved = evidence.files.isEmpty && (rawStatus == "unavailable" || rawStatus == "non-git")
        if !unobserved {
            status += "   ·   " + fileCount(evidence.files.count)
        }
        lines.append("  " + L("Статус · ", "Status · ") + status)
        if evidence.shared && !unobserved {
            lines.append("  " + L("В общей папке видны изменения всех участников.", "This folder includes changes by everyone working here."))
        }
        for file in evidence.files { lines.append("  " + file) }
        if evidence.isTruncated { lines.append("  … " + L("список сокращён", "list truncated")) }
        return lines.joined(separator: "\n")
    }

    private static func outcomeBlock(_ outcome: TeamOutcome, review: Bool) -> String {
        var lines = [L("По отчёту исполнителя", "Reported by the worker")]
        if review || outcome.verdict != nil {
            let verdict = outcome.verdict.map(verdictLabel) ?? L("нет решения", "not reported")
            lines.append("  " + L("Ревью · ", "Review · ") + verdict)
        }

        if let checks = outcome.checks {
            if checks.isEmpty {
                lines.append("  " + L("Проверки · не заявлены", "Checks · none reported"))
            } else {
                let passed = checks.filter { $0.status == .passed }.count
                let failed = checks.filter { $0.status == .failed }.count
                let skipped = checks.filter { $0.status == .skipped }.count
                lines.append("  " + L("Проверки · пройдено \(passed)   ·   ошибок \(failed)   ·   пропущено \(skipped)",
                                      "Checks · passed \(passed)   ·   failed \(failed)   ·   skipped \(skipped)"))
                for check in checks {
                    let mark: String
                    switch check.status {
                    case .passed: mark = "✓"
                    case .failed: mark = "✗"
                    case .skipped: mark = "–"
                    }
                    lines.append("  \(mark) \(check.name)")
                }
                if outcome.checksClipped { lines.append("  … " + L("список сокращён", "list truncated")) }
            }
        } else {
            lines.append("  " + L("Проверки · не указаны", "Checks · not reported"))
        }

        if let remaining = outcome.remaining {
            if remaining.isEmpty {
                lines.append("  " + L("Замечаний не осталось", "No outstanding items reported"))
            } else {
                lines.append("  " + L("Осталось", "Remaining work"))
                for item in remaining { lines.append("  — " + item) }
                if outcome.remainingClipped { lines.append("  … " + L("список сокращён", "list truncated")) }
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func statusLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "ok": return L("доступны", "available")
        case "partial": return L("частично", "partial")
        case "unavailable": return L("недоступны", "unavailable")
        case "non-git": return L("не Git-папка", "not a Git folder")
        default: return raw
        }
    }

    private static func verdictLabel(_ verdict: TeamOutcome.Verdict) -> String {
        switch verdict {
        case .approved: return L("одобрено", "approved")
        case .changesRequested: return L("нужны правки", "changes requested")
        case .inconclusive: return L("нет решения", "inconclusive")
        }
    }

    private static func fileCount(_ count: Int) -> String {
        let tail = count % 100
        let last = count % 10
        let ru: String
        if (11...14).contains(tail) { ru = "\(count) файлов" }
        else if last == 1 { ru = "\(count) файл" }
        else if (2...4).contains(last) { ru = "\(count) файла" }
        else { ru = "\(count) файлов" }
        return L(ru, count == 1 ? "1 file" : "\(count) files")
    }
}
