import Foundation
import Testing
@testable import Desktop

@Test func terminalLinkPreferencesDefaultAndPersistIndependently() throws {
    let key = "art.nekyia.link-preferences-test.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName:key))
    defer { defaults.removePersistentDomain(forName:key) }

    let initial = WorkspacePreferences.load(defaults)
    #expect(initial.localhostLinkDestination == .nekyia)
    #expect(initial.externalLinkDestination == .macBrowser)

    var options = initial
    options.localhostLinkDestination = .macBrowser
    options.externalLinkDestination = .nekyia
    options.save(defaults)
    let saved = WorkspacePreferences.load(defaults)
    #expect(saved.localhostLinkDestination == .macBrowser)
    #expect(saved.externalLinkDestination == .nekyia)
    #expect(defaults.string(forKey:WorkspacePreferences.localhostLinkKey) == "macBrowser")
    #expect(defaults.string(forKey:WorkspacePreferences.externalLinkKey) == "nekyia")

    defaults.set("unsupported",forKey:WorkspacePreferences.localhostLinkKey)
    let overridden = WorkspacePreferences.load(defaults)
    #expect(overridden.localhostLinkDestination == .nekyia)
    #expect(overridden.externalLinkDestination == .nekyia)
}

@Test func terminalLinkRoutingUsesIndependentLocalAndExternalPreferences() throws {
    let local = try #require(WebAddress.parse("http://localhost:4173/"))
    let external = try #require(WebAddress.parse("https://example.com/docs"))
    var options = WorkspacePreferences()
    #expect(options.linkDestination(for:local) == .nekyia)
    #expect(options.linkDestination(for:external) == .macBrowser)

    options.localhostLinkDestination = .macBrowser
    options.externalLinkDestination = .nekyia
    #expect(options.linkDestination(for:local) == .macBrowser)
    #expect(options.linkDestination(for:external) == .nekyia)
}

@Test func explicitlyOpenedExternalSiteCanContinueInBuiltInBrowser() throws {
    let external = try #require(WebAddress.parse("https://example.com/docs"))
    #expect(PrismWebPolicy.decide(url:external, targetIsMainFrame:true, targetIsNil:false,
                                 kind:.other, local:false, canvas:false, granted:true) == .allow)
    #expect(PrismWebPolicy.decide(url:external, targetIsMainFrame:true, targetIsNil:false,
                                 kind:.other, local:false, canvas:false, granted:false)
            == .blockExternal(canvas:false, remember:external))
}
