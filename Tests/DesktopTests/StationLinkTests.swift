import Foundation
import Testing
@testable import Desktop

private let station = StationLink(target:"dev@work", project:"p_123", session:"s_abc",
    path:"/home/dev/.superset/worktrees/demo/existing",name:"existing",identity:"fixture")

@Test func stationIsOnlyOneRemoteLeaderEvenAfterReopening() throws {
    var workspace = Workspace()
    let project = station.makeProject(title:"Demo",color:0)
    let id = workspace.include(project)
    let key = try #require(project.leaderID)
    workspace.pin(key)
    #expect(station.suggestedName == "demo")
    #expect(project.title == "Demo · Server AI")
    #expect(workspace.include(station.makeProject(title:"Second",color:1)) == id)
    #expect(workspace.addTerminal(id,kind:.codex) == nil)
    let changed = workspace.setTeam(ProjectTeam(leader:key,profiles:[.codex],isolated:false),for:id)
    let recorded = workspace.recordMarker("abc",for:key)
    #expect(!changed && !recorded)
    let loaded = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(workspace))
    #expect(loaded.valid && loaded.projects.count == 1)
    #expect(loaded.personal.order == [key] && loaded.owner(key)?.leaderID == key)
    #expect(loaded.session(key)?.kind == .codex && loaded.project(id)?.station == station)
    var bad = project
    bad.station = nil
    #expect(!bad.validStation)
    bad = project
    bad.sessions.append(Session("Codex",agent:.codex))
    #expect(!bad.validStation)
    bad = project
    bad.remote = RemoteTarget(host:"unrelated",architecture:"station",agents:[])
    #expect(!bad.validStation)
    workspace.exclude(id)
    #expect(workspace.valid && workspace.pins.isEmpty)
}

@Test func stationRejectsMissingIdentityAndUnsafeReferences() {
    for (host,session,path,identity) in [("-x","s_abc","/test","1"),("work","../s","/test","1"),
        ("work","s_abc","/test\n","1"),("work","s_abc","/test","")] {
        #expect(!StationLink(target:host,project:"p_123",session:session,path:path,name:"Test",identity:identity).valid)
    }
}

@Test func stationPoolEditsKeepRevisionAndRespectOccupiedSeats() throws {
    let empty=StationPool(revision:19,rows:[])
    let slot=TeamSlot(kind:.codex,options:ModelChoice(model:"test-model",effort:"high"),quantity:2)
    let encoded=try empty.encode([slot])
    let restored=try JSONDecoder().decode(StationPool.self,from:Data(encoded.utf8))
    #expect(restored.revision==19 && restored.slots==[slot])
    #expect(throws:SSHIssue.self) {try empty.encode([slot,slot])}
    #expect(throws:SSHIssue.self) {try empty.encode([TeamSlot(kind:.zsh)])}
    let occupied=StationPool(revision:20,rows:[.init(harness:"claude-code",model:nil,level:nil,limit:1,used:1)])
    #expect(occupied.slots.first?.kind == .claude)
    #expect(throws:SSHIssue.self) {try occupied.encode([])}
}
