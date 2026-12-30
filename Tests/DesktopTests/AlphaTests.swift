import Foundation
import Testing
@testable import Desktop

struct AlphaTests {
    @Test func launchPolicyOnlyMigratesOnce() throws {
        for returning in [false,true] {
            let domain = "art.nekyia.tests.\(UUID().uuidString)"
            let prefs = try #require(UserDefaults(suiteName:domain))
            defer { prefs.removePersistentDomain(forName:domain) }
            AgentAccess.bootstrap(prefs,returning:returning)
            #expect(AgentAccess.load(prefs) == (returning ? .full : .ask))
            prefs.set("workspace",forKey:AgentAccess.key)
            AgentAccess.bootstrap(prefs,returning:true)
            #expect(AgentAccess.load(prefs) == .workspace)
            prefs.set("unknown",forKey:AgentAccess.key)
            #expect(AgentAccess.load(prefs) == .ask)
        }
        #expect(AgentAccess.ask.arguments(.codex).contains("read-only"))
        #expect(AgentAccess.workspace.arguments(.codex).contains("workspace-write"))
        for limited in [AgentAccess.ask,.workspace] {
            for kind in AgentKind.allCases {
                let args = limited.arguments(kind)
                #expect(args.allSatisfy { !$0.contains("dangerously") && !["--auto","--trust","--force","--approve"].contains($0) })
            }
        }
    }

    @Test func reportHasNoTranscriptOrMachineIdentity() throws {
        let report = SupportReport(release:"test",build:"62",os:"26",projects:3,sessions:4,
                                   terminalViews:1,helpers:["nekyia-team":true])
        let data = try report.encoded()
        let fields = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        #expect(Set(fields.keys) == ["format","release","build","os","cpu","projects","sessions","terminalViews","helpers"])
        #expect(fields["sessions"] as? Int == 4)
    }

    @Test func updateLocationDescribesAccessWithoutExportingTheInstallPath() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("NEKYIA.app")
        let link = root.appendingPathComponent("shortcut.app")
        #expect(UpdatePackage.location(app) == .notWritable)
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: app)
        #expect(UpdatePackage.location(app) == .writable)
        #expect(UpdatePackage.location(link) == .linked)
        let report = SupportReport(release:"test", build:"1", os:"26", projects:0, sessions:0,
            terminalViews:0, helpers:[:], teamRelease:"test", updateLocation:UpdatePackage.location(link),
            defaultRenderer:"SwiftTerm", rendererRecovery:true)
        let data = try report.encoded()
        let fields = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        #expect(fields["updateLocation"] as? String == "linked")
        #expect(fields["rendererRecovery"] as? Bool == true)
        #expect(!String(decoding:data, as:UTF8.self).contains(root.lastPathComponent))
    }
}
