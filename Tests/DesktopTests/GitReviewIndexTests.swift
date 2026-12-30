import Foundation
import Testing
@testable import Desktop

@MainActor
@Test func prismGitPanelRefreshesUnstagedDiffWhenIndexChanges() async throws {
    let fixture = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: fixture) }
    let root = fixture.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try prismGitMakeRepo(root)
    let blobDirectory = fixture.appendingPathComponent("blobs", isDirectory: true)
    try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)

    func stageBlob(_ contents: String) throws {
        let file = blobDirectory.appendingPathComponent(UUID().uuidString)
        try prismGitWrite(contents, to: file)
        let oid = String(decoding: try prismGitRun(["hash-object", "-w", file.path], in: root),
                         as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        try prismGitRun(["update-index", "--cacheinfo", "100644", oid, "a.txt"], in: root)
    }

    try prismGitWrite("three\n", to: root.appendingPathComponent("a.txt"))
    try stageBlob("two\n")

    let panel = PrismGitPanel(project: Project(root, color: 0))
    panel.autoWatch = false
    await panel.waitForPendingWork()
    panel.selectFile(path: "a.txt", side: .unstaged)
    await panel.waitForPendingWork()
    #expect(panel.displayedDiff.lines.contains(where: { $0.kind == .deletion && $0.text == "two" }))
    #expect(panel.displayedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "three" }))
    let firstSignature = panel.snapshot?.changes.first(where: { $0.path == "a.txt" })?.unstagedSignature
    panel.toggleViewed(side: .unstaged, path: "a.txt")
    #expect(panel.isViewed(side: .unstaged, path: "a.txt"))

    try stageBlob("alpha\n")
    panel.refresh()
    await panel.waitForPendingWork()
    #expect(panel.snapshot?.changes.first(where: { $0.path == "a.txt" })?.unstagedSignature != firstSignature)
    #expect(panel.displayedDiff.lines.contains(where: { $0.kind == .deletion && $0.text == "alpha" }))
    #expect(panel.displayedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "three" }))
    #expect(!panel.displayedDiff.lines.contains(where: { $0.kind == .deletion && $0.text == "two" }))
    #expect(!panel.isViewed(side: .unstaged, path: "a.txt"))
}
