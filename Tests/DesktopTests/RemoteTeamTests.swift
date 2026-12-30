import Foundation
import Testing
import SQLite3
@testable import Desktop

@Test func projectIdentityIncludesHostWithoutChangingLocalReferences() throws {
    let folder = URL(fileURLWithPath:"/home/team/sample",isDirectory:true)
    let remote = RemoteTarget(host:"user@nky-lab",architecture:"aarch64",agents:[.zsh])
    let local = Project(folder,color:0)
    var w = Workspace()
    let before = w.include(local)
    let first = Project(folder,color:1,remote:remote)
    let second = w.include(first)
    w.pin(first.sessions[0].id)
    w.pin(local.sessions[0].id)
    let updated = RemoteTarget(host:remote.host,architecture:"x86_64",agents:[.zsh,.pi])
    #expect(w.include(Project(folder,color:2,remote:updated)) == second)
    #expect(w.project(second)?.remote == updated)
    #expect(w.project(before)?.remote == nil)
    let saved = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(w))
    #expect(saved.valid && saved.projects.count == 2 && saved.personal.order == w.pins)
    #expect(saved.owner(first.sessions[0].id)?.id == second)
    #expect(saved.owner(local.sessions[0].id)?.id == before)
}

@Test func sshOnlyAcceptsHostNamesAndExplicitImagePaths() {
    for bad in ["-F","@host","a@@b","test@-o","a\nb","a;date","foo:21","server/../../x","test @example.org",""] {
        #expect(!RemoteTarget.accepts(bad))
    }
    #expect(RemoteTarget.accepts("nky-lab"))
    #expect(RemoteTarget.accepts("me@dev.example.org"))
    #expect(RemoteSSH.imagePath("sandbox:/mnt/data/Lab%20picture.png") == "/mnt/data/Lab picture.png")
    for bad in ["file:///mnt/data/file.png","/mnt/data/../a.png","/mnt/data/%2e%2e/a.png","/tmp/x.png",
                "sandbox:/mnt/data/key","sandbox:/mnt/data/x.jpg.sh","/mnt/data/x%00.png"] {
        #expect(RemoteSSH.imagePath(bad) == nil)
    }
}

@Test func presetRemainsAnUnappliedPortableChoice() throws {
    let cli = Session("Pi",agent:.pi)
    let project = Project(URL(fileURLWithPath:"/tmp/test"),color:0,sessions:[cli])
    let p = TeamPreset(leader:.pi,profiles:[.codex,.claude],isolated:true)
    #expect(p.resolve(in:project,preference:.off,available:[.pi,.codex]) == nil)
    #expect(p.resolve(in:project,preference:.off,available:[.pi,.codex,.claude]) == .session(cli.id))
    #expect(p.resolve(in:project,preference:.new(.pi),available:[.pi,.codex,.claude]) == .new(.pi))
    #expect(project.team == nil && project.sessions.count == 1)
    let data = try JSONEncoder().encode(p)
    #expect(!String(decoding:data,as:UTF8.self).contains(cli.id.uuidString))
    #expect(try JSONDecoder().decode(TeamPreset.self,from:data) == p)
}

@Test func projectAndPresetPermissionsSurviveRelaunchAndDefaultToDelegation() throws {
    let leader = Session("Pi",agent:.pi)
    let oldTeam = Data(#"{"leader":"\#(leader.id.uuidString)","profiles":["codex"],"isolated":false}"#.utf8)
    let oldPreset = Data(#"{"leader":"pi","profiles":["codex"],"isolated":false}"#.utf8)
    let decoder = JSONDecoder()
    let team = try decoder.decode(ProjectTeam.self,from:oldTeam)
    let preset = try decoder.decode(TeamPreset.self,from:oldPreset)
    #expect(team.mode == .coordinate && preset.mode == .coordinate)
    var first = Project(URL(fileURLWithPath:"/tmp/alpha"),color:0,sessions:[leader])
    first.team = ProjectTeam(leader:leader.id,profiles:team.profiles,isolated:false,mode:.develop)
    let next = Session("Pi",agent:.pi)
    var second = Project(URL(fileURLWithPath:"/tmp/bravo"),color:1,sessions:[next])
    second.team = ProjectTeam(leader:next.id,profiles:team.profiles,isolated:false)
    var workspace = Workspace()
    _ = workspace.include(first)
    _ = workspace.include(second)
    let saved = try decoder.decode(Workspace.self,from:JSONEncoder().encode(workspace))
    #expect(saved.valid && saved.project(first.id)?.team?.mode == .develop)
    #expect(saved.project(second.id)?.team?.mode == .coordinate)
    let coding = TeamPreset(leader:.pi,profiles:preset.profiles,isolated:false,mode:.develop)
    #expect(coding != preset && coding.label != preset.label)
    let name = "art.nekyia.teams.test." + UUID().uuidString
    let settings = try #require(UserDefaults(suiteName:name))
    defer { settings.removePersistentDomain(forName:name) }
    settings.set(try JSONEncoder().encode([preset,coding]),forKey:"TeamPresets.v1")
    #expect(TeamPreset.read(settings) == [preset,coding])
}

@Test func workerUsageDoesNotDoubleCountRestoredConversation() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at:home) }
    let folder = home.appendingPathComponent("Aurora",isDirectory:true)
    let sessions = home.appendingPathComponent(".codex/sessions")
    let reports = home.appendingPathComponent("reports")
    for dir in [folder,sessions,reports] { try fm.createDirectory(at:dir,withIntermediateDirectories:true) }
    let id = "11111111-2222-7333-8444-555555555555"
    var session = Session("Codex",agent:.codex)
    session.codexMarker = id
    var duplicate = Session("Resumed",agent:.codex)
    duplicate.codexMarker = id
    let p = Project(folder,color:1,sessions:[session,duplicate])
    let file = sessions.appendingPathComponent("test-\(id).jsonl")
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    #expect(sqlite3_open(home.appendingPathComponent(".codex/state_5.sqlite").path,&db) == SQLITE_OK)
    let sql = """
    CREATE TABLE threads(id TEXT,cwd TEXT,rollout_path TEXT,model TEXT,archived INTEGER);
    INSERT INTO threads VALUES ('\(id)','\(folder.path)','\(file.path)','example',0);
    """
    #expect(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
    let report = """
    {"id":"111122223333444455556666","thread":"\(id)","profile":"codex","started":100,"finished":200,"status":"done","usage":{"input":50,"cached":20,"output":2}}
    """
    try Data(report.utf8).write(to:reports.appendingPathComponent("111122223333444455556666.json"))
    var lines = ""
    for (time,total) in [("02:30",52),("12:30",104),("12:31",104)] {
        lines += """
        {"timestamp":"1970-01-01T00:\(time)Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\(total)},"last_token_usage":{"input_tokens":50,"cached_input_tokens":20,"output_tokens":2}}}}

        """
    }
    try Data(lines.utf8).write(to:file)
    let reader = UsageReader(env:["HOME":home.path],projects:[p],reports:[p.id:reports],remote:[:])
    let rows = reader.collect()
    let totals = UsageTotals(rows)
    #expect(rows.filter(\.worker).count == 1)
    #expect(rows.count == 2 && totals.input == 100 && totals.cached == 40 && totals.output == 4)
    #expect(totals.priced == 0 && totals.fields.last == "—")
    #expect(Meter(10,11,1) == nil)
    // A repeated token counter can still carry a new quota observation.
    lines += """
    {"timestamp":"1970-01-01T00:12:32Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":31.5,"window_minutes":300,"resets_at":1500}}}}

    """
    try Data(lines.utf8).write(to:file)
    for _ in 0..<2 {
        let snapshot = reader.snapshot()
        #expect(snapshot.rows.count == 2)
        #expect(snapshot.quotas(at:Date(timeIntervalSince1970:800)).first?.remainingPercent == 68.5)
        #expect(snapshot.quotas(at:Date(timeIntervalSince1970:1600)).isEmpty)
    }
}

@Test func githubSkillsArePinnedAndSkipSymlinksAndUntrustedHosts() async throws {
    for bad in ["https://github.com.bad/a/b","https://me@github.com/a/b","file:///tmp/example",
                "https://github.com/foo/bar/tree/main/../outside","https://github.com/foo/bar/blob/main/other"] {
        #expect(throws: (any Error).self) { try SkillSource(bad) }
    }
    let source = try SkillSource("https://github.com/example/tools/blob/main/skills/check/SKILL.md")
    let hash = String(repeating:"d",count:40)
    let bytes = Data("---\nname: check\ndescription: demo\n---\n".utf8)
    let pack = try await source.load { url in
        if url.hasSuffix("/commits/main") { return Data("{\"sha\":\"\(hash)\"}".utf8) }
        if url.contains("/git/trees/\(hash)") {
            return Data("""
            {"truncated":false,"tree":[{"type":"blob","mode":"100644","path":"skills/check/SKILL.md","size":\(bytes.count)},{"type":"blob","mode":"100644","path":"other/SKILL.md","size":2}]}
            """.utf8)
        }
        #expect(url == "https://raw.githubusercontent.com/example/tools/\(hash)/skills/check/SKILL.md")
        return bytes
    }
    #expect(pack.files.count == 1 && pack.files.first?.1 == bytes && pack.name == "check")
    await #expect(throws:(any Error).self) {
        try await source.load { url in
            if url.hasSuffix("/commits/main") { return Data("{\"sha\":\"\(hash)\"}".utf8) }
            return Data(#"{"truncated":false,"tree":[{"type":"blob","mode":"120000","path":"skills/check/SKILL.md","size":2}]}"#.utf8)
        }
    }
}
