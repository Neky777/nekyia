import Foundation
import Testing
@testable import Desktop

private struct AgentSetupFixture {
    let root: URL
    let bin: URL
    let runtime: AgentRuntime

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NEKYIA-agent-setup-\(UUID())", isDirectory: true)
        bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        runtime = AgentRuntime(home: root.path, inherited: [:], tools: bin.path)
    }

    func tool(_ name: String, _ body: String = "exit 0") throws {
        let url = bin.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func dispose() { try? FileManager.default.removeItem(at: root) }
}

@Test func agentSetupChoicesAreReadOnlyAndLocalized() throws {
    let fixture = try AgentSetupFixture()
    defer { fixture.dispose() }
    let marker = fixture.root.appendingPathComponent("executed")
    try fixture.tool("codex", "touch '\(marker.path)'\nexit 1")

    let english = AgentSetup.choices(fixture.runtime, english: true)
    let russian = AgentSetup.choices(fixture.runtime, english: false)
    #expect(english.map(\.id) == ["codex", "pi", "opencode", "agy", "claude", "cursor"])
    #expect(russian.map(\.id) == english.map(\.id))

    let codex = try #require(english.first { $0.id == "codex" })
    #expect(codex.installed && codex.command == nil && codex.reason != nil)
    #expect(english.filter { $0.id != "codex" }.allSatisfy { !$0.installed })
    #expect(!FileManager.default.fileExists(atPath: marker.path))

    let russianCodex = try #require(russian.first { $0.id == "codex" })
    #expect(russianCodex.reason != codex.reason)
    #expect(try JSONDecoder().decode([AgentSetup.Choice].self, from: JSONEncoder().encode(english)) == english)
}

@Test func firstRunRecognizesStandaloneAgentsWithoutHomebrewCommands() throws {
    let fixture = try AgentSetupFixture()
    defer { fixture.dispose() }
    let marker = fixture.root.appendingPathComponent("executed")
    for name in ["agentastic", "devin"] {
        try fixture.tool(name, "touch '\(marker.path)'")
        let installed = AgentSetup.choices(fixture.runtime, english: true).filter(\.installed)
        let agent = try #require(installed.first { $0.id == name })
        #expect(agent.command == nil)
        #expect(agent.reason?.contains("Settings") == true)
        #expect(installed.count == (name == "agentastic" ? 1 : 2))
        let localized = AgentSetup.choices(fixture.runtime, english: false)
        #expect(localized.first { $0.id == name }?.reason?.contains("Настройки") == true)
    }
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func agentSetupRefusesChangedOrUnavailableChoices() async throws {
    let fixture = try AgentSetupFixture()
    defer { fixture.dispose() }
    try fixture.tool("codex")
    let marker = fixture.root.appendingPathComponent("forged")

    let choices = AgentSetup.choices(fixture.runtime, english: true)
    let codex = try #require(choices.first { $0.id == "codex" })
    #expect(codex.installed && codex.command == nil && codex.reason != nil)

    func refusal(_ choice: AgentSetup.Choice) async -> String? {
        do {
            try await AgentSetup.perform(choice, runtime: fixture.runtime, english: true)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription
        }
    }

    let unavailable = await refusal(codex)
    #expect(unavailable == codex.reason)

    let forged = AgentSetup.Choice(id: "codex", title: codex.title, installed: false,
                                   command: "touch \(marker.path)", reason: nil)
    let forgedResult = await refusal(forged)
    #expect(forgedResult != nil)

    let unknown = AgentSetup.Choice(id: "zsh", title: "zsh", installed: false,
                                    command: "/usr/bin/true", reason: nil)
    let unknownResult = await refusal(unknown)
    #expect(unknownResult != nil)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}
