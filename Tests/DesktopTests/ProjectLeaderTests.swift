import Foundation
import Testing
@testable import Desktop

@Test func firstEligibleAgentLeadsIndependentOfDisplayedTab() {
    let shell = Session("zsh", agent:.zsh)
    let codex = Session("Codex", agent:.codex)
    let pi = Session("Pi", agent:.pi)
    var project = Project(URL(fileURLWithPath:"/tmp/leader-display",isDirectory:true),
                          color:0, sessions:[shell,codex,pi])
    #expect(project.leaderID == codex.id)
    project.board.hide(codex.id)
    project.board.select(shell.id)
    #expect(project.board.focus == shell.id)
    #expect(!project.board.visible.contains(codex.id))
    #expect(project.leaderID == codex.id)
    project.sessions.removeAll { $0.id == codex.id }
    #expect(project.leaderID == pi.id)
}

@Test func shellNeverBecomesTheOrchestrator() throws {
    var workspace = Workspace()
    let shell = Session("zsh", agent:.zsh)
    let id = workspace.include(Project(URL(fileURLWithPath:"/tmp/leader-shell",isDirectory:true),
                                       color:0, sessions:[shell]))
    #expect(workspace.project(id)?.leaderID == nil)
    #expect(workspace.setLeader(shell.id, for:id) == false)
    let added = workspace.addTerminal(id, kind:.codex)
    let agent = try #require(added)
    #expect(workspace.project(id)?.leaderID == agent)
    #expect(workspace.setLeader(agent, for:id) == true)
}

@Test func soleLeaderPersistsWithoutAnActiveTeamAndDefaultsToCanEditCode() throws {
    let codex = Session("Codex", agent:.codex)
    let pi = Session("Pi", agent:.pi)
    var workspace = Workspace()
    let project = Project(URL(fileURLWithPath:"/tmp/leader-solo",isDirectory:true),
                          color:0, sessions:[codex,pi])
    let id = workspace.include(project)
    #expect(workspace.project(id)?.team == nil)
    #expect(workspace.project(id)?.leaderID == codex.id)
    #expect(workspace.project(id)?.leaderMode == .develop)
    #expect(workspace.setLeader(UUID(), for:id) == false)
    #expect(workspace.setLeader(pi.id, for:id) == true)
    #expect(workspace.project(id)?.team == nil)

    let saved = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
    #expect(saved.valid)
    #expect(saved.project(id)?.team == nil)
    #expect(saved.project(id)?.leaderID == pi.id)
    #expect(saved.project(id)?.leaderMode == .develop)

    #expect(saved.project(id)?.teamLeaderID == nil)
}

@Test func removingLastWorkerPreservesTheOrchestrator() throws {
    let lead = Session("Codex", agent:.codex)
    let other = Session("Pi", agent:.pi)
    var workspace = Workspace()
    let project = Project(URL(fileURLWithPath:"/tmp/leader-team",isDirectory:true),
                          color:0, sessions:[lead,other])
    let id = workspace.include(project)
    let team = ProjectTeam(leader:lead.id, roster:TeamRoster(slots:[TeamSlot(kind:.pi)]),
                           isolated:false, mode:.coordinate)
    #expect(workspace.setTeam(team, for:id) == true)
    #expect(workspace.project(id)?.leaderMode == .coordinate)

    var proposed = workspace
    #expect(proposed.setLeader(lead.id, for:id) == true)
    #expect(proposed.setTeam(nil, for:id) == true)
    #expect(workspace.applyTeam(from:proposed, project:id) == true)
    #expect(workspace.project(id)?.team == nil)
    #expect(workspace.project(id)?.leaderID == lead.id)
    #expect(workspace.project(id)?.leaderMode == .develop)
    #expect(workspace.project(id)?.teamLeaderID == nil)
    #expect(workspace.valid)

    let saved = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
    #expect(saved.project(id)?.team == nil)
    #expect(saved.project(id)?.leaderID == lead.id)
}

@Test func legacyWorkspaceStillResolvesTheStoredTeamLeader() throws {
    let codex = Session("Codex", agent:.codex)
    let pi = Session("Pi", agent:.pi)
    var project = Project(URL(fileURLWithPath:"/tmp/leader-legacy",isDirectory:true),
                          color:0, sessions:[codex,pi])
    project.team = ProjectTeam(leader:pi.id, profiles:[.codex], isolated:false, mode:.coordinate)
    func stripped(_ value: Project) throws -> Project {
        let data = try JSONEncoder().encode(value)
        guard var object = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        object.removeValue(forKey:"savedLeaderID")
        return try JSONDecoder().decode(Project.self, from:try JSONSerialization.data(withJSONObject:object))
    }
    let legacy = try stripped(project)
    #expect(legacy.savedLeaderID == nil)
    #expect(legacy.leaderID == pi.id)
    #expect(legacy.leaderMode == .coordinate)

    project.team = nil
    let soloLegacy = try stripped(project)
    #expect(soloLegacy.leaderID == codex.id && soloLegacy.team == nil)
    #expect(soloLegacy.leaderMode == .develop)
}

@Test func workerlessTeamChangeNeverTouchesRunningSessions() {
    let lead = Session("Codex", agent:.codex)
    let solo = TeamChange(previous:nil, choice:.session(lead.id), mode:.develop,
                          lead:ModelChoice(), active:false, sessions:[lead])
    #expect(solo.existing.isEmpty)
    #expect(solo.restartReason(for:lead.id) == nil)

    let team = ProjectTeam(leader:lead.id, roster:TeamRoster(slots:[TeamSlot(kind:.pi)]),
                           isolated:false, mode:.develop)
    let disable = TeamChange(previous:team, choice:.session(lead.id), mode:.develop,
                             lead:ModelChoice(), active:false, sessions:[lead])
    #expect(disable.existing == [lead.id])
    #expect(disable.restartReason(for:lead.id) == nil)

    let devin = Session("Devin", agent:.devin)
    let upgrade = TeamChange(previous:nil, choice:.session(devin.id), mode:.develop,
                             lead:ModelChoice(), active:true, sessions:[devin])
    #expect(upgrade.restartReason(for:devin.id) != nil)
}

@Test func removingTheSelectedLeaderFallsBackToTheNextEligibleAgent() throws {
    let codex = Session("Codex", agent:.codex)
    let pi = Session("Pi", agent:.pi)
    var workspace = Workspace()
    let project = Project(URL(fileURLWithPath:"/tmp/leader-remove",isDirectory:true),
                          color:0, sessions:[codex,pi])
    let id = workspace.include(project)
    #expect(workspace.setLeader(pi.id, for:id) == true)
    workspace.removeTerminal(pi.id)
    #expect(workspace.project(id)?.leaderID == codex.id)
    #expect(workspace.project(id)?.team == nil)
    #expect(workspace.valid)
}

@Test func stationOrchestratorSemanticsStayUnchanged() throws {
    let link = StationLink(target:"dev@work", project:"p_123", session:"s_abc",
                           path:"/tmp/leader-station", name:"demo", identity:"fixture")
    let project = link.makeProject(title:"Demo", color:0)
    let key = try #require(project.leaderID)
    #expect(key == project.sessions.first?.id)
    var workspace = Workspace()
    let id = workspace.include(project)
    #expect(workspace.valid)
    #expect(workspace.setLeader(nil, for:id) == false)
    #expect(workspace.setTeam(ProjectTeam(leader:key,profiles:[.codex],isolated:false), for:id) == false)
    #expect(workspace.project(id)?.leaderID == key)
    #expect(workspace.project(id)?.team == nil)
}
