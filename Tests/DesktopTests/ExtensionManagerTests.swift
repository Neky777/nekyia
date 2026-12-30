import Foundation
import Testing
@testable import Desktop

private final class FakeExtensionLibrary: ExtensionLibraryProviding, @unchecked Sendable {
    enum Call: Equatable {
        case list(Bool)
        case install(name: String, repo: String, root: String?, agents: [AgentKind], source: String?)
        case update(id: String)
        case server(name: String, transport: ServerTransport, root: String?, agents: [AgentKind])
        case enable(id: String, value: Bool)
        case assign(id: String, agents: [AgentKind])
        case remove(id: String)
    }

    private let lock = NSLock()
    private var storage = [Call]()
    var items = [ExtensionReceipt]()
    var failure: Error?
    var updateResult: ExtensionReceipt?

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    private func record(_ call: Call) {
        lock.lock()
        storage.append(call)
        lock.unlock()
    }

    func list(check: Bool) throws -> [ExtensionReceipt] {
        record(.list(check))
        if let failure { throw failure }
        return items
    }

    func install(_ bundle: SkillBundle, agents: [AgentKind], root: String?,
                 replacing: ExtensionReceipt?) throws -> ExtensionReceipt {
        record(.install(name: bundle.name, repo: bundle.repo, root: root,
                        agents: agents, source: bundle.source))
        if let failure { throw failure }
        return ExtensionReceipt(id: "new-skill", revision: "rev-new", kind: "skill", name: bundle.name,
                                agents: agents, root: root, repo: bundle.repo, source: bundle.source,
                                commit: bundle.revision, enabled: true, intact: true)
    }

    func update(_ item: ExtensionReceipt) async throws -> ExtensionReceipt {
        record(.update(id: item.id))
        if let failure { throw failure }
        if let updateResult { return updateResult }
        return ExtensionReceipt(id: item.id, revision: "rev-updated", kind: item.kind, name: item.name,
                                agents: item.agents, root: item.root, repo: item.repo, source: item.source,
                                commit: item.commit, enabled: item.enabled, intact: item.intact)
    }

    func server(_ name: String, _ transport: ServerTransport, agents: [AgentKind], root: String?,
                replacing: ExtensionReceipt?) throws -> ExtensionReceipt {
        record(.server(name: name, transport: transport, root: root, agents: agents))
        if let failure { throw failure }
        return ExtensionReceipt(id: "new-mcp", revision: "rev-new", kind: "mcp", name: name,
                                agents: agents, root: root, repo: nil, source: nil, commit: nil,
                                enabled: true, intact: true)
    }

    func enable(_ item: ExtensionReceipt, _ value: Bool) throws -> ExtensionReceipt {
        record(.enable(id: item.id, value: value))
        if let failure { throw failure }
        return ExtensionReceipt(id: item.id, revision: item.revision, kind: item.kind, name: item.name,
                                agents: item.agents, root: item.root, repo: item.repo, source: item.source,
                                commit: item.commit, enabled: value, intact: item.intact)
    }

    func assign(_ item: ExtensionReceipt, to agents: [AgentKind]) throws -> ExtensionReceipt {
        record(.assign(id: item.id, agents: agents))
        if let failure { throw failure }
        return ExtensionReceipt(id: item.id, revision: item.revision, kind: item.kind, name: item.name,
                                agents: agents, root: item.root, repo: item.repo, source: item.source,
                                commit: item.commit, enabled: item.enabled, intact: item.intact)
    }

    func remove(_ item: ExtensionReceipt) throws {
        record(.remove(id: item.id))
        if let failure { throw failure }
    }
}

private func receipt(id: String = "item-1", kind: String = "skill", name: String = "check",
                     agents: [AgentKind] = [.codex], root: String? = nil, source: String? = nil,
                     enabled: Bool = true, intact: Bool? = true) -> ExtensionReceipt {
    ExtensionReceipt(id: id, revision: "rev-1", kind: kind, name: name, agents: agents, root: root,
                     repo: kind == "skill" ? "example/tools" : nil, source: source, commit: nil,
                     enabled: enabled, intact: intact)
}

private func skillBundle(name: String = "check") -> SkillBundle {
    SkillBundle(repo: "example/tools", revision: String(repeating: "a", count: 40), name: name,
                files: [("SKILL.md", Data("---\nname: \(name)\n---\n".utf8))],
                source: "https://github.com/example/tools/tree/main/skills/\(name)")
}

private final class StationResolverRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = [RemoteTarget]()

    var targets: [RemoteTarget] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ target: RemoteTarget) {
        lock.lock()
        storage.append(target)
        lock.unlock()
    }
}

private func pairedStationProject(target: String = "dev@work",
                                  path: String = "/home/dev/Station") -> (StationLink, Project) {
    let link = StationLink(target: target, project: "p_123", session: "s_abc",
                           path: path, name: "station", identity: "fixture")
    return (link, link.makeProject(title: "Station", color: 2))
}

@Test func pairedStationSupportsSkillsAndMCPThroughRemoteLibrary() throws {
    let (_, station) = pairedStationProject()
    #expect(station.validStation)
    let local = Project(URL(fileURLWithPath: "/tmp/nekyia-local-\(UUID().uuidString)", isDirectory: true), color: 0)
    let catalog = ExtensionManagerCatalog(projects: [local, station], focusedProjectID: station.id)
    let entry = try #require(catalog.entry("station:dev@work"))
    #expect(entry.device.kind == .station && entry.device.isSupported)
    #expect(entry.device.remote == station.remote)
    #expect(entry.projects.map(\.id) == [station.id])
    let projectTarget = ExtensionManagerTarget(device: entry.device, scope: .project(entry.projects[0]))
    #expect(projectTarget.isSupported && projectTarget.root == station.path)
    let fake = FakeExtensionLibrary()
    let manager = try projectTarget.makeManager(library: fake)
    let item = receipt(id: "station-skill", root: station.path,
                       source: "https://github.com/example/tools/tree/main/skills/check")
    let paused = try manager.setEnabled(item, false)
    #expect(paused.enabled == false)
    let added = try manager.addSkill(skillBundle(name: "station-project"), agents: [.codex, .claude])
    #expect(added.root == station.path && added.agents == [.codex, .claude])
    try manager.remove(item)
    #expect(fake.calls == [
        .enable(id: "station-skill", value: false),
        .install(name: "station-project", repo: "example/tools", root: station.path,
                 agents: [.codex, .claude], source: skillBundle(name: "station-project").source),
        .remove(id: "station-skill")
    ])
    let global = try ExtensionManagerTarget(device: entry.device, scope: .global).makeManager(library: fake)
    let server = try global.addServer(name: "station-mcp",
                                      transport: .http("https://example.com/mcp"),
                                      agents: [.codex])
    #expect(server.root == nil && server.kind == "mcp")
    #expect(fake.calls.last == .server(name: "station-mcp", transport: .http("https://example.com/mcp"),
                                       root: nil, agents: [.codex]))
}

@Test func invalidStationsRemainDeniedWithoutLocalFallback() throws {
    let local = Project(URL(fileURLWithPath: "/tmp/nekyia-local-\(UUID().uuidString)", isDirectory: true), color: 0)
    let stationTarget = RemoteTarget(host: "dev@work", architecture: "station", agents: [])
    let unpaired = Project(URL(fileURLWithPath: "/home/dev/Station", isDirectory: true), color: 1,
                           remote: stationTarget)
    #expect(!unpaired.validStation)
    let catalog = ExtensionManagerCatalog(projects: [local, unpaired], focusedProjectID: unpaired.id)
    let entry = try #require(catalog.entry("station:dev@work"))
    #expect(entry.device.kind == .station && !entry.device.isSupported)
    #expect(entry.device.remote == nil)
    #expect(catalog.defaultDeviceID == entry.device.id)
    guard case .project(let scope) = catalog.defaultScope else {
        Issue.record("focused invalid station must not fall back to a Mac scope")
        return
    }
    #expect(scope.id == unpaired.id)
    let target = ExtensionManagerTarget(device: entry.device, scope: .project(scope))
    #expect(!target.isSupported)
    let fake = FakeExtensionLibrary()
    do {
        _ = try target.makeManager(library: fake)
        Issue.record("invalid station manager must not be constructed")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .stationUnavailable)
    }
    do {
        _ = try target.makeManager(home: local.url)
        Issue.record("invalid station must never fall back to local home")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .stationUnavailable)
    }
    #expect(fake.calls.isEmpty)

    // A valid paired station sharing a host with an invalid station project
    // stays closed rather than exposing an unverified target.
    let (_, valid) = pairedStationProject()
    #expect(valid.validStation)
    let mixed = ExtensionManagerCatalog(projects: [local, valid, unpaired], focusedProjectID: valid.id)
    let mixedEntry = try #require(mixed.entry("station:dev@work"))
    #expect(!mixedEntry.device.isSupported && mixedEntry.device.remote == nil)

    let invalidDevices = [
        ExtensionDevice(id: "station:missing", kind: .station, title: "Station", remote: nil),
        ExtensionDevice(id: "station:linux", kind: .station, title: "Station",
                        remote: RemoteTarget(host: "dev@work", architecture: "aarch64", agents: [.zsh])),
        ExtensionDevice(id: "station:agents", kind: .station, title: "Station",
                        remote: RemoteTarget(host: "dev@work", architecture: "station", agents: [.codex])),
        ExtensionDevice(id: "station:bad", kind: .station, title: "Station",
                        remote: RemoteTarget(host: "-bad", architecture: "station", agents: [])),
        ExtensionDevice(id: "remote:dev@work", kind: .remote, title: "Station", remote: stationTarget)
    ]
    for device in invalidDevices {
        #expect(!device.isSupported)
        let malformed = ExtensionManagerTarget(device: device, scope: .project(scope))
        #expect(!malformed.isSupported)
        do {
            _ = try malformed.makeManager(library: fake)
            Issue.record("malformed station device must be denied")
        } catch let issue as ExtensionManagerIssue {
            #expect(issue == .stationUnavailable)
        }
        do {
            _ = try malformed.makeManager(home: local.url)
            Issue.record("malformed station device must not fall back to local home")
        } catch let issue as ExtensionManagerIssue {
            #expect(issue == .stationUnavailable)
        }
    }
    #expect(fake.calls.isEmpty)
}

@Test func extensionLibraryResolvesOnlyVerifiedStationTargets() throws {
    let station = RemoteTarget(host: "dev@work", architecture: "station", agents: [])
    let linux = RemoteTarget(host: "dev@work", architecture: "aarch64", agents: [.zsh])
    let recorder = StationResolverRecorder()
    let resolved = try ExtensionLibrary.resolvedRemote(station) { target in
        recorder.record(target)
        return linux
    }
    #expect(resolved == linux)
    #expect(recorder.targets == [station])

    let plain = RemoteTarget(host: "dev@lab", architecture: "x86_64", agents: [.zsh])
    let plainRecorder = StationResolverRecorder()
    let plainResolved = try ExtensionLibrary.resolvedRemote(plain) { target in
        plainRecorder.record(target)
        return linux
    }
    #expect(plainResolved == plain)
    #expect(plainRecorder.targets.isEmpty)

    for invalid in [
        RemoteTarget(host: "dev@work", architecture: "station", agents: [.codex]),
        RemoteTarget(host: "-bad", architecture: "station", agents: [])
    ] {
        let invalidRecorder = StationResolverRecorder()
        do {
            _ = try ExtensionLibrary.resolvedRemote(invalid) { target in
                invalidRecorder.record(target)
                return linux
            }
            Issue.record("invalid station target must be denied before resolution")
        } catch let issue as ExtensionManagerIssue {
            #expect(issue == .stationUnavailable)
        }
        #expect(invalidRecorder.targets.isEmpty)
    }

    for result in [
        station,
        RemoteTarget(host: "dev@work", architecture: "aarch64", agents: []),
        RemoteTarget(host: "other@work", architecture: "aarch64", agents: [.zsh])
    ] {
        do {
            _ = try ExtensionLibrary.resolvedRemote(station) { _ in result }
            Issue.record("unverified station result must be denied")
        } catch let issue as ExtensionManagerIssue {
            #expect(issue == .stationUnavailable)
        }
    }

    do {
        _ = try ExtensionLibrary.resolvedRemote(station) { _ in throw SSHIssue("station verification failed") }
        Issue.record("station verification failure must be reported")
    } catch let issue as SSHIssue {
        #expect(issue.message == "station verification failed")
    }
}

@Test func extensionLibraryRejectsInvalidStationBeforeAnyLocalOrSSHRequest() throws {
    let home = URL(fileURLWithPath: "/tmp/nekyia-station-home-\(UUID().uuidString)", isDirectory: true)
    let invalid = RemoteTarget(host: "dev@work", architecture: "station", agents: [.codex])
    let invalidLibrary = ExtensionLibrary(remote: invalid, home: home)
    do {
        _ = try invalidLibrary.list()
        Issue.record("invalid station target must fail before library request")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .stationUnavailable)
    }
    let station = RemoteTarget(host: "dev@work", architecture: "station", agents: [])
    let recorder = StationResolverRecorder()
    let mismatched = ExtensionLibrary(remote: station, home: home, resolveStation: { target in
        recorder.record(target)
        return RemoteTarget(host: "other@work", architecture: "aarch64", agents: [.zsh])
    })
    do {
        _ = try mismatched.list()
        Issue.record("mismatched resolved station must fail before SSH")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .stationUnavailable)
    }
    #expect(recorder.targets == [station])
}

@Test func stationManagerResolvesExplicitStationTargetOffUI() throws {
    let (_, project) = pairedStationProject()
    let device = ExtensionDevice(id: "station:dev@work", kind: .station, title: "Station",
                                 remote: project.remote)
    let scope = ExtensionScope.project(ExtensionProjectScope(id: project.id, title: "Station",
                                                             path: project.path))
    let target = ExtensionManagerTarget(device: device, scope: scope)
    let stationTarget = try #require(project.remote)
    let linux = RemoteTarget(host: "dev@work", architecture: "aarch64", agents: [.zsh])
    let recorder = StationResolverRecorder()
    let home = URL(fileURLWithPath: "/tmp/nekyia-mac-home-\(UUID().uuidString)", isDirectory: true)
    _ = try target.makeManager(home: home) { remote in
        recorder.record(remote)
        return linux
    }
    #expect(recorder.targets == [stationTarget])
    #expect(stationTarget.isStation)
    for result in [
        stationTarget,
        RemoteTarget(host: "dev@work", architecture: "aarch64", agents: []),
        RemoteTarget(host: "other@work", architecture: "aarch64", agents: [.zsh])
    ] {
        do {
            _ = try target.makeManager(home: home) { _ in result }
            Issue.record("station manager must reject unverified resolved target")
        } catch let issue as ExtensionManagerIssue {
            #expect(issue == .stationUnavailable)
        }
    }
    do {
        _ = try target.makeManager(home: home) { _ in throw SSHIssue("denied") }
        Issue.record("station verification failure must not fall back to Mac home")
    } catch let issue as SSHIssue {
        #expect(issue.message == "denied")
    }
}

@Test func catalogSeparatesLocalRemoteAndStationWithoutLocalFallback() throws {
    let localFolder = URL(fileURLWithPath: "/tmp/nekyia-local-\(UUID().uuidString)", isDirectory: true)
    let local = Project(localFolder, color: 0)
    let remoteTarget = RemoteTarget(host: "dev@lab", architecture: "aarch64", agents: [.zsh, .codex])
    let remote = Project(URL(fileURLWithPath: "/home/me/App", isDirectory: true), color: 1,
                         remote: remoteTarget)
    let stationTarget = RemoteTarget(host: "bta", architecture: "station", agents: [])
    let station = Project(URL(fileURLWithPath: "/home/me/Station", isDirectory: true), color: 2,
                          remote: stationTarget)

    let catalog = ExtensionManagerCatalog(projects: [local, remote, station],
                                          focusedProjectID: station.id)
    #expect(catalog.entries.count == 3)
    #expect(catalog.entries[0].device.kind == .local && catalog.entries[0].projects.map(\.id) == [local.id])
    #expect(catalog.entries[1].device.kind == .remote)
    #expect(catalog.entries[1].device.remote == remoteTarget)
    #expect(catalog.entries[1].projects.map(\.id) == [remote.id])
    #expect(catalog.entries[2].device.kind == .station)
    #expect(catalog.entries[2].device.id != ExtensionDevice.localID)
    #expect(catalog.entries[2].projects.map(\.id) == [station.id])
    #expect(catalog.defaultDeviceID == catalog.entries[2].device.id)
    guard case .project(let stationScope) = catalog.defaultScope else {
        Issue.record("station focus must select its own project scope")
        return
    }
    #expect(stationScope.id == station.id && stationScope.path == station.path)

    let target = ExtensionManagerTarget(device: catalog.entries[2].device, scope: catalog.defaultScope)
    #expect(!target.isSupported)
    let fake = FakeExtensionLibrary()
    do {
        _ = try target.makeManager(library: fake)
        Issue.record("station manager must not be constructed")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .stationUnavailable)
    }
    do {
        _ = try target.makeManager(home: localFolder)
        Issue.record("station must never fall back to the local library")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .stationUnavailable)
    }
    #expect(fake.calls.isEmpty)

    let defaults = ExtensionManagerCatalog(projects: [local, remote, station], focusedProjectID: nil)
    #expect(defaults.defaultDeviceID == ExtensionDevice.localID && defaults.defaultScope == .global)
    #expect(defaults.entry(ExtensionDevice.localID)?.projects.map(\.id) == [local.id])
    #expect(defaults.entry("remote:dev@lab")?.projects.map(\.id) == [remote.id])
    #expect(defaults.entry("station:bta")?.projects.map(\.id) == [station.id])

    let remoteFocus = ExtensionManagerCatalog(projects: [local, remote, station],
                                              focusedProjectID: remote.id)
    #expect(remoteFocus.defaultDeviceID == "remote:dev@lab")
    guard case .project(let remoteScope) = remoteFocus.defaultScope else {
        Issue.record("remote focus must select the project scope")
        return
    }
    #expect(remoteScope.id == remote.id)
}

@Test func stationAndRemoteOnSameHostStayDistinctDevices() {
    let local = Project(URL(fileURLWithPath: "/tmp/nekyia-local", isDirectory: true), color: 0)
    let remoteTarget = RemoteTarget(host: "lab", architecture: "aarch64", agents: [.zsh])
    let remote = Project(URL(fileURLWithPath: "/home/me/App", isDirectory: true), color: 1, remote: remoteTarget)
    let stationTarget = RemoteTarget(host: "lab", architecture: "station", agents: [])
    let station = Project(URL(fileURLWithPath: "/home/me/Station", isDirectory: true), color: 2,
                          remote: stationTarget)
    let catalog = ExtensionManagerCatalog(projects: [local, remote, station], focusedProjectID: nil)
    #expect(catalog.entries.count == 3)
    #expect(catalog.entry("remote:lab")?.device.kind == .remote)
    #expect(catalog.entry("station:lab")?.device.kind == .station)
    #expect(catalog.entry(ExtensionDevice.localID)?.projects.count == 1)
    #expect(catalog.entry(ExtensionDevice.localID)?.projects.first?.id == local.id)
}

@Test func mcpDraftValidatesNamesTransportsAndAgentsWithoutEchoingSecrets() throws {
    #expect(ExtensionRules.validMCPName("filesystem"))
    #expect(ExtensionRules.validMCPName("my-server_1"))
    for bad in ["", "a.b", ".hidden", "nekyia", "nekyia-test", "synced", "a b", "сервер",
                String(repeating: "a", count: 65)] {
        #expect(!ExtensionRules.validMCPName(bad))
    }
    #expect(ExtensionRules.validSkillName("check.tools"))
    #expect(!ExtensionRules.validSkillName("synced"))
    #expect(!ExtensionRules.validSkillName(".hidden"))
    #expect(!ExtensionRules.validSkillName("a/b"))

    var draft = ExtensionMCPServerDraft()
    draft.name = " filesystem "
    draft.mode = .stdio
    draft.command = " npx "
    draft.arguments = " -y \n@modelcontextprotocol/server-filesystem\n\n/tmp "
    let stdio = try draft.validated()
    #expect(stdio.name == "filesystem")
    #expect(stdio.transport == .process("npx", ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"]))

    draft.command = "/usr/local/bin/mcp"
    draft.arguments = ""
    #expect(try draft.validated().transport == .process("/usr/local/bin/mcp", []))

    draft.command = "npx -y"
    do {
        _ = try draft.validated()
        Issue.record("command with arguments must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidCommand)
        #expect(!(issue.errorDescription ?? "").contains("npx"))
    }

    draft.command = "npx"
    draft.arguments = "arg\twith-tab"
    do {
        _ = try draft.validated()
        Issue.record("control characters in arguments must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidArguments)
        #expect(!(issue.errorDescription ?? "").contains("with-tab"))
    }
    draft.arguments = (0..<65).map { "arg\($0)" }.joined(separator: "\n")
    do {
        _ = try draft.validated()
        Issue.record("too many arguments must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidArguments)
    }

    for url in ["https://example.com/mcp", "http://localhost:8080/mcp",
                "http://127.0.0.1:3000/path", "https://mcp.example.org:443/v1"] {
        draft.mode = .http
        draft.url = url
        #expect(try draft.validated().transport == .http(url))
    }
    for bad in ["http://example.com/mcp", "https://user@example.com/mcp",
                "https://example.com/mcp?x=1", "https://example.com/mcp#frag",
                "https://example.com:0/mcp", "https://example.com:70000/mcp",
                "https://bad_host.example/mcp", "https://-bad.example/mcp",
                "ftp://example.com", "https://example.com/a b", "", "https://example.com:abc/mcp"] {
        draft.url = bad
        do {
            _ = try draft.validated()
            Issue.record("endpoint \(bad) must be rejected")
        } catch let issue as ExtensionManagerIssue {
            #expect(issue == .invalidEndpoint)
        }
    }
    draft.url = "https://user:token-123@example.com/mcp?api_key=secret"
    do {
        _ = try draft.validated()
        Issue.record("credentials must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidEndpoint)
        let text = issue.errorDescription ?? ""
        #expect(!text.contains("token-123") && !text.contains("secret") && !text.contains("example.com"))
    }

    #expect(try ExtensionRules.validatedAgents([.codex, .pi, .codex]) == [.codex, .pi])
    for bad in [[], [AgentKind.zsh], [.codex, .zsh], [.daimon], [.devin], [.agentastic]] {
        do {
            _ = try ExtensionRules.validatedAgents(bad)
            Issue.record("unsupported agent selection must be rejected")
        } catch let issue as ExtensionManagerIssue {
            #expect(issue == (bad.isEmpty ? .agentsRequired : .unsupportedAgent))
        }
    }

    let secret = NSError(domain: "NSTest", code: 1,
                         userInfo: [NSLocalizedDescriptionKey: "token-secret-xyz"])
    let mapped = ExtensionErrorText.message(secret)
    #expect(!mapped.isEmpty && !mapped.contains("token-secret-xyz"))
    #expect(ExtensionErrorText.message(URLError(.timedOut)).contains("GitHub"))
    #expect(ExtensionErrorText.message(ProjectCreation.Issue("Проверь путь.")) == "Проверь путь.")
    #expect(ExtensionErrorText.message(SSHIssue("Нет SSH.")) == "Нет SSH.")
}

@Test func managerRoutesOperationsThroughLibraryForGlobalAndProjectScope() throws {
    let fake = FakeExtensionLibrary()
    fake.items = [receipt(id: "listed", name: "check")]
    let device = ExtensionDevice.localMachine
    let global = try ExtensionManager(device: device, scope: .global, library: fake)
    let bundle = skillBundle()
    let added = try global.addSkill(bundle, agents: [.codex, .agy, .codex])
    #expect(added.root == nil && added.kind == "skill" && added.agents == [.codex, .agy])
    #expect(try global.list().map(\.id) == ["listed"])
    let server = try global.addServer(name: " filesystem ",
                                      transport: .http("https://example.com/mcp"),
                                      agents: [.claude])
    #expect(server.name == "filesystem" && server.kind == "mcp" && server.root == nil)
    let item = receipt(id: "global-1", source: bundle.source)
    let paused = try global.setEnabled(item, false)
    #expect(paused.enabled == false)
    let assigned = try global.assign(item, agents: [.pi])
    #expect(assigned.agents == [.pi])
    try global.remove(item)
    #expect(fake.calls == [
        .install(name: "check", repo: "example/tools", root: nil,
                 agents: [.codex, .agy], source: bundle.source),
        .list(true),
        .server(name: "filesystem", transport: .http("https://example.com/mcp"),
                root: nil, agents: [.claude]),
        .enable(id: "global-1", value: false),
        .assign(id: "global-1", agents: [.pi]),
        .remove(id: "global-1")
    ])

    let project = ExtensionProjectScope(id: UUID(), title: "Prism", path: "/tmp/nekyia-project")
    let scoped = try ExtensionManager(device: device, scope: .project(project), library: fake)
    let scopedBundle = skillBundle(name: "project-skill")
    let projectAdded = try scoped.addSkill(scopedBundle, agents: [.cursor])
    #expect(projectAdded.root == project.path)
    let scopedServer = try scoped.addServer(name: "local-mcp",
                                            transport: .process("/usr/bin/mcp", ["--stdio"]),
                                            agents: [.codex, .claude])
    #expect(scopedServer.root == project.path && scopedServer.agents == [.codex, .claude])
    let projectItem = receipt(id: "project-1", root: project.path,
                              source: "https://github.com/example/tools/tree/main/skills/check")
    try scoped.remove(projectItem)
    #expect(fake.calls.contains(.install(name: "project-skill", repo: "example/tools", root: project.path,
                                         agents: [.cursor], source: scopedBundle.source)))
    #expect(fake.calls.contains(.server(name: "local-mcp", transport: .process("/usr/bin/mcp", ["--stdio"]),
                                        root: project.path, agents: [.codex, .claude])))
    #expect(fake.calls.last == .remove(id: "project-1"))

    do {
        try global.remove(receipt(root: project.path))
        Issue.record("project item must not be changed from global scope")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidScope)
    }
    do {
        _ = try ExtensionManager(device: device,
                                 scope: .project(ExtensionProjectScope(id: UUID(), title: "Bad", path: "relative")),
                                 library: fake)
        Issue.record("relative project scope must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidScope)
    }
}

@Test func managerValidatesBeforeTouchingLibrary() throws {
    let fake = FakeExtensionLibrary()
    let manager = try ExtensionManager(device: .localMachine, scope: .global, library: fake)
    do {
        _ = try manager.addSkill(skillBundle(name: "synced"), agents: [.codex])
        Issue.record("reserved skill name must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidName)
    }
    do {
        _ = try manager.addServer(name: "bad.name", transport: .http("https://example.com"), agents: [.codex])
        Issue.record("invalid MCP name must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidMCPServerName)
    }
    do {
        _ = try manager.addServer(name: "ok", transport: .process("npx", []), agents: [])
        Issue.record("empty agents must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .agentsRequired)
    }
    do {
        _ = try manager.assign(receipt(), agents: [.zsh])
        Issue.record("zsh must be rejected")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .unsupportedAgent)
    }
    do {
        _ = try manager.addSkill(skillBundle(), agents: [.zsh])
        Issue.record("zsh must be rejected for skills")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .unsupportedAgent)
    }
    #expect(fake.calls.isEmpty)
}

@Test func updateOnlyRunsForSkillWithGitHubSource() async throws {
    let fake = FakeExtensionLibrary()
    let manager = try ExtensionManager(device: .localMachine, scope: .global, library: fake)
    let source = "https://github.com/example/tools/tree/main/skills/check"
    let skill = receipt(id: "s1", kind: "skill", name: "check", source: source)
    let updated = try await manager.updateSkill(skill)
    #expect(updated.revision == "rev-updated")
    #expect(fake.calls == [.update(id: "s1")])

    let mcp = receipt(id: "m1", kind: "mcp", name: "filesystem", source: nil)
    do {
        _ = try await manager.updateSkill(mcp)
        Issue.record("MCP must not be updated through GitHub")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .updateUnavailable)
    }
    let legacy = receipt(id: "s2", kind: "skill", name: "local", source: nil)
    do {
        _ = try await manager.updateSkill(legacy)
        Issue.record("skill without source must not be updated")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .updateUnavailable)
    }
    #expect(fake.calls == [.update(id: "s1")])

    let project = ExtensionProjectScope(id: UUID(), title: "Prism", path: "/tmp/nekyia-project")
    let scoped = try ExtensionManager(device: .localMachine, scope: .project(project), library: fake)
    do {
        _ = try await scoped.updateSkill(skill)
        Issue.record("global item must not be updated from project scope")
    } catch let issue as ExtensionManagerIssue {
        #expect(issue == .invalidScope)
    }
    #expect(fake.calls == [.update(id: "s1")])
}

@Test func managerListsAndReportsErrorsSafely() throws {
    let fake = FakeExtensionLibrary()
    fake.items = [receipt(id: "a", name: "one"), receipt(id: "b", kind: "mcp", name: "two", source: nil)]
    let manager = try ExtensionManager(device: .localMachine, scope: .global, library: fake)
    let rows = try manager.list(check: true)
    #expect(rows.map(\.id) == ["a", "b"])
    #expect(fake.calls == [.list(true)])

    fake.failure = ProjectCreation.Issue("Идёт другое обновление библиотеки.")
    do {
        _ = try manager.list()
        Issue.record("library error must be reported")
    } catch {
        #expect(ExtensionErrorText.message(error) == "Идёт другое обновление библиотеки.")
    }
}

@Test func removalAndListCopyAreRussianAndNameTheTarget() {
    let skill = receipt(kind: "skill", name: "check")
    let server = receipt(kind: "mcp", name: "filesystem")
    #expect(ExtensionManagerText.deleteTitle(skill) == "Удалить навык «check»?")
    #expect(ExtensionManagerText.deleteTitle(server) == "Удалить MCP-сервер «filesystem»?")
    let explanation = ExtensionManagerText.deleteExplanation(server, target: "Этот Mac · Глобально")
    #expect(explanation.contains("Этот Mac · Глобально"))
    #expect(explanation.contains("конфликт"))
    #expect(ExtensionManagerText.count(1) == "1 расширение")
    #expect(ExtensionManagerText.count(2) == "2 расширения")
    #expect(ExtensionManagerText.count(5) == "5 расширений")
    #expect(ExtensionManagerText.count(11) == "11 расширений")
}

@Test func skillRowsKeepManagementAndFilterTargets() throws {
    func receipt(_ path:String,_ kind:AgentKind, root:String? = nil) -> ExtensionReceipt {
        ExtensionReceipt(id:path,revision:"1",kind:"skill",name:"motion",agents:[kind],
                         root:root,repo:nil,source:nil,commit:nil,enabled:true,intact:true)
    }
    let items = [receipt("external:/codex/motion",.codex),
                 receipt("managed",.pi),
                 receipt("external:/opencode/motion",.opencode),
                 receipt("external:/project/motion",.codex,root:"/project")]
    let rows = ExternalSkills.rows(items)
    #expect(rows.map(\.copies) == [[0,2],[1],[3]])
    #expect(rows[0].agents == [.codex,.opencode])
    #expect(ExternalSkills.rows(items,query:"openCODE") == [rows[0]])
    #expect(ExternalSkills.rows(items,query:"Pi").map(\.index) == [1])
    #expect(ExternalSkills.rows(items,query:"motion") == rows)
    #expect(ExternalSkills.rows(items,query:"nothing").isEmpty)
}

@Test func sharedSkillSymlinkIsOneLocationAndDistinctFoldersStayAvailable() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {try? fm.removeItem(at:home)}
    let codex = home.appendingPathComponent(".codex/skills/motion")
    try fm.createDirectory(at:codex,withIntermediateDirectories:true)
    try Data("one".utf8).write(to:codex.appendingPathComponent("SKILL.md"))
    let claude = home.appendingPathComponent(".claude/skills/motion")
    try fm.createDirectory(at:claude.deletingLastPathComponent(),withIntermediateDirectories:true)
    try fm.createSymbolicLink(at:claude,withDestinationURL:codex)
    let second = home.appendingPathComponent(".config/opencode/skills/motion")
    try fm.createDirectory(at:second,withIntermediateDirectories:true)
    try Data("two".utf8).write(to:second.appendingPathComponent("SKILL.md"))
    let items = ExternalSkills.list(home:home,root:nil,managed:[])
    let rows = ExternalSkills.rows(items)
    #expect(items.count == 2 && rows.count == 1)
    let row = try #require(rows.first)
    #expect(Set(row.agents) == [.codex,.claude,.opencode])
    #expect(row.copies.count == 2)
}

@Test func defaultExtensionInstallTargetsOnlyManagedClients() throws {
    let clients = ExtensionRules.supportedAgents
    #expect(clients == [.codex, .pi, .opencode, .agy, .claude, .cursor])
    #expect(try ExtensionRules.validatedAgents(clients) == clients)
    #expect(AgentKind.daimon.supportsTeam)
    #expect(!clients.contains(.daimon))
}
