import Darwin
import Foundation
import Testing
@testable import Desktop

private final class GraphSourceFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GraphSourceTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func write(_ path: String, _ text: String) throws {
        try write(path, data: Data(text.utf8))
    }

    func write(_ path: String, data: Data) throws {
        let target = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: target)
    }
}

private func graphSourceFailure(_ body: () throws -> GraphSource) -> PrismFileError? {
    do {
        _ = try body()
        return nil
    } catch let error as PrismFileError {
        return error
    } catch {
        return nil
    }
}

@Test func graphSourceReadsSnippetAndPathSpecificRecentHistory() throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try prismGitInit(root)
    try prismGitWrite("let value = 0\n", to: root.appendingPathComponent("Sources/App.swift"))
    try prismGitWrite("let other = 0\n", to: root.appendingPathComponent("Other.swift"))
    try prismGitCommitAll(root, message: "initial source")

    for number in 1...7 {
        try prismGitWrite("let value = \(number)\n", to: root.appendingPathComponent("Sources/App.swift"))
        try prismGitCommitAll(root, message: "source change \(number)")
    }
    try prismGitRun(["tag", "source-v7"], in: root)
    try prismGitWrite("let other = 1\n", to: root.appendingPathComponent("Other.swift"))
    try prismGitCommitAll(root, message: "unrelated change")

    let source = try GraphSource.read(root: root, path: "Sources/App.swift")
    #expect(source.code == "let value = 7\n")
    #expect(!source.truncated)
    #expect(source.history.count == 6)
    #expect(source.history.first?.contains("source change 7") == true)
    #expect(source.history.first?.contains("tag: source-v7") == true)
    #expect(source.history.last?.contains("source change 2") == true)
    #expect(!source.history.contains(where: { $0.contains("unrelated change") }))
}

@Test func graphSourceBoundsReadingAndKeepsUTF8ValidAtTheCut() throws {
    let fixture = try GraphSourceFixture()
    let cutBeforeEmoji = String(repeating: "a", count: 64 * 1024 - 2)
    try fixture.write("cut.swift", cutBeforeEmoji + "😀tail")
    let cut = try GraphSource.read(root: fixture.root, path: "cut.swift")
    #expect(cut.truncated)
    #expect(cut.code == cutBeforeEmoji)
    #expect(cut.history.isEmpty)

    let exact = String(repeating: "b", count: 64 * 1024)
    try fixture.write("exact.swift", exact)
    let exactSource = try GraphSource.read(root: fixture.root, path: "exact.swift")
    #expect(!exactSource.truncated)
    #expect(exactSource.code == exact)
}

@Test func graphSourceRejectsTraversalAbsoluteAndUnsafePaths() throws {
    let fixture = try GraphSourceFixture()
    try fixture.write("safe.swift", "let safe = true\n")

    for path in ["", "/etc/passwd", "../outside", "Sources/../safe.swift", "Sources/./safe.swift",
                 "Sources//safe.swift", "Sources/", "Sources\\safe.swift", "safe.swift\0.txt"] {
        #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: path) } == .invalidPath,
                "path: \(path.debugDescription)")
    }
}

@Test func graphSourceRejectsSymlinksAndProtectedOrMissingFiles() throws {
    let fixture = try GraphSourceFixture()
    let outside = FileManager.default.temporaryDirectory
        .appendingPathComponent("GraphSourceOutside-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: outside) }
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let outsideFile = outside.appendingPathComponent("secret.swift")
    try Data("outside\n".utf8).write(to: outsideFile)
    try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("link.swift"),
                                               withDestinationURL: outsideFile)
    try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("linked"),
                                               withDestinationURL: outside)

    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "link.swift") } == .symbolicLink)
    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "linked/secret.swift") } == .symbolicLink)
    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "missing.swift") } == .notFound)

    try fixture.write("Sources/safe.swift", "let safe = true\n")
    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "Sources") } == .notRegularFile)

    for path in [".env", ".hidden/source.swift", "secrets.json", "config/service-account.json",
                 "cert.pem", "signing.p12", "private.key"] {
        try fixture.write(path, "sensitive\n")
        #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: path) } == .accessDenied,
                "path: \(path)")
    }
}

@Test func graphSourceRejectsBinaryAndInvalidUTF8() throws {
    let fixture = try GraphSourceFixture()
    try fixture.write("nul.txt", data: Data([0x61, 0x00, 0x62]))
    try fixture.write("invalid.txt", data: Data([0x61, 0x80, 0x62]))
    try fixture.write("image.png", data: Data([0x89, 0x50, 0x4E, 0x47]))
    try fixture.write("control.txt", data: Data([0x61, 0x01, 0x62]))

    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "nul.txt") } == .binaryFile)
    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "invalid.txt") } == .invalidUTF8)
    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "image.png") } == .binaryFile)
    #expect(graphSourceFailure { try GraphSource.read(root: fixture.root, path: "control.txt") } == .binaryFile)
}

@Test func graphSourceHistoryDoesNotRunProjectConfiguredExecutables() throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try prismGitInit(root)
    try prismGitWrite("let value = 1\n", to: root.appendingPathComponent("App.swift"))
    try prismGitCommitAll(root, message: "initial")

    let marker = root.appendingPathComponent("executed")
    let script = root.appendingPathComponent("repo-executable.sh")
    try prismGitWrite("#!/bin/sh\n/usr/bin/touch \"\(marker.path)\"\nexit 0\n", to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let hooks = root.appendingPathComponent("hooks", isDirectory: true)
    try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)

    try prismGitRun(["config", "core.fsmonitor", script.path], in: root)
    try prismGitRun(["config", "core.hooksPath", hooks.path], in: root)
    try prismGitRun(["config", "filter.repo.clean", script.path], in: root)
    try prismGitRun(["config", "log.showSignature", "true"], in: root)
    try prismGitRun(["config", "gpg.program", script.path], in: root)

    let source = try GraphSource.read(root: root, path: "App.swift")
    #expect(source.code == "let value = 1\n")
    #expect(source.history.count == 1)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func graphSourceReadsConcurrentLocalGitHistory() async throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    try prismGitInit(root)
    try prismGitWrite("let value = 1\n", to:root.appendingPathComponent("App.swift"))
    try prismGitCommitAll(root, message:"parallel local history")
    try await withThrowingTaskGroup(of:[String].self) { group in
        for _ in 0..<8 {
            group.addTask { try GraphSource.read(root:root, path:"App.swift").history }
        }
        for try await history in group {
            #expect(history.count == 1)
            #expect(history.first?.contains("parallel local history") == true)
        }
    }
}
