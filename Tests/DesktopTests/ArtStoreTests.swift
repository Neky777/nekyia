import Darwin
import Foundation
import Testing
@testable import Desktop

private struct ArtFixture {
    let base: URL
    let root: URL

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("NEKYIA-art-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        root = base.appendingPathComponent("store", isDirectory: true)
    }

    func dispose() {
        try? FileManager.default.removeItem(at: base)
    }
}

private func artMode(_ url: URL) throws -> Int {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1
}

private func artNames(_ root: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: root.path)
}

private func artID(_ character: Character) -> String {
    String(repeating: String(character), count: 32)
}

private func artNowMilliseconds() -> Int64 {
    var now = timespec()
    clock_gettime(CLOCK_REALTIME, &now)
    return Int64(now.tv_sec) * 1000 + Int64(now.tv_nsec / 1_000_000)
}

private func artCard(_ id: String, title: String = "Card", kind: String = "text",
                     content: String = "body", width: Int = 320, height: Int = 320,
                     created: Int64 = 1000, parent: String? = nil, v: Int = 1) -> ArtCard {
    ArtCard(v: v, id: id, title: title, kind: kind, content: content,
            width: width, height: height, created: created, parent: parent)
}

private func artWrite(_ card: ArtCard, to url: URL) throws {
    try JSONEncoder().encode(card).write(to: url, options: .atomic)
}

private func artSorted(_ cards: [ArtCard]) -> [ArtCard] {
    cards.sorted { lhs, rhs in
        if lhs.created != rhs.created { return lhs.created < rhs.created }
        return lhs.id < rhs.id
    }
}

@MainActor
private func artWait(until condition: @MainActor () -> Bool, timeout: TimeInterval = 2) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Test func artStoreNeverReadsOrCreatesProjectsThroughALinkedParent() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let parent = fixture.base.appendingPathComponent("directory")
    let root = parent.appendingPathComponent("v1/first")
    let actual = ArtStore(root: root)
    try actual.prepare()
    _ = try actual.publish(title: "Only here", kind: "text", content: "x", width: 200, height: 200)
    #expect(try actual.overviewEntries().count == 1)
    let link = fixture.base.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: parent)
    let linked = ArtStore(root: link.appendingPathComponent("v1/first"))
    #expect(throws: ArtStoreError.symlinkNotAllowed) { _ = try linked.overviewEntries() }
    #expect(throws: ArtStoreError.symlinkNotAllowed) { _ = try ArtWatcher(root: linked.root, changed: {}) }
    #expect(throws: ArtStoreError.symlinkNotAllowed) { try linked.prepare() }
    let missing = ArtStore(root: link.appendingPathComponent("v1/second"))
    #expect(throws: ArtStoreError.symlinkNotAllowed) { try missing.prepare() }
    #expect(!FileManager.default.fileExists(atPath: parent.appendingPathComponent("v1/second").path))
}

@Test func artStorePrepareCreatesPrivateRootAndRejectsSymlinks() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)

    try store.prepare()
    #expect(try artMode(fixture.root) == 0o700)
    var info = stat()
    try #require(lstat(fixture.root.path, &info) == 0)
    #expect(info.st_uid == geteuid())
    #expect((info.st_mode & 0o7777) == 0o700)
    #expect(try store.ids().isEmpty)
    #expect(try store.cards().isEmpty)

    let loose = fixture.base.appendingPathComponent("loose", isDirectory: true)
    try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: loose.path)
    #expect(try artMode(loose) == 0o755)
    let looseStore = ArtStore(root: loose)
    #expect(throws: ArtStoreError.self) { _ = try looseStore.ids() }
    #expect(throws: ArtStoreError.self) {
        _ = try looseStore.publish(title: "x", kind: "text", content: "x", width: 160, height: 160)
    }
    try looseStore.prepare()
    #expect(try artMode(loose) == 0o700)
    #expect(try looseStore.ids().isEmpty)

    // A root made group-readable after prepare fails closed until prepare repairs it.
    try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: fixture.root.path)
    #expect(throws: ArtStoreError.self) { _ = try store.cards() }
    #expect(throws: ArtStoreError.self) { _ = try store.ids() }
    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: "x", kind: "text", content: "x", width: 160, height: 160)
    }
    try store.prepare()
    #expect(try artMode(fixture.root) == 0o700)

    let link = fixture.base.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.root)
    #expect(throws: ArtStoreError.self) { try ArtStore(root: link).prepare() }
    #expect(throws: ArtStoreError.self) { _ = try ArtStore(root: link).cards() }
    let slashLink = URL(fileURLWithPath: link.path + "/")
    #expect(throws: ArtStoreError.self) { try ArtStore(root: slashLink).prepare() }
    #expect(try artMode(fixture.root) == 0o700)

    let fileRoot = fixture.base.appendingPathComponent("file")
    try Data("not a directory".utf8).write(to: fileRoot)
    #expect(throws: ArtStoreError.self) { try ArtStore(root: fileRoot).prepare() }
    #expect(throws: ArtStoreError.self) { _ = try ArtStore(root: fileRoot).cards() }
}

@Test func artStorePublishesPrivateAtomicJSONAndRoundTrips() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()

    let before = artNowMilliseconds()
    let first = try store.publish(title: "First", kind: "text", content: "hello\nмир",
                                  width: 160, height: 2400)
    let after = artNowMilliseconds()
    #expect(first.v == 1)
    #expect(ArtStore.validID(first.id))
    #expect(first.id == first.id.lowercased())
    #expect(first.title == "First" && first.kind == "text" && first.content == "hello\nмир")
    #expect(first.width == 160 && first.height == 2400)
    #expect(first.parent == nil)
    #expect(first.created >= before && first.created <= after)

    let firstFile = fixture.root.appendingPathComponent(first.id + ".json")
    #expect(try artMode(firstFile) == 0o600)
    #expect(try artNames(fixture.root) == [first.id + ".json"])
    let encoded = try Data(contentsOf: firstFile)
    #expect(try JSONDecoder().decode(ArtCard.self, from: encoded) == first)
    let raw = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let allowedKeys: Set<String> = ["v", "id", "title", "kind", "content", "width", "height", "created", "parent"]
    #expect(Set(raw.keys).isSubset(of: allowedKeys))
    #expect(raw["v"] as? Int == 1)
    #expect(raw["id"] as? String == first.id)
    #expect(raw["title"] as? String == first.title)
    #expect((raw["width"] as? NSNumber)?.intValue == 160)
    #expect((raw["created"] as? NSNumber)?.int64Value == first.created)
    #expect(raw["parent"] == nil || raw["parent"] is NSNull)
    #expect(try store.cards() == [first])
    #expect(try store.ids() == Set([first.id]))

    let second = try store.publish(title: "Second", kind: "image", content: "data:image/webp;base64,AAAA",
                                   width: 2400, height: 160, parent: first.id)
    #expect(second.parent == first.id && second.id != first.id)
    #expect(try artMode(fixture.root.appendingPathComponent(second.id + ".json")) == 0o600)
    let expected = artSorted([first, second])
    #expect(try store.cards() == expected)
    #expect(try store.ids() == Set([first.id, second.id]))
    #expect(try Data(contentsOf: firstFile) == encoded)

    let third = try store.publish(title: "Third", kind: "svg", content: "<svg/>",
                                  width: 160, height: 160, parent: second.id)
    #expect(third.parent == second.id)
    #expect(try store.cards().count == 3)

    let namesBefore = Set(try artNames(fixture.root))
    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: "Bad parent", kind: "text", content: "x", width: 200, height: 200,
                              parent: artID("a"))
    }
    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: "Bad parent", kind: "text", content: "x", width: 200, height: 200,
                              parent: "not-an-id")
    }
    #expect(Set(try artNames(fixture.root)) == namesBefore)
    #expect(try Data(contentsOf: firstFile) == encoded)
}

@Test func artStoreEnforcesPublishBoundsAndKinds() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()

    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: "", kind: "text", content: "x", width: 200, height: 200)
    }
    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: String(repeating: "x", count: 101), kind: "text",
                              content: "x", width: 200, height: 200)
    }
    for (width, height) in [(159, 200), (200, 159), (2401, 200), (200, 2401), (0, 200), (200, -1)] {
        #expect(throws: ArtStoreError.self) {
            _ = try store.publish(title: "Dims", kind: "text", content: "x", width: width, height: height)
        }
    }
    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: "Kind", kind: "video", content: "x", width: 200, height: 200)
    }
    for content in ["data:image/gif;base64,AAAA", "data:image/svg+xml;base64,AAAA",
                    "data:image/jpg;base64,AAAA", "https://example.invalid/a.png", "AAAA",
                    "data:image/png;base64,", "data:image/jpeg;base64,", "data:image/webp;base64,"] {
        #expect(throws: ArtStoreError.self) {
            _ = try store.publish(title: "Image", kind: "image", content: content, width: 200, height: 200)
        }
    }
    let over = String(repeating: "a", count: ArtStore.maxContentBytes + 1)
    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: "Huge", kind: "text", content: over, width: 200, height: 200)
    }
    // Rejected cards leave no temporary or final files.
    #expect(try artNames(fixture.root).isEmpty)
    #expect(try store.ids().isEmpty)

    let wideTitle = String(repeating: "Ж", count: 100)
    let boundary = try store.publish(title: wideTitle, kind: "html", content: "<p>ok</p>",
                                     width: 160, height: 2400)
    #expect(boundary.title.count == 100)
    let tall = try store.publish(title: "Tall", kind: "svg", content: "", width: 2400, height: 160)
    #expect(tall.width == 2400 && tall.height == 160)
    let empty = try store.publish(title: "Empty", kind: "text", content: "", width: 200, height: 200)
    #expect(empty.content.isEmpty)
    for content in ["data:image/png;base64,AAAA", "data:image/jpeg;base64,AAAA",
                    "data:image/webp;base64,AAAA"] {
        let card = try store.publish(title: "Image", kind: "image", content: content, width: 200, height: 200)
        #expect(card.kind == "image" && card.content == content)
    }
    let limit = String(repeating: "a", count: ArtStore.maxContentBytes)
    let largest = try store.publish(title: "Limit", kind: "text", content: limit, width: 200, height: 200)
    #expect(largest.content.utf8.count == ArtStore.maxContentBytes)
    #expect(try store.cards().count == 7)
    #expect(try store.cards().allSatisfy { ArtStore.validID($0.id) })
    #expect(try store.ids().count == 7)
}

@Test func artStoreIgnoresMalformedFilesSymlinksAndReadsOnlyValidSiblings() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()

    let first = try store.publish(title: "Valid text", kind: "text", content: "one", width: 200, height: 200)
    let second = try store.publish(title: "Valid svg", kind: "svg", content: "<svg/>", width: 200, height: 200)
    let empty = try store.publish(title: "Empty text", kind: "text", content: "", width: 200, height: 200)

    let badJSON = artID("0")
    try Data("{not json".utf8).write(to: fixture.root.appendingPathComponent(badJSON + ".json"), options: .atomic)

    let badVersion = artID("1")
    try artWrite(artCard(badVersion, title: "Version", v: 2),
                 to: fixture.root.appendingPathComponent(badVersion + ".json"))

    let mismatchedFile = artID("2")
    let mismatchedCard = artID("3")
    try artWrite(artCard(mismatchedCard, title: "Mismatch"),
                 to: fixture.root.appendingPathComponent(mismatchedFile + ".json"))

    let emptyTitle = artID("4")
    try artWrite(artCard(emptyTitle, title: ""),
                 to: fixture.root.appendingPathComponent(emptyTitle + ".json"))

    let badDimensions = artID("5")
    try artWrite(artCard(badDimensions, width: 159, height: 400),
                 to: fixture.root.appendingPathComponent(badDimensions + ".json"))

    let badImage = artID("6")
    try artWrite(artCard(badImage, title: "GIF", kind: "image", content: "data:image/gif;base64,AAAA"),
                 to: fixture.root.appendingPathComponent(badImage + ".json"))

    let negativeCreated = artID("7")
    try artWrite(artCard(negativeCreated, created: -1),
                 to: fixture.root.appendingPathComponent(negativeCreated + ".json"))

    let badParent = artID("8")
    try artWrite(artCard(badParent, parent: "../escape"),
                 to: fixture.root.appendingPathComponent(badParent + ".json"))

    let selfParent = artID("9")
    try artWrite(artCard(selfParent, parent: selfParent),
                 to: fixture.root.appendingPathComponent(selfParent + ".json"))

    let symlinkID = artID("a")
    let outside = fixture.base.appendingPathComponent("outside.json")
    try artWrite(artCard(symlinkID, title: "Outside"), to: outside)
    let outsideData = try Data(contentsOf: outside)
    try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent(symlinkID + ".json"),
                                               withDestinationURL: outside)

    let hugeID = artID("b")
    let huge = fixture.root.appendingPathComponent(hugeID + ".json")
    try Data().write(to: huge)
    let handle = try FileHandle(forWritingTo: huge)
    try handle.truncate(atOffset: UInt64(ArtStore.maxEncodedBytes + 1))
    try handle.close()

    let directoryID = artID("c")
    try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent(directoryID + ".json"),
                                            withIntermediateDirectories: false)

    let upperName = artID("D").uppercased() + ".json"
    try artWrite(artCard(artID("d"), title: "Uppercase name"),
                 to: fixture.root.appendingPathComponent(upperName))
    try Data("notes".utf8).write(to: fixture.root.appendingPathComponent("notes.txt"), options: .atomic)

    let expected = artSorted([first, second, empty])
    #expect(try store.cards() == expected)
    #expect(try Data(contentsOf: outside) == outsideData)
    let safeMetadataIDs = Set([badJSON, badVersion, mismatchedFile, emptyTitle, badDimensions, badImage,
                               negativeCreated, badParent, selfParent, first.id, second.id, empty.id])
    let names = try artNames(fixture.root)
    #expect(names.contains(upperName))
    #expect(names.contains("notes.txt"))
    let ids = try store.ids()
    #expect(ids == safeMetadataIDs)
    #expect(!ids.contains(symlinkID) && !ids.contains(hugeID) && !ids.contains(directoryID))
    #expect(!ids.contains(artID("d")))
}

@Test func artStoreSortsByCreatedThenIDAndDecodesRustJSON() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()

    let oldest = artID("9")
    let tieA = artID("a")
    let tieB = artID("b")
    let newest = artID("c")
    try artWrite(artCard(tieB, title: "Tie B", created: 1000),
                 to: fixture.root.appendingPathComponent(tieB + ".json"))
    try artWrite(artCard(oldest, title: "Oldest", created: 999),
                 to: fixture.root.appendingPathComponent(oldest + ".json"))
    let rawWithoutParent = """
        {"v":1,"id":"\(tieA)","title":"Tie A","kind":"text","content":"","width":160,"height":160,"created":1000}
        """
    try Data(rawWithoutParent.utf8).write(to: fixture.root.appendingPathComponent(tieA + ".json"), options: .atomic)
    try artWrite(artCard(newest, title: "Newest", created: 1001, parent: tieA),
                 to: fixture.root.appendingPathComponent(newest + ".json"))

    let cards = try store.cards()
    #expect(cards.map(\.id) == [oldest, tieA, tieB, newest])
    #expect(cards.allSatisfy { $0.v == 1 })
    #expect(cards[1].parent == nil)
    #expect(cards[3].parent == tieA)

    let nullParentJSON = """
        {"v":1,"id":"\(artID("e"))","title":"Null","kind":"html","content":"<p>x</p>","width":200,"height":200,"created":5,"parent":null}
        """
    let decoded = try JSONDecoder().decode(ArtCard.self, from: Data(nullParentJSON.utf8))
    #expect(decoded.id == artID("e") && decoded.parent == nil && decoded.created == 5)

    let encoded = try JSONEncoder().encode(artCard(tieA, title: "With parent", parent: oldest))
    let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object["parent"] as? String == oldest)
    #expect(Set(object.keys) == Set(["v", "id", "title", "kind", "content", "width", "height", "created", "parent"]))
    #expect(try JSONDecoder().decode(ArtCard.self, from: encoded) == artCard(tieA, title: "With parent", parent: oldest))
}

@Test func artStoreValidatesIDsStrictly() {
    for id in [artID("0"), artID("9"), artID("a"), artID("f"),
               "0123456789abcdef0123456789abcdef", String(repeating: "0", count: 32)] {
        #expect(ArtStore.validID(id))
    }
    let invalid = ["", "0", String(repeating: "0", count: 31), String(repeating: "0", count: 33),
                   artID("A"), artID("g"), artID("-"), artID("/"), artID(" "),
                   String(repeating: "0", count: 31) + "\0",
                   String(repeating: "0", count: 30) + "é",
                   "0123456789abcdef0123456789abcdeF", "../" + String(repeating: "0", count: 29)]
    for id in invalid {
        #expect(!ArtStore.validID(id))
    }
}

@Test func artStoreEnforcesCustomAggregateAndEntryBounds() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let root = fixture.root
    let limits = ArtStore.Limits(maxEncodedBytes: 800, maxAggregateBytes: 650, maxCards: 8, maxEntries: 32)
    let store = ArtStore(root: root, limits: limits)
    try store.prepare()

    let one = try store.publish(title: "A", kind: "text", content: "1", width: 200, height: 200)
    let two = try store.publish(title: "B", kind: "text", content: "2", width: 200, height: 200)
    let expected = artSorted([one, two])
    #expect(try store.cards() == expected)

    let three = try store.publish(title: "C", kind: "text", content: "3", width: 200, height: 200)
    #expect(throws: ArtStoreError.self) { _ = try store.cards() }
    let page = try store.page(including:one.id)
    #expect(page.count == 2)
    #expect(page.contains(one))
    #expect(try store.ids().count == 3)
    try FileManager.default.removeItem(at: root.appendingPathComponent(three.id + ".json"))
    #expect(try store.cards() == expected)

    // Malformed and over-sized JSON files are ignored, and publishing over the encoded cap fails cleanly.
    let bigID = artID("0")
    let bigContent = String(repeating: "x", count: 2000)
    try artWrite(artCard(bigID, title: "Big", content: bigContent),
                 to: root.appendingPathComponent(bigID + ".json"))
    let brokenID = artID("1")
    try Data("{".utf8).write(to: root.appendingPathComponent(brokenID + ".json"), options: .atomic)
    #expect(try store.cards() == expected)
    #expect(try store.ids() == Set([one.id, two.id, brokenID]))
    #expect(throws: ArtStoreError.self) {
        _ = try store.publish(title: "Big", kind: "text", content: bigContent, width: 200, height: 200)
    }
    #expect(try store.ids() == Set([one.id, two.id, brokenID]))

    let entryRoot = fixture.base.appendingPathComponent("entries", isDirectory: true)
    let entryStore = ArtStore(root: entryRoot,
                              limits: ArtStore.Limits(maxEncodedBytes: 800, maxAggregateBytes: 10_000,
                                                      maxCards: 8, maxEntries: 1))
    try entryStore.prepare()
    let only = try entryStore.publish(title: "Only", kind: "text", content: "1", width: 200, height: 200)
    #expect(try entryStore.cards() == [only])
    let extra = artID("2")
    try artWrite(artCard(extra, title: "Extra"), to: entryRoot.appendingPathComponent(extra + ".json"))
    #expect(throws: ArtStoreError.self) { _ = try entryStore.cards() }
    #expect(throws: ArtStoreError.self) { _ = try entryStore.ids() }
}

@Test func artStorePublishesConcurrentlyWithoutOverwrite() async throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()

    let cards = try await withThrowingTaskGroup(of: ArtCard.self) { group in
        for index in 0..<16 {
            group.addTask {
                try store.publish(title: "Card \(index)", kind: "text", content: "\(index)",
                                  width: 200, height: 200)
            }
        }
        var result = [ArtCard]()
        for try await card in group {
            result.append(card)
        }
        return result
    }
    #expect(cards.count == 16)
    #expect(Set(cards.map(\.id)).count == 16)
    let saved = try store.cards()
    #expect(saved.count == 16)
    #expect(Set(saved.map(\.id)) == Set(cards.map(\.id)))
    #expect(Set(try artNames(fixture.root)) == Set(cards.map { $0.id + ".json" }))
    for card in cards {
        #expect(try artMode(fixture.root.appendingPathComponent(card.id + ".json")) == 0o600)
    }
}

@MainActor
@Test func overviewWatchRecoversAGapAndDetectsReplacementAtTheSamePath() async throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()
    let empty = try store.overviewListing()
    let card = try store.publish(title: "In flight", kind: "text", content: "x", width: 200, height: 200)

    var changes = 0
    let watcher = try ArtWatcher(root: fixture.root, after: empty) { changes += 1 }
    try await artWait { changes == 1 }
    let filled = try store.overviewListing()
    #expect(filled.entries.map(\.id) == [card.id])
    #expect(watcher.watches(filled))

    try FileManager.default.moveItem(at: fixture.root, to: fixture.base.appendingPathComponent("moved"))
    try store.prepare()
    let replacement = try store.overviewListing()
    #expect(!watcher.watches(replacement))
    var refreshes = 0
    let next = try ArtWatcher(root: fixture.root, after: replacement) { refreshes += 1 }
    try await Task.sleep(for: .milliseconds(180))
    #expect(refreshes == 0)
    _ = try store.publish(title: "Next", kind: "text", content: "y", width: 200, height: 200)
    try await artWait { refreshes == 1 }
    #expect(next.watches(replacement))
}

@MainActor
@Test func artWatcherCoalescesBurstsAndReleasesDescriptorOnDeinit() async throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()

    var changes = 0
    var watcher: ArtWatcher? = try ArtWatcher(root: fixture.root) { changes += 1 }
    let fd = try #require(watcher).descriptor
    #expect(fcntl(fd, F_GETFD) >= 0)

    for index in 0..<12 {
        _ = try store.publish(title: "Burst \(index)", kind: "text", content: "x",
                              width: 200, height: 200)
    }
    try await artWait { changes >= 1 }
    #expect(changes == 1)
    try await Task.sleep(for: .milliseconds(180))
    #expect(changes == 1)

    let temporary = fixture.root.appendingPathComponent("swap.tmp")
    let renamed = fixture.root.appendingPathComponent("swap.txt")
    try Data("x".utf8).write(to: temporary)
    try FileManager.default.moveItem(at: temporary, to: renamed)
    try await artWait { changes > 1 }
    #expect(changes == 2)
    try await Task.sleep(for: .milliseconds(180))
    #expect(changes == 2)

    for index in 0..<6 {
        let source = fixture.root.appendingPathComponent("r\(index).tmp")
        let destination = fixture.root.appendingPathComponent("r\(index).txt")
        try Data("x".utf8).write(to: source)
        try FileManager.default.moveItem(at: source, to: destination)
    }
    try await artWait { changes > 2 }
    #expect(changes == 3)
    try await Task.sleep(for: .milliseconds(180))
    #expect(changes == 3)

    watcher = nil
    try await artWait { fcntl(fd, F_GETFD) == -1 }
    #expect(fcntl(fd, F_GETFD) == -1)
    try await Task.sleep(for: .milliseconds(160))
    #expect(changes == 3)
}

@MainActor
@Test func sustainedCanvasWritesPublishWithoutWaitingForSilence() async throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root:fixture.root)
    try store.prepare()
    var delivered = 0
    let watcher = try ArtWatcher(root:fixture.root) {
        delivered = (try? store.overviewEntries().count) ?? -1
    }
    for i in 0..<16 {
        _ = try store.publish(title:"Feed \(i)",kind:"text",content:"x",width:200,height:200)
        try await Task.sleep(for:.milliseconds(25))
    }
    #expect(delivered > 0)
    try await artWait {delivered == 16}
    #expect(delivered == 16)
    try FileManager.default.moveItem(at:fixture.root,to:fixture.base.appendingPathComponent("displaced"))
    try await artWait {watcher.displaced}
    #expect(watcher.displaced)
}

@MainActor
@Test func artWatcherRequiresPreparedPrivateRoot() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.root.path)
    #expect(throws: ArtStoreError.self) {
        _ = try ArtWatcher(root: fixture.root, changed: {})
    }

    let store = ArtStore(root: fixture.root)
    try store.prepare()
    let watcher = try ArtWatcher(root: fixture.root, changed: {})
    #expect(fcntl(watcher.descriptor, F_GETFD) >= 0)

    let link = fixture.base.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.root)
    #expect(throws: ArtStoreError.self) {
        _ = try ArtWatcher(root: link, changed: {})
    }
}

@Test func artPageReaderKeepsClosedCanvasMetadataOnlyAndTracksRejectedIDs() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()
    let valid = try store.publish(title: "Valid", kind: "text", content: "body",
                                  width: 200, height: 200)

    let badID = artID("0")
    let badURL = fixture.root.appendingPathComponent(badID + ".json")
    try Data("{broken".utf8).write(to: badURL, options: .atomic)

    let linkID = artID("1")
    try FileManager.default.createSymbolicLink(
        at: fixture.root.appendingPathComponent(linkID + ".json"),
        withDestinationURL: fixture.root.appendingPathComponent(valid.id + ".json"))

    let fifoID = artID("2")
    #expect(mkfifo(fixture.root.appendingPathComponent(fifoID + ".json").path, 0o600) == 0)

    let hugeID = artID("3")
    let hugeURL = fixture.root.appendingPathComponent(hugeID + ".json")
    try Data().write(to: hugeURL)
    let hugeHandle = try FileHandle(forWritingTo: hugeURL)
    try hugeHandle.truncate(atOffset: UInt64(ArtStore.maxEncodedBytes + 1))
    try hugeHandle.close()

    let metadataOnlyIDs = Set([valid.id, badID])
    #expect(try store.ids() == metadataOnlyIDs)
    #expect(Set(try store.overviewEntries().map(\.id)) == metadataOnlyIDs)

    let reader = ArtPageReader()
    #expect(try reader.page(store, including: nil) == [valid])
    #expect(reader.rejected.contains(badID))
    #expect(!reader.rejected.contains(valid.id))
    #expect(try store.ids().subtracting(reader.rejected) == Set([valid.id]))

    let fixed = artCard(badID, title: "Fixed", content: "ok", created: valid.created + 1)
    try artWrite(fixed, to: badURL)
    let repaired = try reader.page(store, including: badID)
    #expect(Set(repaired.map(\.id)) == Set([valid.id, badID]))
    #expect(repaired.contains(fixed))
    #expect(!reader.rejected.contains(badID))
    #expect(try store.ids().subtracting(reader.rejected) == Set([valid.id, badID]))
}

@Test func artPageReaderReusesCardsAndInvalidatesChangedFiles() throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()

    let firstID = artID("a")
    let firstURL = fixture.root.appendingPathComponent(firstID + ".json")
    let first = artCard(firstID, title: "Old1", content: "1111", created: 100)
    try artWrite(first, to: firstURL)
    let reader = ArtPageReader()
    #expect(try reader.page(store, including: nil) == [first])

    // Same inode, same byte length, new nanosecond timestamps: cached card must refresh.
    Thread.sleep(forTimeInterval: 0.01)
    let updated = artCard(firstID, title: "New1", content: "2222", created: 100)
    let encoded = try JSONEncoder().encode(updated)
    #expect(encoded.count == (try Data(contentsOf: firstURL)).count)
    let handle = try FileHandle(forWritingTo: firstURL)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: encoded)
    try handle.close()
    #expect(try reader.page(store, including: nil) == [updated])

    // Adding one card reuses the unchanged sibling and decodes only the new one.
    let secondID = artID("b")
    let second = artCard(secondID, title: "Second", content: "body", created: 200)
    try artWrite(second, to: fixture.root.appendingPathComponent(secondID + ".json"))
    #expect(try reader.page(store, including: nil) == [updated, second])

    // Atomic replacement changes the inode even when the id and title length are reused.
    let replaced = artCard(firstID, title: "Fresh", content: "3333", created: 50)
    try artWrite(replaced, to: firstURL)
    #expect(try reader.page(store, including: nil) == [replaced, second])

    try FileManager.default.removeItem(at: firstURL)
    #expect(try reader.page(store, including: nil) == [second])

    // The page and reader cache stay within a custom aggregate budget.
    let limitedRoot = fixture.base.appendingPathComponent("limited", isDirectory: true)
    let limited = ArtStore(root: limitedRoot,
                           limits: ArtStore.Limits(maxEncodedBytes: 800, maxAggregateBytes: 650,
                                                   maxCards: 8, maxEntries: 32))
    try limited.prepare()
    let one = try limited.publish(title: "A", kind: "text", content: "1", width: 200, height: 200)
    _ = try limited.publish(title: "B", kind: "text", content: "2", width: 200, height: 200)
    _ = try limited.publish(title: "C", kind: "text", content: "3", width: 200, height: 200)
    let limitedReader = ArtPageReader()
    let firstPage = try limitedReader.page(limited, including: one.id)
    #expect(firstPage.count == 2)
    #expect(firstPage.contains(one))
    let newest = try limited.publish(title: "D", kind: "text", content: "4", width: 200, height: 200)
    let focused = try limitedReader.page(limited, including: newest.id)
    #expect(focused.count == 2)
    #expect(focused.contains(newest))
}

@Test func artPageReaderIsThreadSafeAcrossConcurrentReloads() async throws {
    let fixture = try ArtFixture()
    defer { fixture.dispose() }
    let store = ArtStore(root: fixture.root)
    try store.prepare()
    var seeded = [ArtCard]()
    for index in 0..<8 {
        seeded.append(try store.publish(title: "Seeded \(index)", kind: "text", content: "\(index)",
                                        width: 200, height: 200))
    }
    let badID = artID("f")
    try Data("{broken".utf8).write(to: fixture.root.appendingPathComponent(badID + ".json"),
                                    options: .atomic)
    let reader = ArtPageReader()
    let expectedIDs = Set(seeded.map(\.id))
    let focusIDs = (0..<24).map { seeded[$0 % seeded.count].id }
    let pages = try await withThrowingTaskGroup(of: [ArtCard].self) { group in
        for focus in focusIDs {
            group.addTask {
                let page = try reader.page(store, including: focus)
                _ = reader.rejected
                return page
            }
        }
        var pages = [[ArtCard]]()
        for try await page in group {
            pages.append(page)
        }
        return pages
    }
    #expect(pages.count == 24)
    #expect(pages.allSatisfy { Set($0.map(\.id)) == expectedIDs })
    #expect(reader.rejected.contains(badID))
    #expect(try store.ids().subtracting(reader.rejected) == expectedIDs)

    let extra = try store.publish(title: "Extra", kind: "text", content: "x", width: 200, height: 200)
    let latest = try reader.page(store, including: nil)
    #expect(latest.count == 9)
    #expect(Set(latest.map(\.id)) == expectedIDs.union([extra.id]))
}
