import Foundation
import Testing
@testable import Desktop

private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    return folder
}

@Test func alpha4GuideAndProposal() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    #expect(AgentGuide.valid(AgentGuide.original))
    #expect(AgentGuide.read(defaults).contains("request_skill"))
    #expect(AgentGuide.save("Use this desk.",defaults:defaults))
    #expect(!AgentGuide.save(String(repeating:"а",count:2050),defaults:defaults))
    #expect(AgentGuide.read(defaults) == "Use this desk.")
    #expect(AgentGuide.save(AgentGuide.original,defaults:defaults))
    #expect(defaults.string(forKey:AgentGuide.key) == nil)
    for invalid in ["owner/../foo","https://other.com", "one/two?x=3","a/b/tree/main/.hidden","a/b%2Fc"] {
        #expect(SkillProposal.github(SkillProposal.prefix + invalid) == nil)
    }
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let path = root.appendingPathComponent(".skill-review-v1")
    try Data((SkillProposal.prefix + "owner/tool").utf8).write(to:path)
    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
    let fd = open(root.path,O_EVTONLY|O_DIRECTORY)
    defer { close(fd) }
    #expect(SkillProposal.consume(fd) == "https://github.com/owner/tool")
    #expect(SkillProposal.consume(fd) == nil)
}

@Test func alpha4LocalCollections() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let collection = root.appendingPathComponent("skills")
    for name in ["one","two","nested"] {
        let folder = collection.appendingPathComponent(name == "nested" ? "one/nested" : name)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data("---\nname: \(name)\ndescription: Example\n---\nHello\n".utf8)
            .write(to:folder.appendingPathComponent("SKILL.md"))
    }
    let zip = root.appendingPathComponent("skills.zip")
    let p = Process()
    p.executableURL = URL(fileURLWithPath:"/usr/bin/zip")
    p.arguments = ["-qr",zip.path,"skills"]
    p.currentDirectoryURL = root
    try p.run()
    p.waitUntilExit()
    try #require(p.terminationStatus == 0)
    for url in [collection,zip] {
        let items = try await LocalSkills.importSkills(url)
        #expect(items.map(\.name).sorted() == ["nested","one","two"])
        for item in items {
            let bundle = try await item.download()
            #expect(bundle.source == nil && bundle.files.count == 1)
        }
    }
    try FileManager.default.createSymbolicLink(at:collection.appendingPathComponent("one/unsafe"),withDestinationURL:zip)
    await #expect(throws:(any Error).self) { try await LocalSkills.importSkills(collection) }
}

// Optional smoke run against public repositories. All installation targets
// are under a new temporary HOME and the helper receives no other environment.
@Test(.enabled(if:ProcessInfo.processInfo.environment["NEKYIA_CHECK_SKILLS"] == "1"))
func alpha4LiveSkills() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let helper = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("engine/target/debug/nekyia-session")
    let library = ExtensionLibrary(remote:nil,home:root,sessionHelper:helper)
    for repo in ["Atharvsinh-codez/REA-Web","Nutlope/hallmark"] {
        let items = try await SkillSource("https://github.com/" + repo).discover()
        print("\(repo) · \(items.count) skill(s), skipped \(items.first?.skipped.count ?? 0)")
        #expect(items.first?.skipped.isEmpty == true)
        if repo.hasSuffix("REA-Web") { #expect(items.count > 1) }
        let first = try #require(items.first)
        let bundle = try await first.download()
        print("\(bundle.name) · \(bundle.files.count) files, \(first.bytes) bytes")
        let receipt = try library.install(bundle,agents:ExtensionRules.supportedAgents,root:nil)
        #expect(try library.list(check:true).first?.intact == true)
        try library.remove(receipt)
        #expect(try library.list().isEmpty)
    }
}
