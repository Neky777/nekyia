import Foundation
import SQLite3
import Testing
@testable import Desktop

private struct Fixture {
    let root: URL
    let bin: URL
    let runtime: AgentRuntime
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NEKYIA-agent-\(UUID())", isDirectory: true)
        bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        runtime = AgentRuntime(home: root.path, inherited: [:], tools: bin.path)
    }
    func dispose() { try? FileManager.default.removeItem(at: root) }
    func tool(_ name: String, _ body: String = "exit 0") throws {
        let url = bin.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

@Test func eachWindowHasItsOwnContinuation() throws {
    let fixture = try Fixture()
    defer { fixture.dispose() }
    for name in ["codex","pi","opencode"] { try fixture.tool(name) }
    var workspace = Workspace()
    let id = workspace.include(Project(fixture.root, color: 0, sessions: [Session("Codex",agent: .codex)]))
    for kind in [AgentKind.codex, .pi, .pi, .opencode, .opencode, .zsh] {
        #expect(workspace.addTerminal(id, kind: kind) != nil)
    }
    workspace.rename(workspace.projects[0].sessions[1].id, "Сборка")
    let restored = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
    #expect(restored.valid)
    let sessions = restored.projects[0].sessions
    let plans = sessions.compactMap { fixture.runtime.launch($0, in: fixture.root) }
    try #require(plans.count == 7)
    #expect(sessions[1].title == "Сборка" && sessions[1].kind == .codex)
    #expect(plans[0].arguments.contains("--dangerously-bypass-approvals-and-sandbox"))
    #expect(!plans[0].arguments.contains("resume"))
    #expect(plans[2].arguments == ["--approve", "--session-id", sessions[2].id.uuidString.lowercased()])
    #expect(plans[2].arguments != plans[3].arguments)
    #expect(plans[4].arguments.prefix(2) == ["--auto", "--session"])
    #expect(plans[4].arguments != plans[5].arguments)
    #expect(plans[6].executable == "/bin/zsh")
    #expect(!plans.contains { $0.arguments.contains("--last") || $0.arguments.contains("--continue") })
    let legacy = Data("{\"id\":\"\(UUID())\",\"title\":\"original\"}".utf8)
    let old = try JSONDecoder().decode(Session.self, from: legacy)
    #expect(old.kind == .zsh)
}

@Test func codexUsesOnlyUnambiguousProjectIdentity() throws {
    let f = try Fixture()
    defer { f.dispose() }
    try f.tool("codex")
    let store = f.root.appendingPathComponent(".codex")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    var db: OpaquePointer?
    let result = sqlite3_open(store.appendingPathComponent("state_5.sqlite").path, &db)
    defer { sqlite3_close(db) }
    try #require(result == SQLITE_OK)
    func sql(_ text: String) throws { try #require(sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK) }
    let id = UUID().uuidString.lowercased()
    let prefix = String(id.prefix(29))
    var session = Session("Codex", agent: .codex)
    session.codexMarker = CodexHistory.marker(prefix + "...")
    try #require(session.codexMarker == prefix)
    #expect(CodexHistory.marker("some text \(id)") == nil)
    #expect(CodexHistory.marker("../../../") == nil)
    try sql("CREATE TABLE threads(id TEXT PRIMARY KEY, cwd TEXT, archived INTEGER)")
    let path = f.root.resolvingSymlinksInPath().path.replacingOccurrences(of: "'", with: "''")
    try sql("INSERT INTO threads VALUES ('\(id)', '\(path)', 0)")
    let launch = try #require(f.runtime.launch(session, in: f.root))
    #expect(launch.arguments.first == "resume" && launch.arguments.last == id)
    #expect(f.runtime.launch(session, in: f.bin)?.arguments.contains(id) == false)
    try sql("INSERT INTO threads VALUES ('\(prefix)aaaaaaa', '\(path)', 0)")
    #expect(f.runtime.launch(session, in: f.root)?.arguments.contains(id) == false)
    #expect(f.runtime.launch(session, in: f.root)?.arguments.first == "resume")
    try sql("UPDATE threads SET archived=1")
    #expect(CodexHistory.resolve(id, in: f.root, env: f.runtime.environment) == nil)
}

@Test func githubCreatesPrivateAutoInitRepositoryAndTracksDefaultBranch() throws {
    let f = try Fixture()
    defer { f.dispose() }
    func git(_ arguments: [String]) throws -> String {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.standardOutput = output
        task.standardError = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw ProjectCreation.Issue(String(decoding: data, as: UTF8.self))
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let remote = f.root.appendingPathComponent("remote.git")
    let seed = f.root.appendingPathComponent("seed")
    try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
    _ = try git(["init", "--bare", "-q", remote.path])
    _ = try git(["-C", seed.path, "init", "-q", "-b", "trunk"])
    _ = try git(["-C", seed.path, "config", "user.name", "Fixture"])
    _ = try git(["-C", seed.path, "config", "user.email", "fixture@example.com"])
    try "from GitHub\n".write(to: seed.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = try git(["-C", seed.path, "add", "README.md"])
    _ = try git(["-C", seed.path, "commit", "-qm", "initial"])
    _ = try git(["-C", seed.path, "remote", "add", "origin", remote.path])
    _ = try git(["-C", seed.path, "push", "-q", "origin", "trunk"])
    _ = try git(["-C", remote.path, "symbolic-ref", "HEAD", "refs/heads/trunk"])
    let initial = try git(["-C", seed.path, "rev-parse", "HEAD"])

    let log = f.root.appendingPathComponent("git.log")
    let script = """
    printf '%s\\n' "$*" >> '\(log.path)'
    if [ "$1" = "remote" ] && [ "$2" = "add" ] && [ "$3" = "origin" ] && [ "$4" = "https://github.com/owner/Hello-1.git" ]; then
      exec /usr/bin/git remote add origin '\(remote.path)'
    fi
    exec /usr/bin/git "$@"
    """
    try f.tool("git", script)
    try f.tool("gh", #"""
    test "$*" = "api --hostname github.com --method POST user/repos -f name=Hello-1 -F private=true -F auto_init=true" || exit 10
    printf '%s' '{"full_name":"owner/Hello-1","private":true,"default_branch":"trunk"}'
    """#)

    let job = ProjectCreation(runtime: f.runtime)
    let result = try job.create(parent: f.root, name: "Hello 1", github: true)
    #expect(result.repo == .connected("owner/Hello-1"))
    #expect(result.issue == nil)
    #expect(try git(["-C", result.folder.path, "symbolic-ref", "--short", "HEAD"]) == "trunk")
    #expect(try git(["-C", result.folder.path, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"]) == "origin/trunk")
    #expect(try git(["-C", result.folder.path, "rev-parse", "HEAD"]) == initial)
    #expect(try git(["-C", result.folder.path, "status", "--porcelain"]) == "")
    #expect(try String(contentsOf: result.folder.appendingPathComponent("README.md"), encoding: .utf8) == "from GitHub\n")
    let calls = try String(contentsOf: log, encoding: .utf8)
    #expect(calls.contains("remote add origin https://github.com/owner/Hello-1.git"))
    #expect(!calls.contains(" push "))
    let config = try String(contentsOf: result.folder.appendingPathComponent(".git/config"), encoding: .utf8)
    #expect(calls.contains("-c credential.https://github.com.helper=!gh auth git-credential fetch --no-tags origin"))
    #expect(!config.contains("token") && !config.contains("credential"))
    #expect(throws: ProjectCreation.Issue.self) { try job.create(parent: f.root, name: "Hello 1", github: true) }
    #expect(try git(["-C", seed.path, "rev-parse", "HEAD"]) == initial)
}

@Test func githubFailureKeepsLocalWorkAndNeverAttachesExistingOrPublicRepos() throws {
    let f = try Fixture()
    defer { f.dispose() }
    let job = ProjectCreation(runtime: f.runtime)
    try f.tool("gh", "exit 1")
    let result = try job.create(parent: f.root, name: "Test", github: true)
    #expect(result.issue != nil && result.repo == .pending("Test"))
    let file = result.folder.appendingPathComponent("work")
    try "saved".write(to: file, atomically: true, encoding: .utf8)

    let retryLog = f.root.appendingPathComponent("retry-gh.log")
    try f.tool("gh", "printf '%s\\n' \"$*\" >> '\(retryLog.path)'\nexit 99")
    let refused = job.setup(folder: result.folder, repo: result.repo)
    #expect(refused.issue != nil && refused.repo == .pending("Test"))
    #expect(!FileManager.default.fileExists(atPath: retryLog.path))
    let localConfig = try String(contentsOf: result.folder.appendingPathComponent(".git/config"), encoding: .utf8)
    #expect(!localConfig.contains("origin"))
    #expect(try String(contentsOf: file, encoding: .utf8) == "saved")

    try f.tool("gh", #"""
    printf '%s' '{"full_name":"owner/Public","private":false,"default_branch":"main"}'
    """#)
    let publicResult = try job.create(parent: f.root, name: "Public", github: true)
    #expect(publicResult.issue != nil && publicResult.repo == .pending("Public"))
    let publicConfig = try String(contentsOf: publicResult.folder.appendingPathComponent(".git/config"), encoding: .utf8)
    #expect(!publicConfig.contains("origin"))

    let local = try job.create(parent: f.root, name: "Папка & $(touch fake)", github: false)
    #expect(local.issue == nil && local.repo == nil)
    #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("fake").path))
    for name in ["", "   ", ".", "..", ".GiT", "/tmp", "a/b", "bad\nname"] {
        #expect(throws: ProjectCreation.Issue.self) { try job.create(parent: f.root, name: name, github: true) }
    }
}

@Test func githubDefaultBranchMustBeUsableByGit() {
    for name in ["HEAD", "refs/../main", "-option", "@", "main.lock", "x/.bad", "a//b"] {
        #expect(!ProjectCreation.validBranch(name))
    }
    #expect(ProjectCreation.validBranch("feature/HEAD"))
}

@Test func githubRetryUsesVerifiedRepositoryWithoutCreatingTwice() throws {
    let f = try Fixture()
    defer { f.dispose() }
    let ghLog = f.root.appendingPathComponent("gh.log")
    try f.tool("gh", """
    printf '%s\\n' "$*" >> '\(ghLog.path)'
    if [ "$3 $4" = "--method POST" ]; then
      printf '%s' '{"full_name":"owner/Retry","private":true,"default_branch":"main"}'
    else
      printf '%s' '{"full_name":"owner/Retry","private":true,"default_branch":"main"}'
    fi
    """)
    let state = f.root.appendingPathComponent("git-state")
    let gitLog = f.root.appendingPathComponent("git.log")
    try f.tool("git", """
    printf '%s\\n' "$*" >> '\(gitLog.path)'
    case "$*" in
      "rev-parse --verify --quiet HEAD") exit 1 ;;
      "status --porcelain --untracked-files=all") exit 0 ;;
      "remote get-url origin")
        if [ -f '\(state.path).origin' ]; then
          printf '%s' 'https://github.com/owner/Retry.git'
          exit 0
        fi
        exit 2 ;;
      "remote add origin https://github.com/owner/Retry.git")
        touch '\(state.path).origin'; exit 0 ;;
      "-c credential.https://github.com.helper=!gh auth git-credential fetch --no-tags origin")
        if [ -f '\(state.path).fetched' ]; then exit 0; fi
        touch '\(state.path).fetched'; exit 1 ;;
      "symbolic-ref --quiet --short HEAD") printf '%s' 'main'; exit 0 ;;
      "rev-parse --verify --quiet refs/remotes/origin/main") exit 0 ;;
      "rev-parse --abbrev-ref --symbolic-full-name @{upstream}") printf '%s' 'origin/main'; exit 0 ;;
      *) exit 0 ;;
    esac
    """)

    let job = ProjectCreation(runtime: f.runtime)
    let first = try job.create(parent: f.root, name: "Retry", github: true)
    #expect(first.repo == .unlinked("owner/Retry") && first.issue != nil)
    let retry = job.setup(folder: first.folder, repo: first.repo)
    #expect(retry.repo == .connected("owner/Retry") && retry.issue == nil)
    let ghCalls = try String(contentsOf: ghLog, encoding: .utf8)
    #expect(ghCalls.components(separatedBy: "--method POST").count - 1 == 1)
    #expect(ghCalls.contains("repos/owner/Retry"))
    let gitCalls = try String(contentsOf: gitLog, encoding: .utf8)
    #expect(gitCalls.components(separatedBy: "credential.https://github.com.helper=!gh auth git-credential fetch --no-tags origin").count - 1 == 2)
    #expect(!gitCalls.contains("push"))
}

@Test func nodeFromNvmAvailableWithoutLoginShell() throws {
    let f = try Fixture()
    defer { f.dispose() }
    let alias = f.root.appendingPathComponent(".nvm/alias")
    let bin = f.root.appendingPathComponent(".nvm/versions/node/v24.21.0/bin")
    for d in [alias,bin] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    try "24.21.0\n".write(to: alias.appendingPathComponent("default"), atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("node"), withDestinationURL: URL(fileURLWithPath:"/bin/echo"))
    let preferred = f.root.appendingPathComponent(".local/bin")
    try FileManager.default.createDirectory(at: preferred, withIntermediateDirectories: true)
    for dir in [bin, preferred] {
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("codex"), withDestinationURL: URL(fileURLWithPath:"/bin/echo"))
    }
    let runtime = AgentRuntime(home: f.root.path, inherited: ["CODEX_THREAD_ID":"old"])
    #expect(runtime.executable("codex") == preferred.appendingPathComponent("codex").path)
    #expect(runtime.executable("node") == bin.appendingPathComponent("node").path)
    #expect(runtime.environment["CODEX_THREAD_ID"] == nil)
}

@Test func cursorDiscoverySkipsReassignedAgentHostAndSeesRepairs() throws {
    let f = try Fixture()
    defer { f.dispose() }
    let files = FileManager.default
    let host = f.bin.appendingPathComponent("agent-host")
    let cursor = f.bin.appendingPathComponent("cursor-agent")
    let shared = f.root.appendingPathComponent(".grok/downloads")
    try files.createDirectory(at:shared, withIntermediateDirectories:true)
    let grok = shared.appendingPathComponent("agent-host-2.0-macos-aarch64")
    try "#!/bin/sh\nexit 0\n".write(to:grok, atomically:true, encoding:.utf8)
    try files.setAttributes([.posixPermissions:0o700], ofItemAtPath:grok.path)
    try files.createSymbolicLink(at:host, withDestinationURL:grok)
    try files.createSymbolicLink(atPath:cursor.path, withDestinationPath:"agent-host")
    try files.createSymbolicLink(at:f.bin.appendingPathComponent("agent"), withDestinationURL:host)
    #expect(!f.runtime.has(.cursor))
    #expect(f.runtime.launch(Session("Test",agent:.cursor), in:f.root) == nil)

    let other = f.root.appendingPathComponent("other")
    try files.createDirectory(at:other, withIntermediateDirectories:false)
    let second = other.appendingPathComponent("cursor-agent")
    try files.copyItem(at:grok, to:second)
    let runtime = AgentRuntime(home:f.root.path, inherited:[:], tools:f.bin.path + ":" + other.path)
    #expect(runtime.binary(.cursor) == second.path)
    try files.removeItem(at:host)
    try f.tool("agent-host")
    #expect(runtime.binary(.cursor) == cursor.path)
    #expect(f.runtime.has(.cursor))
}

@Test func unrelatedAgentAliasDoesNotHideALaterCursorInstall() throws {
    let f = try Fixture()
    defer { f.dispose() }
    try f.tool("agent", "exit 15")
    let files = FileManager.default
    let vendor = f.root.appendingPathComponent("cursor-agent/release")
    let other = f.root.appendingPathComponent("other bin")
    for folder in [vendor, other] {
        try files.createDirectory(at:folder, withIntermediateDirectories:true)
    }
    let target = vendor.appendingPathComponent("launcher")
    try files.copyItem(at:f.bin.appendingPathComponent("agent"), to:target)
    let link = other.appendingPathComponent("agent")
    try files.createSymbolicLink(at:link, withDestinationURL:target)
    let runtime = AgentRuntime(home:f.root.path, inherited:[:], tools:f.bin.path + ":" + other.path)
    #expect(runtime.binary(.cursor) == link.path)
    #expect(f.runtime.binary(.cursor) == nil)
}

@Test func addedCLIsAndSafeCursorDiscovery() throws {
    let f = try Fixture()
    defer { f.dispose() }
    for name in ["agy", "claude", "cursor", "agent"] { try f.tool(name) }
    #expect(!f.runtime.has(.cursor))
    try f.tool("cursor-agent")
    let cursor = try #require(f.runtime.launch(Session("Test",agent:.cursor), in:f.root))
    #expect(cursor.executable.hasSuffix("/cursor-agent") && cursor.arguments == ["--force","--trust"])
    #expect(f.runtime.launch(Session("A",agent:.agy), in:f.root)?.arguments == ["--dangerously-skip-permissions"])
    let session = Session("C",agent:.claude)
    let key = session.id.uuidString.lowercased()
    let first = try #require(f.runtime.launch(session, in:f.root))
    #expect(first.arguments == ["--dangerously-skip-permissions","--session-id",key])
    let slug = f.root.standardizedFileURL.path.replacingOccurrences(of:"[^a-zA-Z0-9]",with:"-",options:.regularExpression)
    let folder = f.root.appendingPathComponent(".claude/projects/"+slug)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    try Data().write(to:folder.appendingPathComponent(key+".jsonl"))
    #expect(f.runtime.launch(session, in:f.root)?.arguments == ["--dangerously-skip-permissions","--resume",key])
    #expect(f.runtime.launch(session, in:f.bin)?.arguments == first.arguments)
}

@Test func explicitTeamAssignmentIsScopedAndFailsClosed() throws {
    let f = try Fixture()
    defer { f.dispose() }
    for name in ["codex","pi","claude","opencode","agy","devin","agentastic","cursor-agent","daimon"] { try f.tool(name) }
    var state = Workspace()
    let sessions = [AgentKind.codex,.pi,.claude,.opencode,.agy,.devin,.agentastic,.cursor,.daimon,.zsh].map { Session($0.title,agent:$0) }
    let p = Project(f.root,color:0,sessions:sessions)
    _ = state.include(p)
    state.pin(sessions[0].id)
    let original = state.board(.project(p.id))
    let desk = state.personal
    #expect(state.project(p.id)?.team == nil)
    for session in sessions {
        let team = ProjectTeam(leader:session.id,profiles:[.pi,.agy],isolated:true,mode:.develop)
        #expect(state.setTeam(team,for:p.id) == session.kind.canLead)
        guard session.kind.canLead else { continue }
        let saved = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(state))
        #expect(saved.valid && saved.personal == desk && saved.board(.project(p.id)) == original)
        let project = try #require(saved.owner(session.id))
        #expect(project.team == team)
        #expect(throws: (any Error).self) { try f.runtime.launch(session,project:project,helper:nil) }
        let launch = try f.runtime.launch(session,project:project,helper:URL(fileURLWithPath:"/bin/echo"))
        #expect(launch.arguments.first == "lead")
        #expect(!launch.arguments.contains { $0.hasPrefix("--dangerously") || $0 == "--approve" })
        for mode in LeaderMode.allCases {
            var configured = project
            configured.team = ProjectTeam(leader:session.id,profiles:team.profiles,isolated:true,mode:mode)
            if !session.kind.supportsLead(mode) {
                #expect(throws: (any Error).self) { try f.runtime.launch(session,project:configured,helper:URL(fileURLWithPath:"/bin/echo")) }
                #expect(throws: (any Error).self) { try RemoteSSH.launchSpec(configured,session,picker:false) }
                continue
            }
            let cmd = try f.runtime.launch(session,project:configured,helper:URL(fileURLWithPath:"/bin/echo"))
            let spec = try #require(JSONSerialization.jsonObject(with:Data(cmd.arguments[1].utf8)) as? [String:Any])
            #expect(spec["mode"] as? String == mode.rawValue)
            #expect(spec["leader"] as? String == session.id.uuidString)
            #expect(Array(cmd.arguments.dropFirst(2)) == Array(launch.arguments.dropFirst(2)))
            if [.agy,.cursor,.daimon].contains(session.kind) {
                #expect(cmd.arguments.count == 4)
            }
            if !session.kind.supportsRemote {
                #expect(throws: SSHIssue.self) { try RemoteSSH.launchSpec(configured,session,picker:false) }
                continue
            }
            let remote = try RemoteSSH.launchSpec(configured,session,picker:false)
            #expect(remote["mode"] as? String == mode.rawValue)
            #expect(remote["profiles"] as? [String] == ["pi","agy"])
            let other = try RemoteSSH.launchSpec(configured,session.id == sessions[3].id ? sessions[0] : sessions[3],picker:false)
            #expect(other["mode"] == nil && other["roster"] == nil)
        }
        let other = try f.runtime.launch(sessions[3],project:project,helper:URL(fileURLWithPath:"/bin/echo"))
        #expect(other.arguments.suffix(2).first == "--session")
        #expect(!other.arguments.contains("--auto"))
    }
    let leader = try #require(state.project(p.id)?.team?.leader)
    let badWorker = state.setTeam(ProjectTeam(leader:leader,profiles:[.zsh],isolated:false),for:p.id)
    #expect(!badWorker)
    let wrongLeader = state.setTeam(ProjectTeam(leader:UUID(),profiles:[.pi],isolated:false),for:p.id)
    #expect(!wrongLeader)
    state.removeTerminal(leader)
    #expect(state.project(p.id)?.team == nil && state.valid)
}

@Test func mixedWorkerRosterUsesTheSameModelsForLocalAndLinux() throws {
    let f = try Fixture()
    defer { f.dispose() }
    try f.tool("codex")
    try f.tool("pi")
    let lead = Session("Main",agent:.codex)
    var project = Project(f.root,color:0,sessions:[lead])
    let roster = TeamRoster(lead:ModelChoice(model:"gpt-6.3-astra",effort:"max"),slots:[
        TeamSlot(kind:.codex,options:ModelChoice(model:"gpt-6.3-astra",effort:"xhigh"),quantity:2),
        TeamSlot(kind:.codex,options:ModelChoice(model:"gpt-6-luna",effort:"xhigh"),quantity:5),
        TeamSlot(kind:.pi,options:ModelChoice(model:"opencode-go/deepseek-v4.1-flash",effort:"max"),quantity:3)
    ])
    #expect(roster.limit == 10 && roster.profiles == [.codex,.pi])
    project.team = ProjectTeam(leader:lead.id,roster:roster,isolated:true,mode:.develop)
    let preset = TeamPreset(leader:.codex,roster:roster,isolated:true,mode:.develop)
    let decoded = try JSONDecoder().decode(TeamPreset.self,from:JSONEncoder().encode(preset))
    #expect(decoded.valid && decoded == preset && decoded.label.contains("×5"))
    let cmd = try f.runtime.launch(lead,project:project,helper:URL(fileURLWithPath:"/bin/echo"))
    let local = try #require(JSONSerialization.jsonObject(with:Data(cmd.arguments[1].utf8)) as? [String:Any])
    let linux = try RemoteSSH.launchSpec(project,lead,picker:false)
    for spec in [local,linux] {
        let object = try #require(spec["roster"] as? [String:Any])
        let roundTrip = try JSONDecoder().decode(TeamRoster.self,from:JSONSerialization.data(withJSONObject:object))
        #expect(roundTrip == roster)
    }
    #expect((local["profiles"] as? [String:String])?.count == 2)
    #expect(linux["profiles"] as? [String] == ["codex","pi"])
    var invalid = roster
    invalid.slots[1].options = invalid.slots[0].options
    #expect(!invalid.valid(for:.codex))
    invalid = roster
    invalid.slots[2].quantity = 14
    #expect(!invalid.valid(for:.pi))
    invalid.slots[2].quantity = 13
    #expect(invalid.valid(for:.pi))
    invalid.slots[2].options.model = "--unsafe"
    #expect(!invalid.valid(for:.pi))
    #expect(!ModelChoice(model:"name",effort:"xhigh").valid(for:.cursor))
    #expect(ModelChoice(model:"claude-opus-4-8",effort:"high").valid(for:.cursor))
    #expect(!ModelChoice(effort:"high").valid(for:.cursor))
    #expect(!ModelChoice(model:"model[fast]",effort:"high").valid(for:.cursor))
    #expect(!ModelChoice(effort:"max").valid(for:.opencode))
    #expect(TeamRoster.legacy([.codex,.pi]).limit == 4)
    let suite = "art.nekyia.pools.test." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName:suite))
    defer { prefs.removePersistentDomain(forName:suite) }
    prefs.set(try JSONEncoder().encode([roster,invalid]),forKey:"WorkerPools.v1")
    let pools = TeamRoster.savedPools(prefs)
    #expect(pools == [roster.workersOnly])
    #expect(pools.first?.lead == ModelChoice() && pools.first?.limit == 10)

}

@Test func githubTeamReportLinksOnlyToIssuesAndPullRequests() throws {
    func decode(_ metadata: String) throws -> TeamReport {
        let text = #"{"id":"1","profile":"pi","status":"idle","github":\#(metadata)}"#
        return try JSONDecoder().decode(TeamReport.self,from:Data(text.utf8))
    }
    for path in ["issues","pull"] {
        let url = "https://github.com/acme/app/\(path)/7"
        #expect(try decode(#"{"url":"\#(url)"}"#).github?.link?.absoluteString == url)
    }
    #expect(try decode(#"{"url":"https://github.com.evil/acme/app/pull/7"}"#).github?.link == nil)
    #expect(try decode("42").github == nil)
}

@Test func githubPullRequestsPersistForceIsolationAndPropagate() throws {
    let f = try Fixture()
    defer { f.dispose() }
    try f.tool("codex")
    try f.tool("pi")
    let lead = Session("Main", agent: .codex)
    let legacy = Data("""
        {"leader":"\(lead.id.uuidString)","profiles":["pi"],"isolated":false}
        """.utf8)
    let old = try JSONDecoder().decode(ProjectTeam.self, from: legacy)
    #expect(!old.github && !old.isolated)
    let enabled = ProjectTeam(leader: lead.id, profiles: [.pi], isolated: false, github: true)
    #expect(enabled.github && enabled.isolated)
    let preset = TeamPreset(leader: .codex, profiles: [.pi], isolated: false, github: true)
    #expect(preset.github && preset.isolated && preset.label.hasSuffix("  ·  PR"))
    let restored = try JSONDecoder().decode(ProjectTeam.self, from: JSONEncoder().encode(enabled))
    #expect(restored == enabled)
    var project = Project(f.root, color: 0, sessions: [lead])
    project.team = enabled
    let local = try f.runtime.launch(lead, project: project, helper: URL(fileURLWithPath: "/bin/echo"))
    let localSpec = try #require(JSONSerialization.jsonObject(with: Data(local.arguments[1].utf8)) as? [String: Any])
    #expect(localSpec["github"] as? Bool == true)
    #expect(try RemoteSSH.launchSpec(project, lead, picker: false)["github"] as? Bool == true)
    project.team = ProjectTeam(leader: lead.id, profiles: [.pi], isolated: false)
    let off = try f.runtime.launch(lead, project: project, helper: URL(fileURLWithPath: "/bin/echo"))
    let offSpec = try #require(JSONSerialization.jsonObject(with: Data(off.arguments[1].utf8)) as? [String: Any])
    #expect(offSpec["github"] == nil)
    #expect(try RemoteSSH.launchSpec(project, lead, picker: false)["github"] == nil)
}

@Test func mixedRelayRosterKeepsDaimonLocal() throws {
    let f = try Fixture()
    defer { f.dispose() }
    for name in ["codex","agy","cursor-agent","daimon"] { try f.tool(name) }
    let lead = Session("Main",agent:.codex)
    let roster = TeamRoster(lead:ModelChoice(model:"gpt-6.3-astra",effort:"max"),slots:[
        TeamSlot(kind:.agy,options:ModelChoice(effort:"high"),quantity:2),
        TeamSlot(kind:.cursor,options:ModelChoice(model:"claude-opus-4-8",effort:"high"),quantity:2),
        TeamSlot(kind:.daimon,options:ModelChoice(effort:"high"),quantity:2)
    ])
    #expect(roster.valid(for:.codex))
    var local = Project(f.root,color:0,sessions:[lead])
    local.team = ProjectTeam(leader:lead.id,roster:roster,isolated:true,mode:.develop)
    let launch = try f.runtime.launch(lead,project:local,helper:URL(fileURLWithPath:"/bin/echo"))
    let spec = try #require(JSONSerialization.jsonObject(with:Data(launch.arguments[1].utf8)) as? [String:Any])
    let profiles = spec["profiles"] as? [String:String] ?? [:]
    #expect(Set(profiles.keys) == Set(["agy","cursor","daimon"]))
    let target = RemoteTarget(host:"dev",architecture:"aarch64",agents:[.zsh,.codex,.agy,.cursor])
    #expect(target.valid)
    var remote = Project(f.root,color:1,sessions:[lead],remote:target)
    remote.team = ProjectTeam(leader:lead.id,roster:roster,isolated:true,mode:.develop)
    #expect(throws: SSHIssue.self) { try RemoteSSH.launchSpec(remote,lead,picker:false) }
    let available = Set(AgentKind.allCases.filter { remote.has($0,on:f.runtime) })
    let preset = TeamPreset(leader:.codex,roster:roster,isolated:true,mode:.develop)
    #expect(preset.valid)
    #expect(preset.resolve(in:remote,preference:.new(.codex),available:available) == nil)
}

@Test func localCatalogFiltersHiddenModelsAndUnsupportedReasoning() throws {
    let f = try Fixture()
    defer { f.dispose() }
    let env = ["CODEX_HOME":f.root.path,"PI_CODING_AGENT_DIR":f.root.path]
    let codex = #"{"models":[{"slug":"gpt-6-luna","visibility":"list","supported_reasoning_levels":[{"effort":"xhigh"},{"effort":"custom"}]},{"slug":"hidden","visibility":"hide"}]}"#
    try codex.write(to:f.root.appendingPathComponent("models_cache.json"),atomically:true,encoding:.utf8)
    let data = TeamModel.cache(.codex,environment:env)
    #expect(data == [TeamModel(id:"gpt-6-luna",levels:["xhigh"])])
    let pi = #"{"opencode-go":{"models":[{"id":"deepseek-v4.1-flash","reasoning":true,"thinkingLevelMap":{"medium":null,"xhigh":null,"max":"max"}},{"id":"fast","reasoning":false}]}}"#
    try pi.write(to:f.root.appendingPathComponent("models-store.json"),atomically:true,encoding:.utf8)
    let models = TeamModel.cache(.pi,environment:env)
    #expect(models.count == 2 && models[0].levels.contains("max") && !models[0].levels.contains("xhigh") && models[1].levels.isEmpty)
    let list = TeamModel.parse("provider model context max-out thinking images\nopencode-go deepseek-v4.1-flash 1M 384K yes yes\n",for:.pi,cached:models)
    #expect(list == [models[0]])
    #expect(list.first?.title == "DeepSeek V4.1 Flash · opencode-go")
    #expect(TeamModel.parse("warn\nprovider/id\nprovider/id",for:.opencode,cached:[]).map(\.id) == ["provider/id"])
}

@Test func teamUpdatesOnlyRestartForLeadLaunchChanges() {
    let id = UUID(), other = UUID()
    func change(_ previous: ProjectTeam?, to choice: TeamChoice, mode: LeaderMode = .develop,
                lead: ModelChoice = ModelChoice()) -> TeamChange {
        TeamChange(previous:previous,choice:choice,mode:mode,lead:lead)
    }
    let dev = ProjectTeam(leader:id,profiles:[.pi],isolated:true,mode:.develop)
    let restricted = ProjectTeam(leader:id,profiles:[.pi],isolated:false,mode:.coordinate)
    #expect(change(nil,to:.session(id)).restartReason(for:id) == nil)
    #expect(change(dev,to:.session(id)).restartReason(for:id) == nil)
    #expect(change(dev,to:.off).restartReason(for:id) == nil)
    let move = change(dev,to:.session(other))
    #expect(move.existing == [id,other])
    #expect(move.existing.compactMap { move.restartReason(for:$0) }.isEmpty)
    #expect(change(restricted,to:.session(id),mode:.coordinate).restartReason(for:id) == nil)
    #expect(change(restricted,to:.session(id)).restartReason(for:id) != nil)
    #expect(change(dev,to:.session(id),mode:.coordinate).restartReason(for:id) != nil)
    #expect(change(restricted,to:.off).restartReason(for:id) != nil)
    #expect(change(dev,to:.session(id),lead:ModelChoice(model:"other")).restartReason(for:id) != nil)
    #expect(change(dev,to:.session(id),lead:ModelChoice(effort:"high")).restartReason(for:id) != nil)
}

@Test func soloLeadersLaunchWithAnEmptyLivePool() throws {
    let f = try Fixture()
    defer { f.dispose() }
    for kind in AgentKind.allCases where kind.supportsStandby {
        try f.tool(kind == .cursor ? "cursor-agent" : kind.rawValue)
        let session = Session(kind.title, agent:kind)
        let p = Project(f.root,color:0,sessions:[session])
        let plan = try f.runtime.launch(session,project:p,helper:URL(fileURLWithPath:"/bin/echo"))
        let local = try #require(JSONSerialization.jsonObject(with:Data(plan.arguments[1].utf8)) as? [String:Any])
        #expect(local["live"] as? Int == 1 && local["standby"] as? Bool == true)
        #expect(local["mode"] as? String == "develop")
        #expect(local["leader"] as? String == session.id.uuidString)
        #expect((local["profiles"] as? [String:String])?.isEmpty == true)
        let remote = try RemoteSSH.launchSpec(p,session,picker:false)
        #expect(remote["live"] as? Int == 1 && remote["profiles"] == nil)
    }
}

@Test func agentasticOwnsAStandaloneParticleSessionAndUsesItsOwnCatalog() throws {
    let fixture = try Fixture()
    defer { fixture.dispose() }
    let catalog = #"{"models":[{"slug":"agentastic:gpt","visibility":"list","supported_reasoning_levels":[{"effort":"medium"}]},{"slug":"agentastic:particle","visibility":"list"},{"slug":"agentastic:code-free","visibility":"list"},{"slug":"particle/particle-1","visibility":"list"},{"slug":"agentastic:hidden","visibility":"hide"},{"slug":"--bad flag","visibility":"list"}]}"#
    try fixture.tool("agentastic", #"""
    test "$*" = "debug models --offline" || exit 2
    echo '\#(catalog)'
    """#)
    let runtime = fixture.runtime
    let session = Session("Particle", agent:.agentastic)
    for access in AgentAccess.allCases {
        let plan = try #require(runtime.launch(session, in:fixture.root, access:access))
        #expect(plan.executable.hasSuffix("/agentastic"))
        #expect(plan.arguments == access.arguments(.codex) + ["--no-daemon","--model","agentastic:particle","-c","model_reasoning_effort=\"max\""])
    }
    let cached = TeamModel.cache(.agentastic,environment:[:])
    let models = TeamModel.discover(.agentastic,runtime:runtime,cached:cached)
    #expect(models.map(\.id) == ["agentastic:particle","agentastic:gpt"])
    #expect(models.first?.levels == ["none","low","high","max"])
    #expect(models.last?.levels == ["medium"])
    #expect(ModelChoice.newWorker(.agentastic).valid(for:.agentastic))
    #expect(!ModelChoice(model:"agentastic:particle",effort:"medium").valid(for:.agentastic))
    #expect(AgentKind.agentastic.supportsLead(.coordinate))
    #expect(ModelChoice.newLead(.agentastic) == ModelChoice.newWorker(.agentastic))
}

@Test func daimonOpensOnlyOnMacAndResumesOnlyItsOwnSavedChat() throws {
    let fixture = try Fixture()
    defer { fixture.dispose() }
    let runtime = fixture.runtime
    let session = Session("DAIMON", agent: .daimon)
    #expect(!runtime.has(.daimon))
    try fixture.tool("daimon")
    for access in AgentAccess.allCases {
        let launch = try #require(runtime.launch(session, in: fixture.root, access: access))
        #expect(launch.executable == fixture.bin.appendingPathComponent("daimon").path)
        #expect(launch.arguments == ["--access", access == .full ? "full" : "read"])
    }
    #expect(AgentKind.daimon.canLead && AgentKind.daimon.supportsTeam)
    #expect(LeaderMode.allCases.allSatisfy(AgentKind.daimon.supportsLead))
    #expect(ModelChoice().valid(for: .daimon))
    #expect(!AgentKind.daimon.supportsRemote)
    #expect(!AgentKind.daimon.reasoningLevels.contains("ultra"))
    #expect(AgentKind.daimon.reasoningLevels.contains("persistent"))
    let other = Session("Other", agent: .codex)
    var w = Workspace()
    _ = w.include(Project(fixture.root, color: 0, sessions: [session, other]))
    let id = "0123456789abcdef0123456789abcdef"
    let title = "daimon-" + id
    func record(_ title: String, for id: UUID) -> Bool {
        w.recordDaimonTitle(title, for: id)
    }
    #expect(!record(title, for: other.id))
    #expect(record(title, for: session.id))
    #expect(!record(title, for: session.id))
    for bad in [id, title + "a", "daimon-" + String(repeating:"G", count:32), "daimon---help"] {
        #expect(!record(bad, for: session.id))
    }
    let restored = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(w))
    #expect(restored.valid)
    var saved = try #require(restored.session(session.id))
    let plan = try #require(runtime.launch(saved, in: fixture.root, access: .workspace))
    #expect(plan.arguments == ["--access","read","--resume",id])
    saved.daimonID = "--help"
    #expect(runtime.launch(saved, in: fixture.root) == nil)
    #expect(record("daimon-new", for: session.id))
    #expect(w.session(session.id)?.daimonID == nil)
    let target = RemoteTarget(host:"dev", architecture:"aarch64", agents:[.zsh,.codex])
    let remote = Project(fixture.root, color: 1, remote:target)
    #expect(!remote.has(.daimon, on:runtime))
    #expect(throws: SSHIssue.self) { try RemoteSSH.launchSpec(remote, session, picker:false) }
    let available = Set(AgentKind.allCases.filter { remote.has($0, on:runtime) })
    let leadPreset = TeamPreset(leader:.daimon, profiles:[.codex], isolated:false, mode:.develop)
    let workerPreset = TeamPreset(leader:.codex, profiles:[.daimon], isolated:false, mode:.develop)
    #expect(leadPreset.valid && workerPreset.valid)
    #expect(leadPreset.resolve(in:remote, preference:.new(.daimon), available:available) == nil)
    #expect(workerPreset.resolve(in:remote, preference:.new(.codex), available:available) == nil)
    var server = Workspace()
    let project = server.include(remote)
    #expect(server.addTerminal(project, kind:.daimon) == nil)
}

@Test func desktopAndEngineShareAnExhaustiveHarnessCatalog() throws {
    let rows = try #require(JSONSerialization.jsonObject(with:Data(harnessCatalogJSON.utf8)) as? [[String:Any]])
    let catalog = try Dictionary(uniqueKeysWithValues: rows.map { row in (try #require(row["kind"] as? String), row) })
    #expect(Set(catalog.keys) == Set(AgentKind.allCases.map(\.rawValue)))
    for kind in AgentKind.allCases {
        #expect(kind.supportsTeam == (kind != .zsh))
        #expect(kind.canLead == (kind != .zsh))
        #expect(kind.supportsRemote == (kind != .daimon))
        let entry = try #require(catalog[kind.rawValue])
        let managed = try #require(entry["managedExtensions"] as? Bool)
        #expect(kind.supportsManagedExtensions == managed)
        let modes = try #require(entry["lead"] as? [String])
        #expect(LeaderMode.allCases.filter { kind.supportsLead($0) }.map(\.rawValue) == modes)
        for mode in LeaderMode.allCases {
            let preset = TeamPreset(leader:kind,profiles:[.agentastic],isolated:true,mode:mode)
            #expect(preset.valid == kind.supportsLead(mode))
        }
    }
}

@Test func enablingDefaultParticleRosterPreservesTheActiveConversation() {
    let session = Session("Particle",agent:.agentastic)
    var change = TeamChange(previous:nil,choice:.session(session.id),mode:.develop,
                            lead:.newLead(.agentastic),sessions:[session])
    #expect(change.restartReason(for:session.id) == nil)
    change = TeamChange(previous:nil,choice:.session(session.id),mode:.coordinate,
                        lead:.newLead(.agentastic),sessions:[session])
    #expect(change.restartReason(for:session.id) != nil)
}

@Test func dedicatedLeadConfigDoesNotReplaceSoloDevinSettings() throws {
    let f = try Fixture()
    defer { f.dispose() }
    try f.tool("devin")
    let session = Session("Devin",agent:.devin)
    let p = Project(f.root,color:0,sessions:[session])
    let solo = try f.runtime.launch(session,project:p,helper:nil)
    #expect(solo.executable.hasSuffix("/devin") && !solo.arguments.contains("--config"))
    #expect(try RemoteSSH.launchSpec(p,session,picker:false)["live"] == nil)
    let change = TeamChange(previous:nil,choice:.session(session.id),mode:.develop,lead:ModelChoice(),sessions:[session])
    #expect(change.restartReason(for:session.id) != nil)
}

@Test func dedicatedLeadConfigDoesNotReplaceSoloRelaySettings() throws {
    let f = try Fixture()
    defer { f.dispose() }
    try f.tool("codex")
    let access = AgentAccess.current
    for (kind,name) in [(AgentKind.cursor,"cursor-agent"),(.agy,"agy"),(.devin,"devin"),(.daimon,"daimon")] {
        try f.tool(name)
        let session = Session(kind.title,agent:kind)
        let soloProject = Project(f.root,color:0,sessions:[session])
        let solo = try #require(f.runtime.launch(session,in:f.root))
        #expect(solo.executable.hasSuffix("/" + name))
        #expect(solo.arguments == access.arguments(kind))
        var teamProject = soloProject
        teamProject.team = ProjectTeam(leader:session.id,profiles:[.codex],isolated:false,mode:.develop)
        let launch = try f.runtime.launch(session,project:teamProject,helper:URL(fileURLWithPath:"/bin/echo"))
        #expect(launch.arguments.count == 4)
        #expect(launch.arguments[2] == kind.rawValue)
        #expect(launch.arguments[3] == solo.executable)
    }
}
