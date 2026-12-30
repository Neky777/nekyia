import Darwin
import Foundation
import Testing
@testable import Desktop

private struct ReportDirectory {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    func write(_ id: String, modified: Int, started: Int = 0, status: String = "done",
               leader: String = "one", contents: String? = nil) throws {
        let url = root.appendingPathComponent(id + ".json")
        let json = """
        {"id":"\(id)","profile":"pi","status":"\(status)","leader":"\(leader)","interactive":true,"started":\(started),"report":"ok"}
        """
        try Data((contents ?? json).utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1700000000 + modified))],
                                              ofItemAtPath: url.path)
    }
}

@Test func recentReportPriorityAndReleaseAcrossLeaders() throws {
    let dir = try ReportDirectory()
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let active = String(repeating: "a", count: 24)
    let waiting = String(repeating: "b", count: 24)
    try dir.write(active, modified: 1, started: 4, status: "running")
    try dir.write(waiting, modified: 2, started: 3, status: "idle", leader: "two")
    try dir.write("latest", modified: 3, started: 5)
    var descriptors = [Int32]()
    defer { for fd in descriptors { close(fd) } }
    for id in [active, waiting] {
        let path = dir.root.appendingPathComponent(".live-" + id).path
        let fd = open(path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        try #require(fd >= 0)
        descriptors.append(fd)
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: path)
    }
    let locked = try TeamReport.readRecent(dir.root, limit: 2)
    #expect(locked.map(\.id) == [active, waiting])
    #expect(locked.map(\.status) == ["running", "idle"])
    for fd in descriptors { try #require(flock(fd, LOCK_UN) == 0) }
    let released = try TeamReport.readRecent(dir.root)
    #expect(released.map(\.id) == ["latest", active, waiting])
    #expect(released.map(\.status) == ["done", "interrupted", "done"])
    #expect(try TeamReport.readRecent(dir.root, limit: 1).first?.id == "latest")
}

@Test func recentReportLimitPrecedesValidation() throws {
    let dir = try ReportDirectory()
    defer { try? FileManager.default.removeItem(at: dir.root) }
    try dir.write("old", modified: 1, started: 90)
    try dir.write("new", modified: 2, started: 1)
    try dir.write("broken", modified: 3, contents: "{")
    try dir.write("oversized", modified: 4, contents: String(repeating: " ", count: 262145) +
                  #"{"id":"oversized","profile":"pi","status":"done"}"#)
    try dir.write("wrong", modified: 5, contents: #"{"id":"other","profile":"pi","status":"done"}"#)
    let target = dir.root.appendingPathComponent("target")
    try Data(#"{"id":"link","profile":"pi","status":"done"}"#.utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: dir.root.appendingPathComponent("link.json"), withDestinationURL: target)
    #expect(try TeamReport.readRecent(dir.root, limit: 0).isEmpty)
    #expect(try TeamReport.readRecent(dir.root, limit: 5).map(\.id) == ["new"])
    #expect(try TeamReport.readRecent(dir.root).map(\.id) == ["old", "new"])
}

@Test func recentReportTiesKeepDirectoryOrderAndMissingDirectoryThrows() throws {
    let dir = try ReportDirectory()
    defer { try? FileManager.default.removeItem(at: dir.root) }
    for i in 0..<50 { try dir.write("item-\(i)", modified: 1) }
    let files = try FileManager.default.contentsOfDirectory(at: dir.root, includingPropertiesForKeys: nil)
    let order = files.map { $0.deletingPathExtension().lastPathComponent }
    #expect(try TeamReport.readRecent(dir.root).map(\.id) == Array(order.prefix(40)))
    #expect(try TeamReport.readRecent(dir.root, limit: 2000).map(\.id) == order)
    let missing = dir.root.appendingPathComponent("missing")
    #expect(throws: (any Error).self) { try TeamReport.readRecent(missing) }
    #expect(TeamReport.recent(missing).isEmpty)
}
