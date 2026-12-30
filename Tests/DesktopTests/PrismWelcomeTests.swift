import Foundation
import Testing
@testable import Desktop

@Test @MainActor func welcomeOnlyOnFreshProfile() throws {
    let suite = "art.nekyia.welcome-test." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    #expect(PrismWelcome.needsSetup(prefs))
    prefs.set("en", forKey: PrismLanguage.key)
    #expect(PrismWelcome.needsSetup(prefs))
    for key in ["Examples", "Folders.v1", "Folders.v1.verified", "Examples.v1", "Examples.v1.verified"] {
        prefs.set(false, forKey: key)
        #expect(!PrismWelcome.needsSetup(prefs))
        prefs.removeObject(forKey: key)
    }
    // Choosing to leave the optional name blank counts as a completed setup.
    prefs.set("", forKey: "Prism.displayName")
    #expect(!PrismWelcome.needsSetup(prefs))
}

@Test @MainActor func welcomeRequiresFolderBeforeHandoff() {
    let folder = URL(fileURLWithPath: "/project", isDirectory: true)
    for target in [PrismWelcome.Destination.open, .shell] {
        #expect(!target.canFinish(folder: nil))
        #expect(target.canFinish(folder: folder))
    }
    for target in [PrismWelcome.Destination.overview, .new, .examples] {
        #expect(target.canFinish(folder: nil))
        #expect(!target.canFinish(folder: folder))
    }
    #expect(PrismWelcome.Destination(rawValue: "install") == nil)
}
