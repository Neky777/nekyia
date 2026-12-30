import AppKit
import Foundation
import Testing
@testable import Desktop

@MainActor
@Test func prismGitPanelRejectsRemoteAndStationProjects() async throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let remoteTarget = RemoteTarget(host: "dev@example.invalid", architecture: "aarch64", agents: [.zsh])
    let remoteProject = Project(root.appendingPathComponent("remote", isDirectory: true),
                                color: 0, remote: remoteTarget)
    let remotePanel = PrismGitPanel(project: remoteProject)
    remotePanel.autoWatch = false
    remotePanel.refresh()
    await remotePanel.waitForPendingWork()
    #expect(remotePanel.gateError == .remoteProject)
    #expect(remotePanel.snapshot == nil)
    #expect(remotePanel.displayedDiff.isEmpty)
    #expect(remotePanel.openPath == nil)

    let stationTarget = RemoteTarget(host: "bta", architecture: "station", agents: [])
    var stationProject = Project(root.appendingPathComponent("station", isDirectory: true),
                                 color: 1, remote: stationTarget)
    stationProject.station = StationLink(target: "bta", project: "p_000000", session: "s_000000",
                                         path: stationProject.path, name: "Station", identity: "identity")
    let stationPanel = PrismGitPanel(project: stationProject)
    stationPanel.autoWatch = false
    stationPanel.refresh()
    await stationPanel.waitForPendingWork()
    #expect(stationPanel.gateError == .stationProject)
    #expect(stationPanel.snapshot == nil)
    #expect(!FileManager.default.fileExists(atPath: remoteProject.path))
    #expect(!FileManager.default.fileExists(atPath: stationProject.path))
}

@MainActor
@Test func prismGitPanelLoadsDiffOpensRelativePathAndKeepsReviewMarks() async throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try prismGitMakeRepo(root)
    try prismGitWrite("one\ntwo\n", to: root.appendingPathComponent("a.txt"))
    try prismGitWrite("new\n", to: root.appendingPathComponent("new.txt"))

    let panel = PrismGitPanel(project: Project(root, color: 0))
    panel.autoWatch = false
    await panel.waitForPendingWork()
    #expect(panel.gateError == nil)
    #expect(panel.snapshot?.branch.name == "main")
    #expect(panel.snapshot?.changes.count == 2)
    #expect(panel.currentTab == .changes)

    panel.selectFile(path: "a.txt", side: .unstaged)
    await panel.waitForPendingWork()
    #expect(panel.selection == .file(.unstaged, "a.txt"))
    #expect(panel.displayedDiff.additions == 1 && panel.displayedDiff.deletions == 0)
    let matches57 = panel.displayedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "two" && $0.newNumber == 2 })
    #expect(matches57)
    #expect(panel.openPath == "a.txt")

    var opened = [String]()
    panel.onOpen = { opened.append($0) }
    panel.openSelectedInEditor()
    #expect(opened == ["a.txt"])

    panel.toggleViewed(side: .unstaged, path: "a.txt")
    #expect(panel.isViewed(side: .unstaged, path: "a.txt"))
    #expect(panel.review.viewed.count == 1)

    // A new agent file must appear without discarding the existing mark.
    try prismGitWrite("three\n", to: root.appendingPathComponent("third.txt"))
    panel.refresh()
    await panel.waitForPendingWork()
    #expect(panel.snapshot?.changes.count == 3)
    #expect(panel.isViewed(side: .unstaged, path: "a.txt"))
    #expect(!panel.isViewed(side: .unstaged, path: "new.txt"))
    #expect(panel.selection == .file(.unstaged, "a.txt"))

    // When the agent edits that same file, its exact signature changes. The
    // old mark is dropped and the new diff is loaded, while the file on disk
    // and the new contents are preserved untouched.
    try prismGitWrite("one\ntwo\nthree\n", to: root.appendingPathComponent("a.txt"))
    panel.refresh()
    await panel.waitForPendingWork()
    #expect(!panel.isViewed(side: .unstaged, path: "a.txt"))
    #expect(panel.selection == .file(.unstaged, "a.txt"))
    let matches86 = panel.displayedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "three" })
    #expect(matches86)
    #expect(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8) == "one\ntwo\nthree\n")

    let commit = try #require(panel.snapshot?.commits.first?.hash)
    panel.selectCommit(hash: commit)
    await panel.waitForPendingWork()
    #expect(panel.selection == .commit(commit))
    #expect(panel.currentTab == .history)
    #expect(panel.openPath == nil)
    let matches95 = panel.displayedDiff.lines.contains(where: { $0.kind == .meta && $0.text.hasPrefix("commit ") })
    #expect(matches95)
    let matches96 = panel.displayedDiff.lines.contains(where: { $0.kind == .addition && $0.text == "one" })
    #expect(matches96)
}

// Simulate AppKit visibility without ordering a test window on screen.
private final class GitPanelWindow: NSWindow {
    var minimized = false
    override var isMiniaturized: Bool { minimized }
    override var occlusionState: NSWindow.OcclusionState { .visible }
}

@MainActor
@Test func prismGitPanelRefreshesAutomaticallyWhenAgentChangesFiles() async throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try prismGitMakeRepo(root)

    // Only mounted Git panels watch the working tree.
    _ = NSApplication.shared
    let window = GitPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 520),
                                styleMask: .borderless, backing: .buffered, defer: false)
    let panel = PrismGitPanel(project: Project(root, color: 0))
    let card = NSView(frame: window.frame)
    window.contentView?.addSubview(card)
    panel.frame = card.bounds
    card.addSubview(panel)
    defer { window.contentView = nil }
    await panel.waitForPendingWork()
    #expect(panel.snapshot?.changes.isEmpty == true)

    card.isHidden = true
    try prismGitWrite("hidden\n", to: root.appendingPathComponent("hidden.txt"))
    try await Task.sleep(for: .milliseconds(800))
    await panel.waitForPendingWork()
    #expect(panel.snapshot?.changes.isEmpty == true)
    panel.refresh()
    await panel.waitForPendingWork()
    #expect(panel.snapshot?.changes.count == 1)

    window.minimized = true
    NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
    try prismGitWrite("later\n", to: root.appendingPathComponent("later.txt"))
    card.isHidden = false
    #expect(!panel.loading)
    window.minimized = false
    NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)
    #expect(panel.loading)
    await panel.waitForPendingWork()
    #expect(panel.snapshot?.changes.count == 2)
    NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
    #expect(!panel.loading)

    try prismGitWrite("agent output\n", to: root.appendingPathComponent("agent.txt"))
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline {
        if panel.snapshot?.changes.contains(where: { $0.path == "agent.txt" }) == true { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    let matches115 = panel.snapshot?.changes.contains(where: { $0.path == "agent.txt" }) == true
    #expect(matches115)
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("agent.txt").path))
}

@MainActor
@Test func prismGitPanelAdaptsBetween500And1200Points() async throws {
    let root = try prismGitTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try prismGitMakeRepo(root)
    try prismGitWrite("changed\n", to: root.appendingPathComponent("a.txt"))

    let panel = PrismGitPanel(project: Project(root, color: 0))
    panel.autoWatch = false
    await panel.waitForPendingWork()

    for width: CGFloat in [500, 760, 1200] {
        panel.frame = CGRect(x: 0, y: 0, width: width, height: 480)
        panel.needsLayout = true
        panel.layoutSubtreeIfNeeded()
        #expect(panel.bounds.width == width)
        for view in panel.subviews where !view.isHidden {
            #expect(view.frame.width >= 0)
            #expect(view.frame.minX >= -0.5)
            #expect(view.frame.maxX <= width + 0.5)
        }
    }
}
