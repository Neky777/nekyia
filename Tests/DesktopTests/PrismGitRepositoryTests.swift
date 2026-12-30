import Foundation
import Testing
@testable import Desktop

@Test func prismGitRepositoryReadsBranchStatusKindsRenamesAndCommitPatch() throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try prismGitInit(root)
    for (name, text) in [("a.txt", "one\n"), ("b.txt", "b\n"), ("c.txt", "c\n"),
                         ("del.txt", "d\n"), ("staged-del.txt", "sd\n"), ("stage.txt", "s\n")] {
        try prismGitWrite(text, to: root.appendingPathComponent(name))
    }
    try prismGitCommitAll(root, message: "initial")

    try prismGitWrite("one\ntwo\n", to: root.appendingPathComponent("a.txt"))
    try prismGitWrite("b changed\n", to: root.appendingPathComponent("b.txt"))
    try prismGitRun(["add", "b.txt"], in: root)
    try prismGitRun(["mv", "c.txt", "c2.txt"], in: root)
    try FileManager.default.removeItem(at: root.appendingPathComponent("del.txt"))
    try prismGitRun(["rm", "-q", "staged-del.txt"], in: root)
    try prismGitWrite("fresh\n", to: root.appendingPathComponent("staged-new.txt"))
    try prismGitRun(["add", "staged-new.txt"], in: root)
    try prismGitWrite("untracked\n", to: root.appendingPathComponent("new.txt"))

    let repository = prismGitRepository(root)
    let snapshot = try repository.loadSnapshot()
    #expect(snapshot.branch.name == "main")
    #expect(!snapshot.branch.isDetached)
    #expect(snapshot.branch.oid?.count == 40 || snapshot.branch.oid?.count == 64)
    #expect(snapshot.commits.count == 1)
    #expect(snapshot.commits.first?.subject == "initial")
    #expect(snapshot.stagedCount == 4)
    #expect(snapshot.unstagedCount == 3)

    func change(_ path: String) throws -> PrismGitChange {
        guard let found = snapshot.changes.first(where: { $0.path == path }) else {
            throw PrismGitTestSupportError(message: "missing change for \(path)")
        }
        return found
    }
    let a = try change("a.txt")
    #expect(a.staged == nil && a.unstaged == .modified)
    let b = try change("b.txt")
    #expect(b.staged == .modified && b.unstaged == nil)
    let renamed = try change("c2.txt")
    #expect(renamed.staged == .renamed && renamed.originalPath == "c.txt")
    let deleted = try change("del.txt")
    #expect(deleted.staged == nil && deleted.unstaged == .deleted)
    let stagedDeleted = try change("staged-del.txt")
    #expect(stagedDeleted.staged == .deleted && stagedDeleted.unstaged == nil)
    let added = try change("staged-new.txt")
    #expect(added.staged == .added && added.unstaged == nil)
    let untracked = try change("new.txt")
    #expect(untracked.staged == nil && untracked.unstaged == .untracked)

    let unstagedDiff = try repository.loadDiff(snapshot: snapshot,
                                               selection: .file(.unstaged, "a.txt"))
    #expect(unstagedDiff.additions == 1 && unstagedDiff.deletions == 0)
    let matches58 = unstagedDiff.lines.contains(where: { $0.kind == .context && $0.text == "one" && $0.oldNumber == 1 && $0.newNumber == 1 })
    #expect(matches58)
    let matches59 = unstagedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "two" && $0.newNumber == 2 })
    #expect(matches59)

    let stagedDiff = try repository.loadDiff(snapshot: snapshot,
                                             selection: .file(.staged, "b.txt"))
    #expect(stagedDiff.additions == 1 && stagedDiff.deletions == 1)
    let matches66 = stagedDiff.lines.contains(where: { $0.kind == .deletion && $0.text == "b" })
    #expect(matches66)
    let matches65 = stagedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "b changed" })
    #expect(matches65)

    let renameDiff = try repository.loadDiff(snapshot: snapshot,
                                             selection: .file(.staged, "c2.txt"))
    let matches69 = renameDiff.lines.contains(where: { $0.kind == .meta && $0.text.contains("rename from c.txt") })
    #expect(matches69)
    let matches70 = renameDiff.lines.contains(where: { $0.kind == .meta && $0.text.contains("rename to c2.txt") })
    #expect(matches70)

    let deletedDiff = try repository.loadDiff(snapshot: snapshot,
                                              selection: .file(.unstaged, "del.txt"))
    #expect(deletedDiff.deletions == 1 && deletedDiff.additions == 0)
    let matches75 = deletedDiff.lines.contains(where: { $0.kind == .deletion && $0.text == "d" && $0.oldNumber == 1 })
    #expect(matches75)

    let newFileDiff = try repository.loadDiff(snapshot: snapshot,
                                              selection: .file(.staged, "staged-new.txt"))
    #expect(newFileDiff.additions == 1)
    let matches80 = newFileDiff.lines.contains(where: { $0.kind == .addition && $0.text == "fresh" && $0.newNumber == 1 })
    #expect(matches80)

    let synthetic = try repository.loadDiff(snapshot: snapshot,
                                            selection: .file(.unstaged, "new.txt"))
    #expect(synthetic.additions == 1)
    let matches85 = synthetic.lines.contains(where: { $0.kind == .addition && $0.text == "untracked" && $0.newNumber == 1 })
    #expect(matches85)

    let commitHash = try #require(snapshot.commits.first?.hash)
    let patch = try repository.loadDiff(snapshot: snapshot, selection: .commit(commitHash))
    #expect(patch.additions > 0)
    let matches90 = patch.lines.contains(where: { $0.kind == .meta && $0.text.hasPrefix("commit ") })
    #expect(matches90)
    let matches91 = patch.lines.contains(where: { $0.kind == .fileHeader && $0.text.hasPrefix("diff --git ") })
    #expect(matches91)
    let matches92 = patch.lines.contains(where: { $0.kind == .addition && $0.text == "one" && $0.newNumber == 1 })
    #expect(matches92)

    do {
        _ = try repository.loadDiff(snapshot: snapshot, selection: .commit("not-a-hash"))
        Issue.record("invalid revision must be rejected")
    } catch let error as PrismGitError {
        #expect(error == .invalidRevision)
    }

    try prismGitRun(["checkout", "-q", "--detach", "HEAD"], in: root)
    let detached = try repository.loadSnapshot()
    #expect(detached.branch.isDetached)
    #expect(detached.branch.displayName.hasPrefix("HEAD"))
}

@Test func prismGitRepositoryIsReadOnlyAndDisablesFiltersDiffFsmonitorAndTextconv() throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try prismGitInit(repo)

    let filterMarker = root.appendingPathComponent("filter.invoked")
    let externalMarker = root.appendingPathComponent("external.invoked")
    let textconvMarker = root.appendingPathComponent("textconv.invoked")
    let fsmonitorMarker = root.appendingPathComponent("fsmonitor.invoked")
    let filterScript = root.appendingPathComponent("filter.sh")
    let externalScript = root.appendingPathComponent("external.sh")
    let textconvScript = root.appendingPathComponent("textconv.sh")
    let fsmonitorScript = root.appendingPathComponent("fsmonitor.sh")

    try prismGitCreateScript(filterScript, content: "#!/bin/sh\nprintf x >> '\(filterMarker.path)'\nexec cat\n")
    try prismGitCreateScript(externalScript, content: "#!/bin/sh\nprintf x >> '\(externalMarker.path)'\nexit 0\n")
    try prismGitCreateScript(textconvScript, content: "#!/bin/sh\nprintf x >> '\(textconvMarker.path)'\ncat \"$1\"\n")
    try prismGitCreateScript(fsmonitorScript, content: "#!/bin/sh\nprintf x >> '\(fsmonitorMarker.path)'\nexit 1\n")

    try prismGitWrite("*.txt filter=evil diff=evil\n", to: repo.appendingPathComponent(".gitattributes"))
    try prismGitWrite("old\n", to: repo.appendingPathComponent("tracked.txt"))
    try prismGitRun(["config", "filter.evil.clean", filterScript.path], in: repo)
    try prismGitRun(["config", "filter.evil.smudge", filterScript.path], in: repo)
    try prismGitRun(["add", "-A"], in: repo)
    try prismGitRun(["commit", "-q", "-m", "initial"], in: repo)
    try prismGitRun(["config", "filter.evil.process", filterScript.path], in: repo)
    try prismGitRun(["config", "diff.evil.textconv", textconvScript.path], in: repo)
    try prismGitRun(["config", "diff.external", externalScript.path], in: repo)
    try prismGitRun(["config", "core.fsmonitor", fsmonitorScript.path], in: repo)
    for marker in [filterMarker, externalMarker, textconvMarker, fsmonitorMarker] {
        try? FileManager.default.removeItem(at: marker)
    }

    try prismGitWrite("new\n", to: repo.appendingPathComponent("tracked.txt"))
    let beforeFiles = try prismGitFileTree(repo)
    let beforeIndexDate = prismGitModificationDate(repo.appendingPathComponent(".git/index"))

    let repository = prismGitRepository(repo)
    let snapshot = try repository.loadSnapshot()
    #expect(snapshot.filterDrivers.contains("evil"))
    let change = try #require(snapshot.changes.first(where: { $0.path == "tracked.txt" }))
    #expect(change.unstaged == .modified)
    let diff = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, "tracked.txt"))
    #expect(diff.additions == 1 && diff.deletions == 1)
    let matches164 = diff.lines.contains(where: { $0.kind == .addition && $0.text == "new" })
    #expect(matches164)
    let commit = try #require(snapshot.commits.first)
    let patch = try repository.loadDiff(snapshot: snapshot, selection: .commit(commit.hash))
    #expect(patch.additions >= 1)

    for marker in [filterMarker, externalMarker, textconvMarker, fsmonitorMarker] {
        #expect(!FileManager.default.fileExists(atPath: marker.path),
                "helper must not be executed: \(marker.lastPathComponent)")
    }
    let afterFiles = try prismGitFileTree(repo)
    let afterIndexDate = prismGitModificationDate(repo.appendingPathComponent(".git/index"))
    #expect(beforeFiles == afterFiles)
    #expect(beforeIndexDate == afterIndexDate)
    #expect(try String(contentsOf: repo.appendingPathComponent("tracked.txt"), encoding: .utf8) == "new\n")
}

@Test func prismGitRepositoryHandlesSpecialNamesBinaryAndLinkedWorktrees() throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let repo = root.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try prismGitInit(repo)

    let special = "папка с пробелом/файл \"кавычки\" \t tab.txt"
    let dash = "-странный.txt"
    let newlineName = "строка\nперенос.txt"
    let binaryName = "bin.dat"
    try prismGitWrite("old\n", to: repo.appendingPathComponent(special))
    try prismGitWrite("dash old\n", to: repo.appendingPathComponent(dash))
    try prismGitWrite("nl old\n", to: repo.appendingPathComponent(newlineName))
    try prismGitWrite(Data([0, 1, 2, 3]), to: repo.appendingPathComponent(binaryName))
    try prismGitCommitAll(repo, message: "special initial")

    try prismGitWrite("new\n", to: repo.appendingPathComponent(special))
    try prismGitWrite("dash new\n", to: repo.appendingPathComponent(dash))
    try prismGitWrite("nl new\n", to: repo.appendingPathComponent(newlineName))
    try prismGitWrite(Data([0, 9, 8, 7]), to: repo.appendingPathComponent(binaryName))
    let untrackedNewline = "новый\nфайл.txt"
    try prismGitWrite("fresh\n", to: repo.appendingPathComponent(untrackedNewline))
    try prismGitWrite(Data([0, 5, 6]), to: repo.appendingPathComponent("new.bin"))

    let repository = prismGitRepository(repo)
    let snapshot = try repository.loadSnapshot()
    let paths = Set(snapshot.changes.map(\.path))
    #expect(paths.contains(special))
    #expect(paths.contains(dash))
    #expect(paths.contains(newlineName))
    #expect(paths.contains(untrackedNewline))
    #expect(paths.contains("new.bin"))

    let specialDiff = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, special))
    let matches204 = specialDiff.lines.contains(where: { $0.kind == .deletion && $0.text == "old" })
    #expect(matches204)
    let matches205 = specialDiff.lines.contains(where: { $0.kind == .addition && $0.text == "new" })
    #expect(matches205)

    let dashDiff = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, dash))
    let matches208 = dashDiff.lines.contains(where: { $0.kind == .addition && $0.text == "dash new" })
    #expect(matches208)

    let newlineDiff = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, newlineName))
    let matches211 = newlineDiff.lines.contains(where: { $0.kind == .addition && $0.text == "nl new" })
    #expect(matches211)

    let untrackedDiff = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, untrackedNewline))
    let matches214 = untrackedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "fresh" })
    #expect(matches214)

    let binaryDiff = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, binaryName))
    #expect(binaryDiff.isBinary)
    #expect(binaryDiff.lines.contains(where: { $0.kind == .binary }))

    let untrackedBinary = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, "new.bin"))
    #expect(untrackedBinary.isBinary)
    #expect(untrackedBinary.lines.contains(where: { $0.kind == .binary }))

    // A linked worktree is an independent read-only target with its own branch.
    let main = root.appendingPathComponent("main", isDirectory: true)
    try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
    try prismGitMakeRepo(main)
    let worktree = root.appendingPathComponent("worktree", isDirectory: true)
    try prismGitRun(["worktree", "add", "-q", "-b", "review", worktree.path, "HEAD"], in: main)
    try prismGitWrite("changed in worktree\n", to: worktree.appendingPathComponent("a.txt"))
    try prismGitWrite("new in worktree\n", to: worktree.appendingPathComponent("new.txt"))

    let mainRepository = prismGitRepository(main)
    let worktreeRepository = prismGitRepository(worktree)
    let mainSnapshot = try mainRepository.loadSnapshot()
    let worktreeSnapshot = try worktreeRepository.loadSnapshot()
    #expect(mainSnapshot.branch.name == "main")
    #expect(mainSnapshot.changes.isEmpty)
    #expect(worktreeSnapshot.branch.name == "review")
    #expect(Set(worktreeSnapshot.changes.map(\.path)) == ["a.txt", "new.txt"])
    let worktreePath = worktree.resolvingSymlinksInPath().standardizedFileURL.path
    #expect(worktreeSnapshot.watchPaths.contains(where: {
        URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path == worktreePath
    }))
    let matches261 = worktreeSnapshot.watchPaths.contains(where: { $0.contains("/main/.git") })
    #expect(matches261)
    let worktreeDiff = try worktreeRepository.loadDiff(snapshot: worktreeSnapshot,
                                                      selection: .file(.unstaged, "a.txt"))
    let matches248 = worktreeDiff.lines.contains(where: { $0.kind == .deletion && $0.text == "one" })
    #expect(matches248)
    let matches249 = worktreeDiff.lines.contains(where: { $0.kind == .addition && $0.text == "changed in worktree" })
    #expect(matches249)
    let worktreeUntracked = try worktreeRepository.loadDiff(snapshot: worktreeSnapshot,
                                                           selection: .file(.unstaged, "new.txt"))
    let matches252 = worktreeUntracked.lines.contains(where: { $0.kind == .addition && $0.text == "new in worktree" })
    #expect(matches252)
}

@Test func prismGitOutputAndTimeAreBounded() throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let repo = root.appendingPathComponent("repo", isDirectory: true)
    try prismGitMakeRepo(repo)
    let body = (0..<180).map { "line \($0)\n" }.joined()
    try prismGitWrite(body, to: repo.appendingPathComponent("a.txt"))
    try prismGitCommitAll(repo, message: "long")
    try prismGitWrite("changed first line\n", to: repo.appendingPathComponent("a.txt"))

    let limits = PrismGitLimits(commandTimeout: 4, configTimeout: 2, outputLimit: 512,
                                stderrLimit: 1024, configOutputLimit: 4096,
                                historyLimit: 10, untrackedFileLimit: 12)
    let repository = prismGitRepository(repo, limits: limits)
    let snapshot = try repository.loadSnapshot()
    let diff = try repository.loadDiff(snapshot: snapshot, selection: .file(.unstaged, "a.txt"))
    #expect(diff.truncated)
    #expect(diff.lines.contains(where: { $0.kind == .note }))

    let longUntracked = String(repeating: "x", count: 64)
    try prismGitWrite(longUntracked, to: repo.appendingPathComponent("long-untracked.txt"))
    let refreshed = try repository.loadSnapshot()
    let untracked = try repository.loadDiff(snapshot: refreshed,
                                            selection: .file(.unstaged, "long-untracked.txt"))
    #expect(untracked.truncated)
    let matches282 = untracked.lines.contains(where: { $0.kind == .addition && $0.text.count == 12 })
    #expect(matches282)
    #expect(untracked.lines.contains(where: { $0.kind == .note }))

    let yes = PrismGitRunner(executable: URL(fileURLWithPath: "/usr/bin/yes"),
                             outputLimit: 128, stderrLimit: 128)
    let yesResult = try yes.run(["x"], at: root, timeout: 2)
    #expect(yesResult.truncated)
    #expect(yesResult.stdout.count <= 128)

    let sleeper = PrismGitRunner(executable: URL(fileURLWithPath: "/bin/sleep"))
    let start = Date()
    let timed = try sleeper.run(["5"], at: root, timeout: 0.2)
    #expect(timed.timedOut)
    #expect(timed.stdout.isEmpty)
    #expect(Date().timeIntervalSince(start) < 3)

    let missing = root.appendingPathComponent("missing-folder", isDirectory: true)
    let missingRepository = prismGitRepository(missing)
    do {
        _ = try missingRepository.loadSnapshot()
        Issue.record("missing folder must throw")
    } catch let error as PrismGitError {
        if case .missingFolder = error { } else { Issue.record("wrong error \(error)") }
    }

    let plain = root.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    do {
        _ = try prismGitRepository(plain).loadSnapshot()
        Issue.record("plain folder must not be a repository")
    } catch let error as PrismGitError {
        #expect(error == .notRepository)
    }
}
