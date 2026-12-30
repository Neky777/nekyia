#if ICHOR
import Foundation
import Testing
@testable import Desktop

@Test func interruptedLaunchesAreScopedToTheBuildAndExpire() throws {
    let name = "art.nekyia.startup." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    func launch(_ at: Double, _ build: String = "77") -> RendererStartup {
        RendererStartup(defaults, build: build, now: at)
    }
    let first = launch(0)
    #expect(!first.recovering)
    #expect(!launch(25).recovering)
    first.finish()
    let fallback = launch(33)
    #expect(fallback.recovering)
    fallback.finish()
    #expect(!launch(40).recovering)
    #expect(!launch(41).recovering)
    #expect(!launch(44, "78").recovering)
    #expect(!launch(45, "78").recovering)
    #expect(!launch(500, "78").recovering)
}
#endif
