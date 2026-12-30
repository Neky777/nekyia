import Foundation
import SQLite3
import Testing
@testable import Desktop

private struct HistoryFixture {
    typealias Row = HistoryStore.Record
    let home: URL
    let store: HistoryStore
    let id = UUID().uuidString.lowercased()
    let key = "s_00112233aabb"
    var root: URL { home.appendingPathComponent("Project",isDirectory:true) }

    init() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NEKYIA-history-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        home = dir.resolvingSymlinksInPath()
        store = HistoryStore(["HOME":home.path])
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    }
    func remove() { try? FileManager.default.removeItem(at:home) }
    func write(_ data: Data, _ file:URL) throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:file)
    }
    func database(_ file:URL,_ sql:String) throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        var db:OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(file.path,&db) == SQLITE_OK)
        try #require(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
    }
    func state(_ rows:[Row]) throws {
        let snapshot:Row = ["version":1,"sessions":rows,"projects":[["id":"p","root":root.path]]]
        try write(JSONSerialization.data(withJSONObject:snapshot),store.legacy.appendingPathComponent("state.json"))
    }
    func row(_ agent:String,active:Bool = false) -> Row {
        ["kind":[agent:Row()],"status":[active ? "running" : "exited":Row()],
         "id":key,"projectID":"p","agentSessionID":id,"cwd":root.path,"title":"Test\nsession"]
    }
    func codex() throws -> URL {
        let file = home.appendingPathComponent(".codex/sessions/2026/rollout-\(id).jsonl")
        let index = home.appendingPathComponent(".codex/state_5.sqlite")
        try database(index,"""
        CREATE TABLE threads(id TEXT,cwd TEXT,rollout_path TEXT,archived INTEGER,model TEXT);
        INSERT INTO threads VALUES ('\(id)','\(root.path)','\(file.path)',0,'test');
        """)
        return file
    }
}

@Test func refreshCodexToolsAfterLastWriterCloses() throws {
    let f = try HistoryFixture()
    defer { f.remove() }
    let file = try f.codex()
    try f.write(Data([1]),file)
    try f.state([f.row("codex")])
    let directory = f.home.appendingPathComponent("Index #1 ? résumé", isDirectory:true)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    let db = directory.appendingPathComponent("state_5.sqlite")
    try FileManager.default.moveItem(at:f.home.appendingPathComponent(".codex/state_5.sqlite"),to:db)
    // A normal Codex shutdown may leave only the checkpointed main file.
    // Copy that file from the closed fixture without carrying any sidecars.
    try f.database(db,"PRAGMA journal_mode=WAL; UPDATE threads SET model='closed'; PRAGMA wal_checkpoint(TRUNCATE)")
    let idle = directory.appendingPathComponent("idle", isDirectory:true)
    try FileManager.default.createDirectory(at:idle,withIntermediateDirectories:true)
    let index = idle.appendingPathComponent("state_5.sqlite")
    try FileManager.default.copyItem(at:db,to:index)
    let original = try Data(contentsOf:index)
    let env = ["HOME":f.home.path,"CODEX_SQLITE_HOME":idle.path]
    let store = HistoryStore(env)
    let prefix = String(f.id.prefix(29))
    #expect(try CodexHistory.checkedID(f.id,in:f.root,env:env) == f.id)
    #expect(CodexHistory.resolve(prefix,in:f.root,env:env) == f.id)
    #expect(CodexHistory.resolve(f.id,in:f.home,env:env) == nil)
    #expect(store.codex(f.id,cwd:f.root.path) == file)
    let catalog = try ImportCatalog(store:store,workspace:Workspace())
    let session = try #require(catalog.rows.first?.session)
    try store.check(session,cwd:f.root.path,preparing:false)
    #expect(try Data(contentsOf:index) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath:idle.path) == ["state_5.sqlite"])

    // The archived flag is now committed only in the WAL. Falling back to
    // the previous main file here would reconnect the wrong conversation.
    var writer:OpaquePointer?
    defer { sqlite3_close(writer) }
    try #require(sqlite3_open(index.path,&writer) == SQLITE_OK)
    try #require(sqlite3_exec(writer,"PRAGMA wal_autocheckpoint=0; UPDATE threads SET archived=1",nil,nil,nil) == SQLITE_OK)
    try #require(FileManager.default.fileExists(atPath:index.path + "-wal"))
    #expect(try CodexHistory.checkedID(f.id,in:f.root,env:env) == nil)
    #expect(store.codex(f.id,cwd:f.root.path) == nil)
    #expect(throws:(any Error).self) { try store.check(session,cwd:f.root.path,preparing:false) }
}

@Test func importOnlyVerifiedMainThreadsAndCheckLiveOwner() throws {
    let f = try HistoryFixture()
    defer { f.remove() }
    let file = try f.codex()
    let compressed = file.appendingPathExtension("zst")
    try f.write(Data([1]),compressed)
    #expect(f.store.codex(f.id,cwd:f.root.path) == compressed)
    #expect(f.store.codex(f.id,cwd:f.home.path) == nil)
    try f.database(f.store.legacy.appendingPathComponent("team-v1.sqlite"),"""
    CREATE TABLE team_config_v1(value TEXT);
    INSERT INTO team_config_v1 VALUES ('{"cto":"\(f.key)"}');
    """)
    let lead = f.row("codex",active:true)
    var duplicate = lead, worker = lead, missing = lead
    duplicate["id"] = "s_aabbccddeeff"
    worker["parent"] = f.key
    missing.removeValue(forKey:"agentSessionID")
    try f.state([lead,duplicate,worker,missing,f.row("zsh")])
    var workspace = Workspace()
    let prior = Project(f.root,color:1)
    _ = workspace.include(prior)
    let list = try ImportCatalog(store:f.store,workspace:workspace)
    #expect(list.rows.count == 1 && list.children == 1 && list.existing == 1 && list.unresolved == 2)
    let item = try #require(list.rows.first)
    #expect(item.active && item.link.wasLeader && item.title == "Test session")
    let merged = try list.merging(into:workspace,selected:[f.key])
    let restored = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(merged))
    let p = try #require(restored.project(prior.id))
    let s = try #require(p.sessions.last)
    #expect(restored.valid && p.board.visible == prior.board.visible && p.board.hidden == [s.id])
    #expect(p.team == nil && s.codexMarker == f.id && s.historyID == f.id)
    #expect(try ImportCatalog(store:f.store,workspace:restored).rows.isEmpty)
    #expect(throws: (any Error).self) { try f.store.check(s,cwd:f.root.path,preparing:true) }
    try f.state([f.row("codex")])
    try f.store.check(s,cwd:f.root.path,preparing:false)
    try f.database(f.home.appendingPathComponent(".codex/state_5.sqlite"),"UPDATE threads SET archived=1")
    #expect(throws: (any Error).self) { try f.store.check(s,cwd:f.root.path,preparing:true) }
    #expect(try ImportCatalog(store:f.store,workspace:workspace).rows.isEmpty)
}

@Test func piHistoryIsCopiedOnlyOnResumeAndNeverOverwritten() throws {
    let f = try HistoryFixture()
    defer { f.remove() }
    let file = f.store.legacy.appendingPathComponent("sessions/\(f.key)/provider/time_\(f.id).jsonl")
    let header = try JSONSerialization.data(withJSONObject:["type":"session","id":f.id,"cwd":f.root.path])
    try f.write(header,file)
    try f.state([f.row("pi")])
    let list = try ImportCatalog(store:f.store,workspace:Workspace())
    let row = try #require(list.rows.first)
    let copy = f.store.piCopy(row.link)
    try f.store.check(row.session,cwd:f.root.path,preparing:false)
    #expect(!FileManager.default.fileExists(atPath:copy.path))
    try f.store.check(row.session,cwd:f.root.path,preparing:true)
    #expect(try Data(contentsOf:copy) == header)
    let newer = header + Data("\n{}\n".utf8)
    try newer.write(to:copy)
    try f.store.check(row.session,cwd:f.root.path,preparing:true)
    #expect(try Data(contentsOf:copy) == newer)
    #expect(try Data(contentsOf:file) == header)
    #expect(try FileManager.default.attributesOfItem(atPath:copy.path)[.posixPermissions] as? Int == 0o600)
}

@Test func restoringSplitsPrunesWorkersWithoutBlankCells() {
    typealias Row = HistoryStore.Record
    let a = UUID(), b = UUID(), c = UUID()
    func pane(_ key:String) -> Row { ["type":"pane","sessionId":key,"id":"pane-"+key] }
    let nested:Row = ["axis":"vertical","first":pane("worker"),"second":pane("a"),"fraction":0.5]
    let split:Row = ["axis":"horizontal","fraction":0.65,"first":nested,"second":pane("b")]
    let layout = OldLayout(tab:["layout":split,"hidden":[pane("c")],"focusedPane":"pane-b","zoomedPane":"pane-b"])
    let board = layout.board(["a":a,"b":b,"c":c],order:[c,b,a])
    #expect(board.valid && board.visible == [a,b] && board.hidden == [c])
    #expect(board.focus == b && board.zoom == b)
    #expect(board.geometry.x == [0,0.65,1] && board.geometry.y == [[0,1],[0,1]])
}

@Test func openCodeReadsOneSchemaForEachConversation() throws {
    let f = try HistoryFixture()
    defer { f.remove() }
    let id = "ses_aBcDeFgHiJKlMnOp"
    var row = f.row("opencode")
    row["agentSessionID"] = id
    try f.state([row])
    let file = URL(fileURLWithPath:f.store.openCodeDB)
    let data = #"{"role":"assistant","modelID":"legacy","model":{"id":"current"},"tokens":{"input":10,"output":11,"reasoning":4,"cache":{"read":12,"write":2}},"cost":0.01}"#
    try f.database(file,"""
    CREATE TABLE session_v2(id TEXT,directory TEXT);
    INSERT INTO session_v2 VALUES ('\(id)','\(f.root.path)');
    CREATE TABLE session_message(session_id TEXT,type TEXT,time_created INTEGER,data TEXT);
    INSERT INTO session_message VALUES ('\(id)','assistant',1800000000000,'\(data)');
    INSERT INTO session_message VALUES ('\(id)','user',1800000000000,'\(data)');
    CREATE TABLE message(session_id TEXT,time_created INTEGER,data TEXT);
    INSERT INTO message VALUES ('\(id)',1800000000000,'\(data)');
    """)
    let list = try ImportCatalog(store:f.store,workspace:Workspace())
    let workspace = try list.merging(into:Workspace(),selected:[f.key])
    let reader = UsageReader(env:f.store.env,projects:workspace.projects,reports:[:],remote:[:])
    let entries = reader.collect()
    #expect(entries.count == 1 && entries.first?.model == "current")
    let count = try #require(entries.first?.meter)
    #expect(count.input == 24 && count.cached == 12 && count.output == 15 && count.price == 0.01)
    try f.database(file,"DROP TABLE session_v2")
    let fallback = reader.collect()
    #expect(fallback.count == 1 && fallback.first?.model == "legacy")
}

@Test func compressedCodexCountsUsageWithoutRewritingHistory() throws {
    let tool = ["/usr/bin/zstd","/opt/homebrew/bin/zstd","/usr/local/bin/zstd"].first(where:FileManager.default.isExecutableFile(atPath:))
    guard let tool else { return }
    let f = try HistoryFixture()
    defer { f.remove() }
    let file = try f.codex()
    let token = #"{"timestamp":"2026-12-24T01:03:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":31,"cached_input_tokens":30,"output_tokens":9},"total_token_usage":{"total_tokens":40}}}}"#
    try f.write(Data((String(repeating:"X",count:1_200_000)+"\n"+token+"\n"+token+"\n").utf8),file)
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath:tool)
    zip.arguments = ["-q","--rm","--",file.path]
    try zip.run()
    zip.waitUntilExit()
    try #require(zip.terminationStatus == 0)
    try f.state([f.row("codex")])
    let list = try ImportCatalog(store:f.store,workspace:Workspace())
    let workspace = try list.merging(into:Workspace(),selected:[f.key])
    let reader = UsageReader(env:f.store.env,projects:workspace.projects,reports:[:],remote:[:])
    let entries = reader.collect()
    #expect(entries.count == 1 && entries.first?.meter?.cached == 30 && entries.first?.meter?.price == nil)
    #expect(!FileManager.default.fileExists(atPath:file.path))
    #expect(HistoryStore.regular(file.appendingPathExtension("zst")))
}


@Test func refreshedUsageSeesAppendsAndIgnoresReplacedSymlinks() throws {
    let f = try HistoryFixture()
    defer { f.remove() }
    let file = try f.codex()
    let token = #"{"timestamp":"2026-12-24T01:03:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":1},"total_token_usage":{"total_tokens":11}}}}"#
    try f.write(Data((token+"\n").utf8),file)
    try f.state([f.row("codex")])
    let list = try ImportCatalog(store:f.store,workspace:Workspace())
    let workspace = try list.merging(into:Workspace(),selected:[f.key])
    let reader = UsageReader(env:f.store.env,projects:workspace.projects,reports:[:],remote:[:])
    #expect(reader.collect().count == 1)
    #expect(reader.collect().count == 1)
    let next = token.replacingOccurrences(of:"tokens\":11",with:"tokens\":22")
    let handle = try FileHandle(forWritingTo:file)
    try handle.seekToEnd()
    try handle.write(contentsOf:Data((next+"\n").utf8))
    try handle.close()
    #expect(reader.collect().count == 2)
    let moved = f.home.appendingPathComponent("other.jsonl")
    try FileManager.default.moveItem(at:file,to:moved)
    try FileManager.default.createSymbolicLink(at:file,withDestinationURL:moved)
    #expect(reader.collect().isEmpty)
    #expect(try ImportCatalog(store:f.store,workspace:Workspace()).rows.isEmpty)
}

@Test func idleCodexRecoveryRequiresMatchingHistoryAndBothProcessesGone() throws {
    let f = try HistoryFixture()
    defer { f.remove() }
    let store = f.store
    let base = store.legacyHolders.appendingPathComponent(f.key)
    defer {try? FileManager.default.removeItem(at: store.legacyHolders)}
    var row = f.row("codex")
    row["status"] = ["idle":HistoryFixture.Row()]
    row["createdAt"] = 1234
    try f.state([row])
    let file = try f.codex()
    try f.write(Data([1]),file)
    try f.write(Data(),store.legacy.appendingPathComponent("daemon.lock"))
    let link = HistoryLink(source:f.key,conversation:f.id,wasLeader:true)
    var session = Session("history",agent:.codex)
    session.history = link
    session.codexMarker = f.id
    let project = Project(f.root,color:0,sessions:[session])
    var workspace = Workspace()
    _ = workspace.include(project)
    let args = [session.id.uuidString]
    #expect(workspace.soloImports(args)?.project == project.id)
    #expect(workspace.soloImports(args + args) == nil)
    #expect(workspace.soloImports(args + ["bad"]) == nil)
    let dir = store.legacy.appendingPathComponent("sessions/"+f.key)
    func write(_ obj: [String:Any], _ url:URL) throws {
        try f.write(JSONSerialization.data(withJSONObject:obj), url)
    }
    try write(["sessionId":f.key,"agentSessionID":f.id,"cwd":f.root.path,"createdAt":1234],dir.appendingPathComponent("recovery.json"))
    let child = ["pid":Int32.max]
    try write(["sessionId":f.key,"recordCreatedAt":1234,"child":child,"epochOffset":4],dir.appendingPathComponent("completed-run.json"))
    try write(["childIdentity":child,"childPID":Int32.max,"epochOffset":4],base.appendingPathExtension("child"))
    try f.write(Data(String(getpid()).utf8),base.appendingPathExtension("pid"))
    #expect(throws: (any Error).self) { try store.check(session,cwd:f.root.path,preparing:true) }
    try f.write(Data(String(Int32.max).utf8),base.appendingPathExtension("pid"))
    try store.check(session,cwd:f.root.path,preparing:true)
    let fd = open(store.legacy.appendingPathComponent("daemon.lock").path,O_RDWR)
    try #require(fd >= 0)
    defer {close(fd)}
    try #require(flock(fd,LOCK_EX|LOCK_NB)==0)
    #expect(!store.abandonedLocalCodex(row,link:link,cwd:f.root.path))
    flock(fd,LOCK_UN)
    try write(["childIdentity":child,"childPID":Int32.max,"epochOffset":5],base.appendingPathExtension("child"))
    #expect(!store.abandonedLocalCodex(row,link:link,cwd:f.root.path))
}
