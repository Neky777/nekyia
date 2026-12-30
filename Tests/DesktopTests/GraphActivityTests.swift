import Foundation
import Testing
@testable import Desktop

private let leadUUID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!

private func graphProject(sessions: [Session], leader: Session?) -> Project {
    var project = Project(URL(fileURLWithPath: "/tmp/graph-fixture"), color: 0, sessions: sessions)
    if let leader {
        project.team = ProjectTeam(leader: leader.id, profiles: [.codex], isolated: false)
    }
    return project
}

private func graphReport(_ extra: [String: Any] = [:]) throws -> TeamReport {
    var object: [String: Any] = [
        "id": "111122223333444455556666",
        "profile": "codex",
        "started": 1_000,
        "status": "running"
    ]
    for (key, value) in extra { object[key] = value }
    let data = try JSONSerialization.data(withJSONObject: object)
    return try JSONDecoder().decode(TeamReport.self, from: data)
}

private func planDetail(_ id: String, status: TeamPlan.Status, deps: [String] = [],
                        checkpoints: [TeamPlan.Checkpoint] = []) -> TeamPlan.Detail {
    TeamPlan.Detail(revision: 7, step: .init(id: id, status: status, deps: deps,
                                             unmet: [], checkpoints: checkpoints))
}

private func graphPlan(_ steps: [TeamPlan.Row]) -> TeamPlan {
    TeamPlan(revision: 7, title: "Release", steps: steps, ready: [], blocked: [], running: [],
             interrupted: [], done: [])
}

@Suite struct GraphActivityTests {
    @Test func planDependenciesOnlyReferencePlanSteps() throws {
        let lead = Session("Lead", agent: .pi)
        let jobID = "111122223333444455556666"
        let project = graphProject(sessions: [lead], leader: lead)
        let steps = [
            TeamPlan.Row(id: "build", title: "Build", status: .done, job: nil, checkpoints: 0),
            TeamPlan.Row(id: "check", title: "Check", status: .running, job: jobID, checkpoints: 1),
            TeamPlan.Row(id: "docs", title: "Docs", status: .blocked, job: nil, checkpoints: 0)
        ]
        let plan = graphPlan(steps)
        let details = [
            "build": planDetail("build", status: .done),
            "check": planDetail("check", status: .running, deps: ["build", "ghost", "build"]),
            "docs": planDetail("docs", status: .blocked, deps: ["check"])
        ]
        let report = try graphReport([
            "leader": lead.id.uuidString,
            "interactive": true,
            "terminal": "A16E0000-1111-2222-3333-444455556666",
            "title": "Check the build"
        ])
        let result = GraphActivity.assemble(GraphActivitySnapshot(
            project: project,
            plan: GraphActivityPlan(plan: plan, details: details),
            reports: [report],
            swarm: nil
        ))
        let tasks = Dictionary(uniqueKeysWithValues: result.tasks.map { ($0.id, $0) })
        #expect(tasks["plan:check"]?.parents == ["plan:build"])
        #expect(tasks["plan:docs"]?.parents == ["plan:check"])
        #expect(tasks["task:\(jobID)"]?.parents == ["plan:check"])
        #expect(tasks["plan:docs"]?.blocked == true)
        #expect(tasks["plan:check"]?.active == true)
        #expect(tasks["plan:check"]?.session == UUID(uuidString: "A16E0000-1111-2222-3333-444455556666"))
        #expect(tasks["plan:check"]?.detail.contains("Build") == true)
        for item in result.tasks {
            for parent in item.parents {
                #expect(tasks[parent] != nil)
            }
        }
    }

    @Test func agentsDistinguishLeadWorkersAndSoloSessions() throws {
        let lead = Session("Lead", agent: .claude)
        let solo = Session("Scratch", agent: .codex)
        let project = graphProject(sessions: [lead, solo], leader: lead)
        let worker = try graphReport([
            "id": "111122223333444455556666",
            "leader": lead.id.uuidString,
            "interactive": true,
            "terminal": "A16E0000-1111-2222-3333-444455556666",
            "title": "Run checks"
        ])
        let stranger = try graphReport([
            "id": "AAAABBBBCCCCDDDDEEEEFFFF",
            "leader": UUID().uuidString,
            "status": "done",
            "title": "Earlier task"
        ])
        let result = GraphActivity.assemble(GraphActivitySnapshot(
            project: project, plan: nil, reports: [worker, stranger], swarm: nil
        ))
        let agents = Dictionary(uniqueKeysWithValues: result.agents.map { ($0.id, $0) })
        let leadID = "lead:" + lead.id.uuidString.lowercased()
        #expect(agents[leadID]?.session == lead.id)
        #expect(agents[leadID]?.parents.isEmpty == true)
        #expect(agents["session:" + solo.id.uuidString.lowercased()]?.session == solo.id)
        #expect(agents["worker:111122223333444455556666"]?.parents == [leadID])
        #expect(agents["worker:AAAABBBBCCCCDDDDEEEEFFFF"]?.parents.isEmpty == true)
        #expect(agents["worker:111122223333444455556666"]?.session ==
                UUID(uuidString: "A16E0000-1111-2222-3333-444455556666"))
        #expect(agents["worker:AAAABBBBCCCCDDDDEEEEFFFF"]?.session == nil)
        #expect(agents.values.contains { $0.id.hasPrefix("lead:") && $0.session == solo.id } == false)
        for item in result.agents {
            for parent in item.parents {
                #expect(agents[parent] != nil)
            }
        }
    }

    @Test func soloProjectRecognizesFirstEligibleAgent() throws {
        let first = Session("One", agent: .pi)
        let second = Session("Two", agent: .codex)
        let project = graphProject(sessions: [first, second], leader: nil)
        let result = GraphActivity.assemble(GraphActivitySnapshot(
            project: project, plan: nil, reports: [], swarm: nil
        ))
        #expect(result.tasks.isEmpty)
        #expect(result.notice == nil)
        #expect(result.agents.map(\.id) == [
            "lead:" + first.id.uuidString.lowercased(),
            "session:" + second.id.uuidString.lowercased()
        ])
        #expect(result.agents.allSatisfy { $0.parents.isEmpty && $0.session != nil })
    }

    @Test func stationLeaderIDNeverBecomesATeamLead() throws {
        let session = Session("Station", agent: .codex)
        var project = Project(URL(fileURLWithPath: "/tmp/station"), color: 0, sessions: [session])
        project.station = StationLink(target: "host", project: "p_abc123", session: "s_abc123",
                                      path: "/tmp/station", name: "Station", identity: "identity")
        #expect(project.leaderID == session.id)
        #expect(project.team == nil)
        let result = GraphActivity.assemble(GraphActivitySnapshot(
            project: project, plan: nil, reports: [], swarm: nil
        ))
        #expect(result.tasks.isEmpty)
        #expect(result.agents.map(\.id) == ["session:" + session.id.uuidString.lowercased()])
        #expect(result.agents.allSatisfy { $0.parents.isEmpty })
    }

    @Test func reportShowsStatusDetailsBlockerLinkAndSafePaths() throws {
        let lead = Session("Lead", agent: .codex)
        let jobID = "111122223333444455556666"
        let project = graphProject(sessions: [lead], leader: lead)
        let checkpoint = TeamPlan.Checkpoint(
            revision: 7, status: .running, job: jobID, note: "Checked the graph",
            artifacts: ["out/report.md", "/etc/passwd", "../secret", "a/../b", "out/report.md"]
        )
        let plan = graphPlan([
            TeamPlan.Row(id: "verify", title: "Verify", status: .running, job: jobID, checkpoints: 1)
        ])
        let details = ["verify": planDetail("verify", status: .running, checkpoints: [checkpoint])]
        let report = try graphReport([
            "id": jobID,
            "title": "Fix the graph",
            "status": "running",
            "blocker": "access",
            "helpAt": 1_005,
            "leader": lead.id.uuidString,
            "interactive": true,
            "terminal": "A16E0000-1111-2222-3333-444455556666",
            "model": "gpt-5",
            "requestedModel": "gpt-5",
            "effort": "high",
            "preview": "Checked files",
            "workspace": "worktrees/job-1",
            "github": ["url": "https://github.com/acme/repo/pull/7"]
        ])
        let invalidLink = try graphReport([
            "id": "AAAABBBBCCCCDDDDEEEEFFFF",
            "title": "Bad link",
            "status": "done",
            "workspace": "/absolute/path",
            "github": ["url": "https://example.com/not-github"]
        ])
        let result = GraphActivity.assemble(GraphActivitySnapshot(
            project: project,
            plan: GraphActivityPlan(plan: plan, details: details),
            reports: [report, invalidLink],
            swarm: nil
        ))
        let task = result.tasks.first { $0.id == "task:\(jobID)" }
        #expect(task?.title == "Fix the graph")
        #expect(task?.blocked == true)
        #expect(task?.detail.contains("gpt-5") == true)
        #expect(task?.detail.contains("access") == true)
        #expect(task?.detail.contains("Checked files") == true)
        #expect(task?.url == URL(string: "https://github.com/acme/repo/pull/7"))
        #expect(task?.paths == ["worktrees/job-1"])
        let planItem = result.tasks.first { $0.id == "plan:verify" }
        #expect(planItem?.paths.contains("out/report.md") == true)
        #expect(planItem?.paths.contains("worktrees/job-1") == true)
        #expect(planItem?.paths.contains("/etc/passwd") == false)
        #expect(planItem?.paths.contains("../secret") == false)
        #expect(planItem?.paths.contains("a/../b") == false)
        #expect(planItem?.paths.filter { $0 == "out/report.md" }.count == 1)
        #expect(planItem?.detail.contains("Checked the graph") == true)
        let bad = result.tasks.first { $0.id == "task:AAAABBBBCCCCDDDDEEEEFFFF" }
        #expect(bad?.url == nil)
        #expect(bad?.paths.isEmpty == true)
    }

    @Test func swarmSnapshotUsesActualMembersAndNoLead() throws {
        let lead = Session("Lead", agent: .codex)
        let project = graphProject(sessions: [lead], leader: lead)
        let memberID = "111122223333444455556666"
        let swarm = try SwarmSnapshot([
            "id": "abcdef0123456789abcdef01",
            "status": "running",
            "round": 1,
            "rounds": 2,
            "task": "Investigate the graph",
            "members": [
                ["id": memberID, "name": "Ada", "profile": "codex:gpt-5#high",
                 "status": "running", "report": "Found the cause"],
                ["id": "222233334444555566667777", "profile": "claude",
                 "status": "idle"]
            ],
            "events": [
                ["kind": "peer", "author": "codex", "seq": 3, "member": memberID,
                 "text": "Claiming scope", "round": 1, "to": "222233334444555566667777"]
            ],
            "maxPeers": 4,
            "live": true
        ])
        let report = try graphReport([
            "id": memberID,
            "title": "Swarm work",
            "paths": ["Sources/driver.py", "/outside", "../secret", "Sources/driver.py"],
            "status": "running",
            "profile": "codex"
        ])
        let result = GraphActivity.assemble(GraphActivitySnapshot(
            project: project, plan: nil, reports: [report], swarm: swarm
        ))
        let swarmTask = result.tasks.first { $0.id == "swarm:abcdef0123456789abcdef01" }
        #expect(swarmTask?.parents.isEmpty == true)
        #expect(swarmTask?.active == true)
        #expect(swarmTask?.detail.contains("Investigate the graph") == true)
        #expect(swarmTask?.detail.contains("Claiming scope") == true)
        let worker = result.agents.first { $0.id == "worker:" + memberID }
        #expect(worker?.parents.isEmpty == true)
        #expect(worker?.title == "Ada")
        #expect(worker?.harness == .codex)
        #expect(worker?.paths == ["Sources/driver.py"])
        #expect(worker?.detail.contains("Claiming scope") == true)
        #expect(worker?.detail.contains("Found the cause") == true)
        #expect(result.agents.contains { $0.id == "swarm-member:abcdef0123456789abcdef01:\(memberID)" } == false)
        let unmatched = result.agents.first {
            $0.id == "swarm-member:abcdef0123456789abcdef01:222233334444555566667777"
        }
        #expect(unmatched?.parents == ["worker:" + memberID])
        #expect(unmatched?.subtitle.contains("Claude") == true)
    }

    @Test func idsRemainStableAcrossRefreshes() throws {
        let lead = Session("Lead", agent: .codex)
        let solo = Session("Solo", agent: .pi)
        let project = graphProject(sessions: [lead, solo], leader: lead)
        let plan = graphPlan([
            TeamPlan.Row(id: "one", title: "One", status: .pending, job: nil, checkpoints: 0)
        ])
        let report = try graphReport(["title": "Stable"])
        let snapshot = GraphActivitySnapshot(
            project: project,
            plan: GraphActivityPlan(plan: plan, details: ["one": planDetail("one", status: .pending)]),
            reports: [report],
            swarm: nil
        )
        let first = GraphActivity.assemble(snapshot)
        let second = GraphActivity.assemble(snapshot)
        #expect(first == second)
        #expect(first.tasks.map(\.id) == second.tasks.map(\.id))
        #expect(first.agents.map(\.id) == second.agents.map(\.id))
    }
}
