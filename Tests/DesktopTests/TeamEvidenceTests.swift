import Foundation
import Testing
@testable import Desktop

private func teamRecord(_ extra: String = "") throws -> TeamReport {
    let json = "{\"id\":\"0123456789abcdef01234567\",\"profile\":\"pi\",\"status\":\"done\",\"started\":100,\"finished\":200\(extra)}"
    return try JSONDecoder().decode(TeamReport.self, from: Data(json.utf8))
}

private func section(_ row: TeamReport) -> String? {
    TeamReportDetails.section(evidence: row.evidence, outcome: row.outcome,
                              reviewOf: row.reviewOf, reviewedTurn: row.reviewedTurn,
                              revisionFrom: row.revisionFrom)
}

@Test func olderRecordsKeepDecodingWithoutEvidenceOrReview() throws {
    let row = try teamRecord()
    #expect(row.id == "0123456789abcdef01234567" && row.status == "done")
    #expect(row.evidence == nil && row.outcome == nil)
    #expect(row.reviewOf == nil && row.reviewedTurn == nil && row.revisionFrom == nil)
    #expect(section(row) == nil)
}

@Test func evidenceOutcomeAndReviewDecode() throws {
    let row = try teamRecord(#", "evidence":{"status":"partial","files":["Sources/Desktop/TeamPanel.swift","Tests/DesktopTests/TeamEvidenceTests.swift"],"truncated":true,"scope":"shared"}, "outcome":{"checks":[{"name":"swiftc -parse","status":"passed"},{"name":"tests","status":"failed"},{"name":"ui","status":"skipped"}],"remaining":["Sync docs"],"verdict":"changes_requested"}, "reviewOf":"fedcba9876543210fedcba98","reviewedTurn":4294967296,"revisionFrom":"00112233445566778899aabb""#)
    let evidence = try #require(row.evidence)
    #expect(evidence.status == "partial")
    #expect(evidence.files == ["Sources/Desktop/TeamPanel.swift", "Tests/DesktopTests/TeamEvidenceTests.swift"])
    #expect(evidence.truncated == true && evidence.isTruncated)
    let outcome = try #require(row.outcome)
    #expect(outcome.verdict == .changesRequested)
    #expect(outcome.checks == [.init(name: "swiftc -parse", status: .passed),
                               .init(name: "tests", status: .failed),
                               .init(name: "ui", status: .skipped)])
    #expect(outcome.remaining == ["Sync docs"])
    #expect(!outcome.clipped)
    #expect(row.reviewOf == "fedcba9876543210fedcba98")
    #expect(row.reviewedTurn == 4_294_967_296)
    #expect(row.revisionFrom == "00112233445566778899aabb")
    let text = try #require(section(row))
    #expect(text.contains(L("Проверка задания fedcba9876543210fedcba98   ·   ход 4294967296",
                            "Review of task fedcba9876543210fedcba98   ·   turn 4294967296")))
    #expect(text.contains(L("Доработка после проверки 00112233445566778899aabb",
                            "Revision after review 00112233445566778899aabb")))
}

@Test func malformedMetadataStaysUnknownAndKeepsTheRecord() throws {
    let row = try teamRecord(#", "evidence":"not-an-object", "outcome":["array"], "reviewOf":42, "reviewedTurn":-1, "revisionFrom":"bad\nid""#)
    #expect(row.id == "0123456789abcdef01234567" && row.status == "done")
    #expect(row.evidence == nil && row.outcome == nil)
    #expect(row.reviewOf == nil && row.reviewedTurn == nil && row.revisionFrom == nil)

    let missingFiles = try teamRecord(#", "evidence":{"status":"ok"}, "outcome":{}, "reviewedTurn":1.5, "reviewOf":"has space""#)
    #expect(missingFiles.evidence == nil && missingFiles.outcome == nil)
    #expect(missingFiles.reviewedTurn == nil && missingFiles.reviewOf == nil)

    let badFiles = try teamRecord(#", "evidence":{"status":"ok","files":"a.swift"}, "outcome":{"verdict":"maybe"}, "reviewedTurn":18446744073709551616"#)
    #expect(badFiles.evidence == nil && badFiles.outcome == nil && badFiles.reviewedTurn == nil)

    let nulls = try teamRecord(#", "evidence":null, "outcome":null, "reviewOf":null, "reviewedTurn":null, "revisionFrom":null"#)
    #expect(nulls.evidence == nil && nulls.outcome == nil)
    #expect(nulls.reviewOf == nil && nulls.reviewedTurn == nil && nulls.revisionFrom == nil)
    #expect(section(nulls) == nil)
}

@Test func invalidEntriesAreDroppedAndFlagged() throws {
    let row = try teamRecord(#", "outcome":{"checks":[{"name":"ok","status":"PASSED"},{"name":"bad","status":"unknown"},{"name":"missing"},null,{"name":"lint","status":"skipped"}],"remaining":[" one ","",7,null,"two"],"verdict":" approved "}"#)
    let outcome = try #require(row.outcome)
    #expect(outcome.verdict == .approved)
    #expect(outcome.checks == [.init(name: "ok", status: .passed), .init(name: "lint", status: .skipped)])
    #expect(outcome.remaining == ["one", "two"])
    #expect(outcome.checksClipped && outcome.remainingClipped && outcome.clipped)

    let unusableChecks = try teamRecord(#", "outcome":{"checks":[{"name":"x","status":"weird"}],"verdict":"inconclusive"}"#)
    let verdictOnly = try #require(unusableChecks.outcome)
    #expect(verdictOnly.checks == nil && !verdictOnly.checksClipped)
    #expect(verdictOnly.verdict == .inconclusive)
}

@Test func oversizedAndUnsafeValuesAreBounded() throws {
    let files = (0..<40).map { "\"dir/file-\($0).swift\"" }.joined(separator: ",")
    let cappedFiles = try #require(try teamRecord(#", "evidence":{"status":"ok","files":[\#(files)]}"#).evidence)
    #expect(cappedFiles.files.count == TeamEvidence.maxFiles)
    #expect(cappedFiles.files.first == "dir/file-0.swift" && cappedFiles.files.last == "dir/file-31.swift")
    #expect(cappedFiles.truncated == nil && cappedFiles.clipped && cappedFiles.isTruncated)

    let longPath = String(repeating: "a", count: 300)
    let dirty = try #require(try teamRecord(#", "evidence":{"status":"ok","files":["src/\#(longPath)","line\nbreak\#u{202E}.swift","src/ok.swift","src/ok.swift"],"truncated":false}"#).evidence)
    #expect(dirty.files.count == 3)
    #expect(dirty.files[0].hasSuffix("…") && dirty.files[0].unicodeScalars.count <= TeamEvidence.maxPath)
    #expect(dirty.files[1] == "line break.swift")
    #expect(dirty.files[2] == "src/ok.swift")
    #expect(dirty.truncated == false && dirty.clipped && dirty.isTruncated)

    let checks = (0..<30).map { "{\"name\":\"check-\($0)\",\"status\":\"passed\"}" }.joined(separator: ",")
    let remaining = (0..<15).map { "\"item-\($0)\"" }.joined(separator: ",")
    let capped = try #require(try teamRecord(#", "outcome":{"checks":[\#(checks)],"remaining":[\#(remaining)]}"#).outcome)
    #expect(capped.checks?.count == TeamOutcome.maxChecks)
    #expect(capped.remaining?.count == TeamOutcome.maxRemaining)
    #expect(capped.checksClipped && capped.remainingClipped && capped.clipped)
}

@Test func sectionSeparatesObservedPathsFromReportedChecks() throws {
    let row = try teamRecord(#", "evidence":{"status":"ok","files":["Sources/Desktop/TeamPanel.swift"],"truncated":true}, "outcome":{"checks":[{"name":"swiftc -parse","status":"passed"},{"name":"cargo test","status":"failed"},{"name":"ui","status":"skipped"}],"remaining":["Sync docs"],"verdict":"changes_requested"}"#)
    let text = try #require(section(row))
    let observed = try #require(text.range(of: L("Изменения за время задания", "File changes during this task")))
    let path = try #require(text.range(of: "Sources/Desktop/TeamPanel.swift"))
    let reported = try #require(text.range(of: L("По отчёту исполнителя", "Reported by the worker")))
    let check = try #require(text.range(of: "swiftc -parse"))
    #expect(observed.lowerBound < path.lowerBound && path.lowerBound < reported.lowerBound && reported.lowerBound < check.lowerBound)
    #expect(text.contains(L("Статус · доступны   ·   1 файл", "Status · available   ·   1 file")))
    #expect(text.contains("  … " + L("список сокращён", "list truncated")))
    #expect(text.contains(L("Ревью · нужны правки", "Review · changes requested")))
    #expect(text.contains(L("Проверки · пройдено 1   ·   ошибок 1   ·   пропущено 1",
                            "Checks · passed 1   ·   failed 1   ·   skipped 1")))
    #expect(text.contains("  ✓ swiftc -parse") && text.contains("  ✗ cargo test") && text.contains("  – ui"))
    #expect(text.contains("  — Sync docs"))
}

@Test func updatedEvidenceOrOutcomeChangesRecordEquality() throws {
    let plain = try teamRecord()
    let withEvidence = try teamRecord(#", "evidence":{"status":"ok","files":["a.swift"]}"#)
    let withOutcome = try teamRecord(#", "outcome":{"checks":[],"remaining":[]}"#)
    #expect(plain != withEvidence && plain != withOutcome && withEvidence != withOutcome)
}

@Test func missingClaimsFormatAsUnknown() throws {
    let unavailable = try #require(try teamRecord(#", "evidence":{"status":"unavailable","files":[]}"#).evidence)
    let observed = try #require(TeamReportDetails.section(evidence: unavailable, outcome: nil, reviewOf: nil, reviewedTurn: nil, revisionFrom: nil))
    #expect(observed.contains(L("Изменения за время задания", "File changes during this task")))
    #expect(observed.contains(L("Статус · недоступны", "Status · unavailable")))
    #expect(!observed.contains("0"))
    #expect(!observed.contains(L("По отчёту исполнителя", "Reported by the worker")))

    let emptyChecks = try #require(try teamRecord(#", "outcome":{"checks":[]}"#).outcome)
    #expect(emptyChecks.verdict == nil && emptyChecks.checks == [] && emptyChecks.remaining == nil)
    let reported = try #require(TeamReportDetails.section(evidence: nil, outcome: emptyChecks, reviewOf: nil, reviewedTurn: nil, revisionFrom: nil))
    #expect(!reported.contains(L("Ревью · ", "Review · ")))
    #expect(reported.contains(L("Проверки · не заявлены", "Checks · none reported")))
    #expect(!reported.contains(L("Осталось", "Remaining")))

    let verdictOnly = try #require(try teamRecord(#", "outcome":{"verdict":"inconclusive"}"#).outcome)
    let unknownChecks = try #require(TeamReportDetails.section(evidence: nil, outcome: verdictOnly, reviewOf: nil, reviewedTurn: nil, revisionFrom: nil))
    #expect(unknownChecks.contains(L("Ревью · нет решения", "Review · inconclusive")))
    #expect(unknownChecks.contains(L("Проверки · не указаны", "Checks · not reported")))

    let nonGit = try #require(try teamRecord(#", "evidence":{"status":"non-git","files":[],"truncated":true}"#).evidence)
    let noGit = try #require(TeamReportDetails.section(evidence: nonGit, outcome: nil, reviewOf: nil, reviewedTurn: nil, revisionFrom: nil))
    #expect(noGit.contains(L("Статус · не Git-папка", "Status · not a Git folder")))
    #expect(noGit.contains("  … " + L("список сокращён", "list truncated")))

    let reviewOnly = try teamRecord(#", "reviewOf":"fedcba9876543210fedcba98","reviewedTurn":3"#)
    #expect(section(reviewOnly) == L("Проверка задания fedcba9876543210fedcba98   ·   ход 3",
                                     "Review of task fedcba9876543210fedcba98   ·   turn 3"))
    let turnOnly = try teamRecord(#", "reviewedTurn":7"#)
    #expect(section(turnOnly) == L("Проверен ход 7", "Reviewed turn 7"))
}
