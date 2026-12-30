import AppKit
import Foundation
import Testing
@testable import Desktop

// MARK: - Fixtures

private final class TempFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFilesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func write(_ path: String, _ string: String) throws -> URL {
        try write(path, data: Data(string.utf8))
    }

    @discardableResult
    func write(_ path: String, data: Data) throws -> URL {
        let target = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target)
        return target
    }

    func makeDirectory(_ path: String) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(path), withIntermediateDirectories: true)
    }
}

private func failure<T>(_ body: () throws -> T) -> PrismFileError? {
    do {
        _ = try body()
        return nil
    } catch let error as PrismFileError {
        return error
    } catch {
        return nil
    }
}

private final class RaceBackend: PrismFileBackend, @unchecked Sendable {
    let rootPath = "/virtual"
    let fixed = PrismFileRevision(digest: String(repeating: "a", count: 64), byteCount: 4)
    var writes = 0
    var lastExpected: PrismFileRevision?
    var lastText: String?

    func list(_ path: String) throws -> PrismFileListing { PrismFileListing() }
    func read(_ path: String) throws -> PrismLoadedDocument {
        PrismLoadedDocument(text: "one\n", format: PrismTextFormat(), revision: fixed)
    }
    func revision(_ path: String) throws -> PrismFileRevision { fixed }
    func write(_ path: String, text: String, format: PrismTextFormat, expected: PrismFileRevision?) throws -> PrismFileRevision {
        writes += 1
        lastExpected = expected
        lastText = text
        throw PrismFileError.conflict
    }
    func search(_ query: String, limit: Int) throws -> PrismFileSearchListing { PrismFileSearchListing() }
}

// MARK: - Paths and project isolation

@Test func prismFilesPathsRejectTraversalAbsoluteAndControlCharacters() throws {
    #expect(try PrismFilePath.validate("Sources/App/main.swift") == ["Sources", "App", "main.swift"])
    #expect(try PrismFilePath.validate("README.md") == ["README.md"])
    let bad = ["", "/etc/passwd", "../secret", "a/../b", "./a", "a/./b", "a//b", "a/",
               "a\\b", "a\0b", "a\nb", ".", "..", String(repeating: "a", count: 256)]
    for path in bad {
        #expect(failure { try PrismFilePath.validate(path) } == .invalidPath, "path: \(path.debugDescription)")
    }
    #expect(PrismFilePath.parent(of: "Sources/App/main.swift") == "Sources/App")
    #expect(PrismFilePath.parent(of: "README.md") == nil)
    #expect(PrismFilePath.join("Sources", "main.swift") == "Sources/main.swift")
    #expect(PrismFilePath.join("", "README.md") == "README.md")
    #expect(PrismFilePath.depth("a/b/c") == 3 && PrismFilePath.depth("") == 0)
}

@Test func prismFilesBackendKeepsStationPathsOutOfLocalStorage() throws {
    let folder = try TempFolder()
    let local = Project(folder.url, color: 0)
    let backend = try PrismFileBackendFactory.make(for: local).get()
    #expect(backend is PrismLocalFileBackend)
    #expect(backend.rootPath.hasSuffix(folder.url.lastPathComponent))

    let remoteTarget = RemoteTarget(host: "dev@example", architecture: "aarch64", agents: [.zsh])
    let remote = Project(folder.url, color: 0, remote: remoteTarget)
    #expect(failure { try PrismFileBackendFactory.make(for: remote).get() } == .remoteUnsupported)

    let link = StationLink(target: "dev@example", project: "p_abc123", session: "s_abc123",
                           path: "/repo", name: "demo", identity: "42")
    let station = link.makeProject(title: "Demo", color: 0)
    let service = try PrismFileBackendFactory.make(for: station).get()
    #expect((service as? StationWorkspace)?.link == link)
    #expect(service.rootPath == link.path)
    var invalid = station
    invalid.remote = nil
    #expect(failure { try PrismFileBackendFactory.make(for: invalid).get() } == .remoteUnsupported)
    #expect(failure { try PrismLocalFileBackend(root: folder.url.appendingPathComponent("missing")) } == .unavailableRoot)
}

// MARK: - Local backend: reading, listing, symlinks

@Test func prismFilesListingSkipsSymlinksIgnoredFoldersAndReadsSafeText() throws {
    let outside = try TempFolder()
    let secret = try outside.write("secret.txt", "outside\n")
    try outside.makeDirectory("dir")
    let outsideDir = outside.url.appendingPathComponent("dir", isDirectory: true)
    let folder = try TempFolder()
    try folder.write("README.md", "# Demo\n")
    try folder.write("Sources/App/main.swift", "print(\"hi\")\n")
    try folder.write("image.bin", data: Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]))
    try folder.write("bad.txt", data: Data([0xFF, 0xFE, 0xFD]))
    try folder.write(".DS_Store", data: Data([0x00, 0x01]))
    try folder.write(".git/config", "[core]\n")
    try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("link.txt"), withDestinationURL: secret)
    try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("dirlink"), withDestinationURL: outsideDir)

    let backend = try PrismLocalFileBackend(root: folder.url)
    let root = try backend.list("")
    #expect(root.entries.map(\.name) == ["Sources", "bad.txt", "image.bin", "README.md"])
    #expect(root.entries.first?.isDirectory == true && root.truncated == false)
    #expect(try backend.list("Sources").entries.map(\.name) == ["App"])
    #expect(try backend.list("Sources/App").entries.map(\.path) == ["Sources/App/main.swift"])
    #expect(failure { try backend.list("README.md") } == .notDirectory)
    #expect(failure { try backend.list("missing") } == .notFound)

    let readme = try backend.read("README.md")
    #expect(readme.text == "# Demo\n")
    #expect(readme.format == PrismTextFormat(lineEnding: .lf, hasBOM: false))
    #expect(readme.revision.byteCount == 7 && readme.revision.digest.count == 64)
    #expect(try backend.read("Sources/App/main.swift").text == "print(\"hi\")\n")
    #expect(failure { try backend.read("link.txt") } == .symbolicLink)
    #expect(failure { try backend.read("dirlink/secret.txt") } == .symbolicLink)
    #expect(failure { try backend.read("../secret.txt") } == .invalidPath)
    #expect(failure { try backend.read("/etc/passwd") } == .invalidPath)
    #expect(failure { try backend.read("image.bin") } == .binaryFile)
    #expect(failure { try backend.read("bad.txt") } == .invalidUTF8)
    #expect(failure { try backend.read("missing.txt") } == .notFound)
}

@Test func prismFilesPreserveCRLFAndBOMOnRead() throws {
    let folder = try TempFolder()
    try folder.write("win.swift", data: Data([0xEF, 0xBB, 0xBF]) + Data("let a = 1\r\nlet b = 2\r\n".utf8))
    let backend = try PrismLocalFileBackend(root: folder.url)
    let document = try backend.read("win.swift")
    #expect(document.text == "let a = 1\nlet b = 2\n")
    #expect(document.format == PrismTextFormat(lineEnding: .crlf, hasBOM: true))
    #expect(document.revision.byteCount == 3 + "let a = 1\r\nlet b = 2\r\n".utf8.count)
}

@Test func prismFilesEnforceFileAndListingLimits() throws {
    let folder = try TempFolder()
    try folder.makeDirectory("many")
    let many = folder.url.appendingPathComponent("many")
    for index in 0..<(PrismFileLimits.maxEntriesPerDirectory + 5) {
        let name = String(format: "f%03d.txt", index)
        try Data().write(to: many.appendingPathComponent(name))
    }
    try folder.write("big.txt", data: Data(repeating: 0x61, count: PrismFileLimits.maxFileBytes + 1))
    let backend = try PrismLocalFileBackend(root: folder.url)
    let listing = try backend.list("many")
    #expect(listing.entries.count == PrismFileLimits.maxEntriesPerDirectory)
    #expect(listing.truncated)
    #expect(failure { try backend.read("big.txt") } == .tooLarge(limit: PrismFileLimits.maxFileBytes))
    #expect(failure { try backend.revision("big.txt") } == .tooLarge(limit: PrismFileLimits.maxFileBytes))
    let found = try backend.search("f0", limit: 3)
    #expect(found.results.count == 3 && found.truncated)
}

@Test func prismFilesSearchFiltersByAllTokensAndIgnoresHeavyFolders() throws {
    let outside = try TempFolder()
    let secret = try outside.write("main-secret.swift", "secret\n")
    let folder = try TempFolder()
    try folder.write("Sources/App/main.swift", "print(1)\n")
    try folder.write("Sources/App/Helper.swift", "print(2)\n")
    try folder.write("Sources/Models/MainModel.swift", "struct Main {}\n")
    try folder.write("docs/main.md", "# main\n")
    try folder.write("node_modules/pkg/main.js", "module.exports = 1\n")
    try folder.write(".git/main.config", "ignored\n")
    try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("link.swift"), withDestinationURL: secret)
    let backend = try PrismLocalFileBackend(root: folder.url)

    let main = try backend.search("MAIN", limit: 200)
    let paths = Set(main.results.map(\.path))
    #expect(paths == ["Sources/App/main.swift", "Sources/Models/MainModel.swift", "docs/main.md"])
    #expect(!main.truncated)
    let combined = try backend.search("  app   swift ", limit: 200)
    #expect(Set(combined.results.map(\.path)) == ["Sources/App/main.swift", "Sources/App/Helper.swift"])
    let limited = try backend.search("swift", limit: 1)
    #expect(limited.results.count == 1 && limited.truncated)
    #expect(try backend.search("   ", limit: 10).results.isEmpty)
    #expect(try backend.search("zzzz", limit: 10).results.isEmpty)
}

// MARK: - Atomic writes and conflict protection

@Test func prismFilesAtomicWritePreservesPermissionsAndRejectsConflicts() throws {
    let folder = try TempFolder()
    let file = try folder.write("a.txt", "one\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
    let backend = try PrismLocalFileBackend(root: folder.url)
    let original = try backend.read("a.txt")
    let updated = try backend.write("a.txt", text: "two\n", format: original.format, expected: original.revision)
    #expect(updated != original.revision && updated.byteCount == 4)
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o640)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["a.txt"])
    #expect(try backend.read("a.txt").text == "two\n")
    #expect(try backend.revision("a.txt") == updated)

    // Stale revision (agent wrote in between) must not overwrite.
    try folder.write("a.txt", "agent\n")
    #expect(failure { try backend.write("a.txt", text: "mine\n", format: original.format, expected: updated) } == .conflict)
    #expect(try backend.read("a.txt").text == "agent\n")

    // Explicit user-confirmed overwrite works and is still atomic.
    let forced = try backend.write("a.txt", text: "mine\n", format: original.format, expected: nil)
    let forcedRevision = try backend.revision("a.txt")
    #expect(forced.byteCount == 5 && forcedRevision == forced)
    #expect(try backend.read("a.txt").text == "mine\n")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["a.txt"])

    #expect(failure { try backend.write("missing/a.txt", text: "x", format: .init(), expected: nil) } == .notFound)
    #expect(failure { try backend.write("../outside.txt", text: "x", format: .init(), expected: nil) } == .invalidPath)
    #expect(failure { try backend.write("a.txt", text: "x", format: .init(), expected: nil) } == nil)
}

@Test func prismFilesWriteRefusesSymlinksBinaryAndOversizedContent() throws {
    let outside = try TempFolder()
    let secret = try outside.write("secret.txt", "keep\n")
    let folder = try TempFolder()
    let backend = try PrismLocalFileBackend(root: folder.url)
    try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("link.txt"), withDestinationURL: secret)
    #expect(failure { try backend.write("link.txt", text: "bad\n", format: .init(), expected: nil) } == .symbolicLink)
    #expect(try String(contentsOf: secret, encoding: .utf8) == "keep\n")

    // A regular file swapped for a symlink after load is never replaced.
    let target = try folder.write("a.txt", "one\n")
    let loaded = try backend.read("a.txt")
    try FileManager.default.removeItem(at: target)
    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: secret)
    #expect(failure { try backend.write("a.txt", text: "bad\n", format: loaded.format, expected: loaded.revision) } == .symbolicLink)
    #expect(try String(contentsOf: secret, encoding: .utf8) == "keep\n")

    try folder.write("b.txt", "stay\n")
    let document = try backend.read("b.txt")
    #expect(failure { try backend.write("b.txt", text: "a\0b", format: document.format, expected: document.revision) } == .binaryFile)
    let big = String(repeating: "x", count: PrismFileLimits.maxFileBytes + 1)
    #expect(failure { try backend.write("b.txt", text: big, format: document.format, expected: document.revision) }
        == .tooLarge(limit: PrismFileLimits.maxFileBytes))
    #expect(try backend.read("b.txt").text == "stay\n")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.hasPrefix(".prism-") }.isEmpty)
}

@Test func prismFilesTextCodecRoundTripsFormatsAndRejectsBinary() throws {
    let decoded = try PrismTextCodec.decode(Data([0xEF, 0xBB, 0xBF]) + Data("a\r\nb\rc\n".utf8))
    #expect(decoded.text == "a\nb\nc\n")
    #expect(decoded.format == PrismTextFormat(lineEnding: .crlf, hasBOM: true))
    let encoded = try PrismTextCodec.encode("a\nb\n", format: decoded.format, limit: 100)
    #expect(Array(encoded.prefix(3)) == [0xEF, 0xBB, 0xBF])
    #expect(String(decoding: encoded.dropFirst(3), as: UTF8.self) == "a\r\nb\r\n")
    let cr = try PrismTextCodec.encode("a\nb\n", format: PrismTextFormat(lineEnding: .cr, hasBOM: false), limit: 100)
    #expect(String(decoding: cr, as: UTF8.self) == "a\rb\r")
    #expect(failure { try PrismTextCodec.decode(Data([0x61, 0x00, 0x62])) } == .binaryFile)
    #expect(failure { try PrismTextCodec.decode(Data([0xFF, 0xFE])) } == .invalidUTF8)
    #expect(failure { try PrismTextCodec.encode("a\0b", format: .init(), limit: 100) } == .binaryFile)
    #expect(failure { try PrismTextCodec.encode("12345678901", format: .init(), limit: 10) } == .tooLarge(limit: 10))
}

// MARK: - Editor state machine

@Test func prismFilesEditorModelSavesWithOriginalEncodingOnlyOnRequest() throws {
    let folder = try TempFolder()
    let file = try folder.write("win.swift", data: Data([0xEF, 0xBB, 0xBF]) + Data("let a = 1\r\nlet b = 2\r\n".utf8))
    let backend = try PrismLocalFileBackend(root: folder.url)
    var model = try PrismEditorModel(backend: backend, path: "win.swift")
    #expect(failure { try PrismEditorModel(backend: backend, path: "../win.swift") } == .invalidPath)
    #expect(!model.isDirty && model.save() == .failure(.notLoaded))
    try model.load()
    #expect(!model.isDirty && model.text == "let a = 1\nlet b = 2\n")
    #expect(model.save() == .unchanged)
    model.edit("let a = 10\nlet b = 2\n")
    #expect(model.isDirty)
    // Editing alone must never write to disk.
    #expect(try backend.read("win.swift").text == "let a = 1\nlet b = 2\n")
    let outcome = model.save()
    guard case .saved(let revision) = outcome else {
        Issue.record("expected saved, got \(outcome)")
        return
    }
    #expect(!model.isDirty && model.base == revision)
    #expect(try backend.revision("win.swift") == revision)
    let raw = try Data(contentsOf: file)
    #expect(Array(raw.prefix(3)) == [0xEF, 0xBB, 0xBF])
    #expect(String(decoding: raw.dropFirst(3), as: UTF8.self) == "let a = 10\r\nlet b = 2\r\n")
    #expect(failure { try PrismEditorModel(backend: backend, path: "win.swift") } == nil)
}

@Test func prismFilesEditorModelKeepsNewerDraftWhenSaveCompletes() throws {
    let folder = try TempFolder()
    let file = try folder.write("draft.txt", "original")
    let backend = try PrismLocalFileBackend(root: folder.url)
    var model = try PrismEditorModel(backend: backend, path: "draft.txt")
    try model.load()
    model.edit("caf\u{e9}")
    let submitted = model
    let outcome = submitted.writeSnapshot(force: false)
    guard case .saved(let revision) = outcome else {
        Issue.record("expected a successful snapshot write")
        return
    }

    // Delay delivery until after a Unicode edit that compares equal as a Swift String.
    let newer = "cafe\u{301}"
    model.edit(newer)
    model.finishSave(outcome, submittedText: submitted.text)
    #expect(model.isDirty && model.base == revision)
    #expect(model.text.utf8.elementsEqual(newer.utf8))
    #expect(model.savedText.utf8.elementsEqual(submitted.text.utf8))
    #expect(try Data(contentsOf: file) == Data(submitted.text.utf8))

    let retry = model.save()
    guard case .saved = retry else {
        Issue.record("expected the newer draft to save against the confirmed revision")
        return
    }
    #expect(!model.isDirty)
    #expect(try Data(contentsOf: file) == Data(newer.utf8))
}

@Test func prismFilesEditorModelDetectsAgentConflictAndAllowsReloadOrExplicitOverwrite() throws {
    let folder = try TempFolder()
    let file = try folder.write("notes.txt", "one\n")
    let backend = try PrismLocalFileBackend(root: folder.url)
    var model = try PrismEditorModel(backend: backend, path: "notes.txt")
    try model.load()
    model.edit("mine\n")
    try folder.write("notes.txt", "agent\n")

    let outcome = model.save()
    guard case .conflict(let current) = outcome else {
        Issue.record("expected conflict, got \(outcome)")
        return
    }
    #expect(current == (try backend.revision("notes.txt")))
    #expect(model.isDirty && model.text == "mine\n")
    #expect(try backend.read("notes.txt").text == "agent\n")

    // Reload replaces the local draft with the agent's version.
    try model.load()
    #expect(!model.isDirty && model.text == "agent\n" && model.conflict == nil)

    // A plain save after another agent edit conflicts again; explicit overwrite wins.
    model.edit("second\n")
    try folder.write("notes.txt", "agent again\n")
    guard case .conflict(_) = model.save() else {
        Issue.record("expected second conflict")
        return
    }
    guard case .saved(let revision) = model.save(force: true) else {
        Issue.record("expected forced save")
        return
    }
    let savedRevision = try backend.revision("notes.txt")
    #expect(!model.isDirty && savedRevision == revision)
    #expect(try backend.read("notes.txt").text == "second\n")

    // Deleted target is reported as a conflict and is not recreated by plain save.
    model.edit("third\n")
    try FileManager.default.removeItem(at: file)
    #expect(model.save() == .conflict(nil))
    #expect(!FileManager.default.fileExists(atPath: file.path))
    if case .failure(.notFound) = model.save(force: true) {
        // expected: force save still requires an existing regular file
    } else {
        Issue.record("force save of deleted file should fail")
    }
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(model.isDirty)
}

@Test func prismFilesEditorModelNeverWritesThroughASymlink() throws {
    let outside = try TempFolder()
    let secret = try outside.write("secret.txt", "keep\n")
    let folder = try TempFolder()
    let target = try folder.write("a.txt", "one\n")
    let backend = try PrismLocalFileBackend(root: folder.url)
    var model = try PrismEditorModel(backend: backend, path: "a.txt")
    try model.load()
    model.edit("bad\n")
    try FileManager.default.removeItem(at: target)
    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: secret)
    let outcome = model.save()
    if case .failure(.symbolicLink) = outcome {
        // expected
    } else {
        Issue.record("expected symbolicLink failure, got \(outcome)")
    }
    #expect(model.isDirty)
    #expect(try String(contentsOf: secret, encoding: .utf8) == "keep\n")
}

@Test func prismFilesEditorModelCatchesWriteRaceConflict() throws {
    let backend = RaceBackend()
    var model = try PrismEditorModel(backend: backend, path: "virtual.txt")
    try model.load()
    model.edit("changed\n")
    let outcome = model.save()
    #expect(outcome == .conflict(backend.fixed))
    #expect(backend.writes == 1 && backend.lastExpected == backend.fixed && backend.lastText == "changed\n")
    #expect(model.isDirty && model.conflict == backend.fixed)
    let forced = model.save(force: true)
    #expect(forced == .conflict(backend.fixed))
    #expect(backend.writes == 2 && backend.lastExpected == nil)
}

// MARK: - Syntax highlighting

@Test func prismFilesSyntaxHighlightsCodeStringsCommentsAndNumbersInUTF16() {
    let code = "let name: String = \"мир\"\nlet count = 42 // привет 👋\n/* block */\n"
    let spans = PrismSyntaxHighlighter.spans(in: code, language: .swift)
    let ns = code as NSString
    func pieces(_ kind: PrismSyntaxKind) -> [String] {
        spans.filter { $0.kind == kind }.map { ns.substring(with: $0.range) }
    }
    #expect(pieces(.keyword) == ["let", "let"])
    #expect(pieces(.type) == ["String"])
    #expect(pieces(.string) == ["\"мир\""])
    #expect(pieces(.number) == ["42"])
    #expect(pieces(.comment) == ["// привет 👋", "/* block */"])
    var cursor = 0
    for span in spans {
        #expect(span.range.location >= cursor && NSMaxRange(span.range) <= ns.length)
        cursor = NSMaxRange(span.range)
    }

    // Non-ASCII text before a token must not shift UTF-16 offsets.
    let cyrillic = "let т = 7\nlet x = \"✓\""
    let cyrNS = cyrillic as NSString
    let cyrSpans = PrismSyntaxHighlighter.spans(in: cyrillic, language: .swift)
    #expect(cyrSpans.filter { $0.kind == .string }.map { cyrNS.substring(with: $0.range) } == ["\"✓\""])
    #expect(cyrSpans.filter { $0.kind == .number }.map { cyrNS.substring(with: $0.range) } == ["7"])
    #expect(cyrSpans.filter { $0.kind == .keyword }.count == 2)
}

@Test func prismFilesSyntaxHandlesLanguageFamiliesAndMarkdown() {
    let js = "/* block */ const x = `hi ${name}`; // tail\n42"
    let jsNS = js as NSString
    let jsSpans = PrismSyntaxHighlighter.spans(in: js, language: .javascript)
    #expect(jsSpans.filter { $0.kind == .comment }.map { jsNS.substring(with: $0.range) } == ["/* block */", "// tail"])
    #expect(jsSpans.filter { $0.kind == .string }.map { jsNS.substring(with: $0.range) } == ["`hi ${name}`"])
    #expect(jsSpans.filter { $0.kind == .keyword }.map { jsNS.substring(with: $0.range) } == ["const"])
    #expect(jsSpans.filter { $0.kind == .number }.map { jsNS.substring(with: $0.range) } == ["42"])

    let py = "def f():\n    \"\"\"doc\"\"\"\n    return 3 # end\n"
    let pyNS = py as NSString
    let pySpans = PrismSyntaxHighlighter.spans(in: py, language: .python)
    #expect(pySpans.filter { $0.kind == .string }.map { pyNS.substring(with: $0.range) } == ["\"\"\"doc\"\"\""])
    #expect(pySpans.filter { $0.kind == .comment }.map { pyNS.substring(with: $0.range) } == ["# end"])
    #expect(pySpans.filter { $0.kind == .keyword }.map { pyNS.substring(with: $0.range) } == ["def", "return"])
    #expect(pySpans.filter { $0.kind == .number }.map { pyNS.substring(with: $0.range) } == ["3"])

    let markdown = "# Title\nSome `code` here\n```swift\nlet x = 1\n```\n"
    let mdNS = markdown as NSString
    let mdSpans = PrismSyntaxHighlighter.spans(in: markdown, language: PrismSyntaxLanguage(path: "README.md"))
    let keywords = mdSpans.filter { $0.kind == .keyword }.map { mdNS.substring(with: $0.range) }
    let strings = mdSpans.filter { $0.kind == .string }.map { mdNS.substring(with: $0.range) }
    #expect(keywords == ["# Title", "```swift", "```"])
    #expect(strings.contains("`code`") && strings.contains("let x = 1"))
}

@Test func prismFilesSyntaxDetectsLanguageFromRelativePath() {
    #expect(PrismSyntaxLanguage(path: "Sources/App/main.swift") == .swift)
    #expect(PrismSyntaxLanguage(path: "web/App.TSX") == .typescript)
    #expect(PrismSyntaxLanguage(path: "src/module.mjs") == .javascript)
    #expect(PrismSyntaxLanguage(path: "scripts/build.py") == .python)
    #expect(PrismSyntaxLanguage(path: "README.md") == .markdown)
    #expect(PrismSyntaxLanguage(path: "package.json") == .json)
    #expect(PrismSyntaxLanguage(path: "Cargo.toml") == .plain)
    #expect(PrismSyntaxLanguage(path: "no-extension") == .plain)
    #expect(PrismSyntaxHighlighter.spans(in: "", language: .swift).isEmpty)
}

// MARK: - Tree model

@Test func prismFilesTreeFlattensOnlyExpandedFoldersAndPreservesReloadOrder() {
    func file(_ path: String) -> PrismFileEntry {
        PrismFileEntry(path: path, name: (path as NSString).lastPathComponent, isDirectory: false, size: 1)
    }
    func dir(_ path: String) -> PrismFileEntry {
        PrismFileEntry(path: path, name: (path as NSString).lastPathComponent, isDirectory: true, size: nil)
    }
    var tree = PrismFilesTreeModel()
    tree.beginLoading("")
    #expect(tree.isRootLoading && tree.rows().isEmpty)
    tree.setListing(PrismFileListing(entries: [dir("Sources"), file("README.md")]), for: "")
    #expect(tree.rows().map(\.entry.path) == ["Sources", "README.md"])
    #expect(tree.rows().map(\.depth) == [0, 0])

    tree.expand("Sources")
    tree.beginLoading("Sources")
    #expect(tree.rows().first?.isExpanded == true && tree.rows().first?.isLoading == true)
    tree.setListing(PrismFileListing(entries: [dir("Sources/App"), file("Sources/main.swift")]), for: "Sources")
    tree.expand("Sources/App")
    tree.setListing(PrismFileListing(entries: [file("Sources/App/main.swift")]), for: "Sources/App")
    #expect(tree.rows().map(\.entry.path) == ["Sources", "Sources/App", "Sources/App/main.swift",
                                               "Sources/main.swift", "README.md"])
    #expect(tree.rows().map(\.depth) == [0, 1, 2, 1, 0])

    tree.toggle("Sources")
    #expect(tree.rows().map(\.entry.path) == ["Sources", "README.md"])
    let reopen = tree.invalidate()
    #expect(reopen == ["Sources/App"])
    #expect(tree.rows().isEmpty && tree.listing(for: "") == nil)
    tree.fail(.accessDenied, for: "Sources")
    #expect(tree.error(for: "Sources") == .accessDenied && !tree.isLoading("Sources"))
    tree.fail(.unavailableRoot, for: "")
    #expect(tree.rootError == .unavailableRoot && !tree.isRootLoading)
}

@Test func prismFilesSparseSearchPreservesTraversalAndNaturalOrderAtLimit() throws {
    let folder = try TempFolder()
    for path in ["z10/match.txt", "z2/match.txt", "match11.txt", "match2.txt",
                 "other.txt", "b/unrelated.txt", "z1/skip.txt"] {
        try folder.write(path, "sample")
    }
    let backend = try PrismLocalFileBackend(root:folder.url)
    let first = try backend.search("MaTch txt",limit:3)
    #expect(first.results.map(\.path) == ["match2.txt", "match11.txt", "z2/match.txt"])
    #expect(first.truncated)
    let full = try backend.search("match txt",limit:4)
    #expect(full.results.map(\.path) == ["match2.txt", "match11.txt", "z2/match.txt", "z10/match.txt"])
    #expect(!full.truncated)
}

@Test func editorLineIndexMatchesUTF16SelectionsAcrossLoadsAndChunkEdges() {
    var index = PrismLineIndex()
    let boundary = String(repeating:"a",count:2047) + "\n\n🍎\n"
    for source in [boundary,"", "a", "\n", "🧭\n\n", "\n📎x\tТекст\n漢字\n", "e\u{301}\r\n🪺\r", "x"] {
        let text = source as NSString
        index.reset(text)
        var row = 1
        var column = 1
        var same = true
        for offset in 0...text.length {
            if index.position(offset) != (row,column) ||
                index.numberAtLineStart(offset) != (column == 1 ? row : nil) { same = false }
            guard offset < text.length else { break }
            if text.character(at:offset) == 10 { row += 1; column = 1 } else { column += 1 }
        }
        #expect(same)
        #expect(index.count == row)
        #expect(index.position(-1).line == 1)
        #expect(index.position(NSNotFound).line == row)
        #expect(index.position(NSNotFound).column == column)
        #expect(index.numberAtLineStart(-1) == nil && index.numberAtLineStart(NSNotFound) == nil)
    }
}

@MainActor @Test func editorConflictRequiresAnExplicitDestructiveChoiceToClose() {
    _ = NSApplication.shared
    let normal = PrismEditorPanel.closeAlert(path:"work.txt",conflict:false)
    let conflict = PrismEditorPanel.closeAlert(path:"work.txt",conflict:true)
    #expect(normal.buttons.count == 3 && conflict.buttons.count == 3)
    #expect(normal.buttons.first?.title != conflict.buttons.first?.title)
    #expect(conflict.buttons.map(\.hasDestructiveAction) == [false,true,true])
    #expect(normal.buttons.map(\.hasDestructiveAction) == [false,true,false])
    #expect(conflict.buttons.dropFirst().allSatisfy { $0.keyEquivalent != "\r" && $0.keyEquivalent != "\u{1b}" })
}
