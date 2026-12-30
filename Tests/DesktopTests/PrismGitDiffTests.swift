import Foundation
import Testing
@testable import Desktop

@Test func prismGitDiffParserNumbersAdditionsDeletionsAndTrickyContent() {
    let text = #"""
    diff --git a/file.txt b/file.txt
    index 1111111..2222222 100644
    --- a/file.txt
    +++ b/file.txt
    @@ -1,3 +1,4 @@ optional heading
     line one
    -old
    +new
    ++plus
     tail
    @@ -10 +11 @@
    -last
    +-- dashed content
    \ No newline at end of file
    """#
    let diff = PrismGitDiffParser.parse(text)
    #expect(diff.additions == 3)
    #expect(diff.deletions == 2)
    #expect(!diff.isBinary && !diff.truncated)
    let matches25 = diff.lines.contains(where: { $0.kind == .fileHeader && $0.text.hasPrefix("diff --git ") })
    #expect(matches25)
    let matches26 = diff.lines.contains(where: { $0.kind == .hunkHeader && $0.text.hasPrefix("@@ -1,3 +1,4 @@") })
    #expect(matches26)

    let context = diff.lines.first(where: { $0.kind == .context && $0.text == "line one" })
    #expect(context?.oldNumber == 1 && context?.newNumber == 1)
    let deletion = diff.lines.first(where: { $0.kind == .deletion && $0.text == "old" })
    #expect(deletion?.oldNumber == 2 && deletion?.newNumber == nil)
    let addition = diff.lines.first(where: { $0.kind == .addition && $0.text == "new" })
    #expect(addition?.oldNumber == nil && addition?.newNumber == 2)
    let plus = diff.lines.first(where: { $0.kind == .addition && $0.text == "+plus" })
    #expect(plus?.newNumber == 3)
    let tail = diff.lines.first(where: { $0.kind == .context && $0.text == "tail" })
    #expect(tail?.oldNumber == 3 && tail?.newNumber == 4)
    let dashed = diff.lines.first(where: { $0.kind == .addition && $0.text == "-- dashed content" })
    #expect(dashed?.newNumber == 11)
    let matches40 = diff.lines.contains(where: { $0.kind == .noNewline && $0.text.hasPrefix("\\") })
    #expect(matches40)
    let matches41 = !diff.lines.contains(where: { $0.kind == .meta && $0.text == "--- a/file.txt" && $0.oldNumber != nil })
    #expect(matches41)
}

@Test func prismGitDiffParserPreservesRowsAcrossLargeMixedLineEndings() throws {
    let count = 20_000
    let context = "e\u{301} 👩‍💻"
    let block = " \(context)\r\n-старое\r\n+новое\n\n"
    var data = Data("@@ -7,\(3 * count) +9,\(3 * count + 1) @@\n".utf8)
    data.append(contentsOf: String(repeating: block, count: count).utf8)
    // A byte limit can cut the last character in the middle of a UTF-8 sequence.
    data.append(contentsOf: [0x2b, 0xe2, 0x82])
    let diff = PrismGitDiffParser.parse(data, truncated: true)
    try #require(diff.lines.count == 4 * count + 3)
    #expect(diff.additions == count + 1 && diff.deletions == count)
    #expect(diff.lines[1].text.utf8.elementsEqual(context.utf8))
    #expect(diff.lines[2].text == "старое")
    #expect(diff.lines[3].text == "новое")
    let empty = diff.lines[4 * count]
    #expect(empty.kind == .context && empty.text.isEmpty)
    #expect(empty.oldNumber == 7 + 3 * count - 1 && empty.newNumber == 9 + 3 * count - 1)
    let last = diff.lines[4 * count + 1]
    #expect(last.kind == .addition && last.newNumber == 9 + 3 * count)
    #expect(last.text == "\u{fffd}")
    #expect(diff.truncated && diff.lines.last?.kind == .note)
}

@Test func prismGitDiffParserKeepsContentLinesThatLookLikeHeaders() {
    let text = #"""
    diff --git a/odd.txt b/odd.txt
    --- a/odd.txt
    +++ b/odd.txt
    @@ -1 +1 @@
    --- looks like a header
    +++ also looks like a header
    """#
    let diff = PrismGitDiffParser.parse(text)
    #expect(diff.deletions == 1 && diff.additions == 1)
    let matches55 = diff.lines.contains(where: { $0.kind == .deletion && $0.text == "-- looks like a header" && $0.oldNumber == 1 })
    #expect(matches55)
    let matches56 = diff.lines.contains(where: { $0.kind == .addition && $0.text == "++ also looks like a header" && $0.newNumber == 1 })
    #expect(matches56)
}

@Test func prismGitDiffParserHandlesBinaryCombinedAndTruncation() {
    let binary = PrismGitDiffParser.parse("""
    diff --git a/bin.dat b/bin.dat
    index 1111111..2222222 100644
    Binary files a/bin.dat and b/bin.dat differ
    """)
    #expect(binary.isBinary)
    #expect(binary.lines.contains(where: { $0.kind == .binary }))

    let combined = PrismGitDiffParser.parse("""
    diff --cc conflict.txt
    index 1111111,2222222..3333333
    --- a/conflict.txt
    +++ b/conflict.txt
    @@@ -1,2 -1,2 +1,2 @@@
    ++both
     common
    """)
    #expect(combined.additions == 1)
    let matches78 = combined.lines.contains(where: { $0.kind == .hunkHeader && $0.text.hasPrefix("@@@") })
    #expect(matches78)

    let truncated = PrismGitDiffParser.parse("""
    diff --git a/a.txt b/a.txt
    --- a/a.txt
    +++ b/a.txt
    @@ -1 +1 @@
    -a
    +b
    """, truncated: true)
    #expect(truncated.truncated)
    #expect(truncated.lines.last?.kind == .note)
}

@Test func prismGitSyntheticUntrackedDiffCoversTextBinaryEmptySymlinkAndLimit() throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    try prismGitWrite("один\nдва\n", to: root.appendingPathComponent("новый файл.txt"))
    let text = PrismGitDiffBuilder.untrackedDiff(repositoryRoot: root, path: "новый файл.txt", maxBytes: 1024)
    #expect(text.additions == 2 && text.deletions == 0 && !text.isBinary && !text.truncated)
    let matches99 = text.lines.contains(where: { $0.kind == .addition && $0.newNumber == 1 && $0.text == "один" })
    #expect(matches99)
    let matches100 = text.lines.contains(where: { $0.kind == .addition && $0.newNumber == 2 && $0.text == "два" })
    #expect(matches100)

    try prismGitWrite("", to: root.appendingPathComponent("empty.txt"))
    let empty = PrismGitDiffBuilder.untrackedDiff(repositoryRoot: root, path: "empty.txt", maxBytes: 1024)
    #expect(empty.lines.contains(where: { $0.kind == .note }))

    try prismGitWrite(Data([0, 1, 2, 3]), to: root.appendingPathComponent("binary.dat"))
    let binary = PrismGitDiffBuilder.untrackedDiff(repositoryRoot: root, path: "binary.dat", maxBytes: 1024)
    let matches108 = binary.isBinary && binary.lines.contains(where: { $0.kind == .binary })
    #expect(matches108)

    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path,
                                               withDestinationPath: "target.txt")
    let link = PrismGitDiffBuilder.untrackedDiff(repositoryRoot: root, path: "link", maxBytes: 1024)
    #expect(link.additions == 1)
    let matches114 = link.lines.contains(where: { $0.kind == .addition && $0.text == "target.txt" })
    #expect(matches114)

    try prismGitWrite("abcdefghij", to: root.appendingPathComponent("long.txt"))
    let limited = PrismGitDiffBuilder.untrackedDiff(repositoryRoot: root, path: "long.txt", maxBytes: 4)
    #expect(limited.truncated)
    let matches119 = limited.additions == 1 && limited.lines.contains(where: { $0.kind == .addition && $0.text == "abcd" })
    #expect(matches119)
    #expect(limited.lines.contains(where: { $0.kind == .note }))

    let missing = PrismGitDiffBuilder.untrackedDiff(repositoryRoot: root, path: "missing.txt", maxBytes: 1024)
    #expect(missing.lines.contains(where: { $0.kind == .note }))
}

@Test func prismGitReviewKeepsMarksForUnchangedFilesAndResetsEditedOnes() {
    let root = URL(fileURLWithPath: "/tmp/prism-review-test", isDirectory: true)
    let branch = PrismGitBranch(name: "main", isDetached: false, oid: nil, upstream: nil, ahead: 0, behind: 0)
    func change(staged: String?, unstaged: String?) -> PrismGitChange {
        PrismGitChange(path: "a.txt", originalPath: nil, staged: .modified, unstaged: .modified,
                       isUnmerged: false, stagedSignature: staged, unstagedSignature: unstaged)
    }
    func snapshot(_ change: PrismGitChange) -> PrismGitSnapshot {
        PrismGitSnapshot(repositoryRoot: root, projectRoot: root,
                         gitDirectory: root.appendingPathComponent(".git"),
                         watchPaths: [root.path], branch: branch, changes: [change],
                         commits: [], historyNote: nil, filterDrivers: [])
    }

    var state = PrismGitReviewState()
    let first = snapshot(change(staged: "S1", unstaged: "W1"))
    state.toggle(side: .staged, path: "a.txt", signature: "S1")
    state.toggle(side: .unstaged, path: "a.txt", signature: "W1")
    #expect(state.isViewed(side: .staged, path: "a.txt", signature: "S1"))
    #expect(state.isViewed(side: .unstaged, path: "a.txt", signature: "W1"))

    state.reconcile(with: first)
    #expect(state.viewed.count == 2)

    // An agent changes only the working copy: the staged mark is kept and
    // the unstaged mark is dropped because that exact change was replaced.
    state.reconcile(with: snapshot(change(staged: "S1", unstaged: "W2")))
    #expect(state.isViewed(side: .staged, path: "a.txt", signature: "S1"))
    #expect(!state.isViewed(side: .unstaged, path: "a.txt", signature: "W2"))
    #expect(state.isViewed(side: .unstaged, path: "a.txt", signature: "W1") == false)

    state.reconcile(with: snapshot(change(staged: "S2", unstaged: "W2")))
    #expect(state.viewed.isEmpty)
    state.reconcile(with: nil)
    #expect(state.viewed.isEmpty)
}
