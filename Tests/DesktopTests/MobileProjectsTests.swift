import Foundation
import Testing
@testable import Desktop

@Test func mobileProjectsIncludesIdleAndRemoteFolders() throws {
    let url = URL(fileURLWithPath:"/fixture/App")
    let local = Project(url,color:0)
    let server = Project(url,color:1,remote:RemoteTarget(host:"dev@work",architecture:"aarch64",agents:[.zsh]))
    let empty = Project(URL(fileURLWithPath:"/fixture/empty"),color:2,sessions:[])
    let rows = MobileProjects.list([server,local,empty]) { $0 == local.sessions.first?.id }
    #expect(rows.compactMap { $0["id"] as? String } == [server,local,empty].map { $0.id.uuidString })
    #expect(rows.compactMap { $0["live"] as? Int } == [0,1,0])
    #expect(rows[0]["place"] as? String == "dev@work")
    #expect(rows[2]["total"] as? Int == 0)
    let json = String(decoding:try JSONSerialization.data(withJSONObject:rows),as:UTF8.self)
    #expect(!json.contains("fixture"))
}

@Test func mobileFolderNamesAndCreationScope() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at:base) }
    let url = base.appendingPathComponent("root")
    try fm.createDirectory(at:url,withIntermediateDirectories:true)
    let root = try #require(MobileProjects.Root(url))
    for name in [""," ",".","..","../App","x/y","/tmp","a:b","a\\b"," .git","a\nb","x\u{202E}x","x\u{0}y",String(repeating:"я",count:130)] {
        #expect(root.child(name) == nil)
    }
    let data = ["request":UUID().uuidString,"name":"  Новый проект  ","agent":AgentKind.zsh.rawValue,"parent":"/tmp"]
    #expect(throws:MobileProjects.Failure.readonly) { _ = try MobileProjects.Request(data,root:nil,agents:[.zsh]) }
    #expect(throws:MobileProjects.Failure.invalid) { _ = try MobileProjects.Request(data,root:root,agents:[]) }
    let request = try MobileProjects.Request(data,root:root,agents:[.zsh])
    let target = try root.makeFolder(request.name)
    #expect(target.lastPathComponent == "Новый проект")
    #expect(target.deletingLastPathComponent().path == root.url.path)
    #expect(throws:MobileProjects.Failure.exists) { _ = try root.makeFolder(request.name) }
    try fm.createSymbolicLink(at:url.appendingPathComponent("link"),withDestinationURL:base)
    #expect(throws:MobileProjects.Failure.exists) { _ = try root.makeFolder("link") }
    try fm.moveItem(at:url,to:base.appendingPathComponent("original"))
    try fm.createDirectory(at:url,withIntermediateDirectories:false)
    #expect(throws:MobileProjects.Failure.failed) { _ = try root.makeFolder("swapped") }
    #expect(!fm.fileExists(atPath:url.appendingPathComponent("swapped").path))
}

@Test func mobileProjectSurvivesWorkspaceRestore() throws {
    let key = "mobile." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName:key))
    defer { prefs.removePersistentDomain(forName:key) }
    let journal = WorkspaceJournal(prefs:prefs,key:"Folders.v1")
    let original = Project(URL(fileURLWithPath:"/fixture/Desktop"),color:0)
    var before = Workspace()
    _ = before.include(original)
    let path = URL(fileURLWithPath:"/fixture/Phone")
    let (next,new) = try MobileProjects.adding(folder:path,kind:.codex,to:before)
    #expect(before.projects.count == 1)
    #expect(throws:MobileProjects.Failure.exists) { _ = try MobileProjects.adding(folder:path,kind:.zsh,to:next) }
    try journal.save(next)
    let restored = try #require(journal.restore())
    #expect(restored.projects.map(\.id) == [original.id,new.id])
    #expect(restored.project(new.id)?.sessions.map(\.kind) == [.codex])
}

@Test func oneMobilePairingRemembersCreatesBeyond128WithoutReplayingAnything() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:base) }
    let root = try #require(MobileProjects.Root(base))
    func request(_ name:String, _ id:UUID = UUID()) throws -> MobileProjects.Request {
        try MobileProjects.Request(["request":id.uuidString,"name":name,"agent":AgentKind.zsh.rawValue],root:root,agents:[.zsh])
    }
    var history = MobileProjects.CreationHistory()
    let original = try request("First")
    history.accept(original)
    for i in 2...140 {
        let next = try request("Item \(i)")
        #expect(history.match(next) == .new)
        history.accept(next)
        #expect(history.match(next) == .current)
        let changed = try request("Other", next.request)
        #expect(history.match(changed) == .consumed)
        #expect(history.match(original) == .consumed)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:base.path).isEmpty)
}
