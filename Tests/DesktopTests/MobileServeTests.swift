import Darwin
import Foundation
import Testing
@testable import Desktop

private let mobileMachine = #"{"BackendState":"Running","Self":{"DNSName":"mac.test.ts.net.","Online":true},"CertDomains":["mac.test.ts.net"]}"#
private let mobileExisting = #"{"TCP":{"443":{"HTTPS":true}},"Web":{"mac.test.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:9000"}}}}}"#
private let mobileRoute = #"{"TCP":{"9443":{"HTTPS":true}},"Web":{"mac.test.ts.net:9443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:52123"}}}}}"#
private let mobileActive = String(mobileExisting.dropLast()) + #","Foreground":{"fixture":\#(mobileRoute)}}"#

@MainActor @Test func mobileServeRequiresMachineCertificate() throws {
    let data = Data(mobileMachine.utf8)
    #expect(try MobileServe.certificateHost(data) == "mac.test.ts.net")
    for invalid in [
        mobileMachine.replacingOccurrences(of: "Running", with: "Stopped"),
        mobileMachine.replacingOccurrences(of: "true", with: "false"),
        mobileMachine.replacingOccurrences(of: #"["mac.test.ts.net"]"#, with: "[]"),
        mobileMachine.replacingOccurrences(of: #"["mac.test.ts.net"]"#, with: #"["other.test.ts.net"]"#),
        mobileMachine.replacingOccurrences(of: "mac.test", with: "bad@mac.test")
    ] {
        #expect(throws: Error.self) { try MobileServe.certificateHost(Data(invalid.utf8)) }
    }
}

@MainActor @Test func mobileServeChecksEveryListenerAndExactProxy() throws {
    func verify(_ value: String) throws -> Bool {
        try MobileServe.hasRoute(Data(value.utf8), host: "mac.test.ts.net", target: "http://127.0.0.1:52123")
    }
    #expect(try !verify("null"))
    #expect(try !verify("{}"))
    #expect(try !verify(mobileExisting))
    #expect(try verify(mobileActive))
    for conflict in [
        #"{"TCP":{"9443":{}}}"#, #"{"Web":{"other:9443":{}}}"#,
        #"{"AllowFunnel":{"other:9443":false}}"#, #"{"AllowFunnel":{"other:9443":true}}"#,
        #"{"Services":{"svc:test":{"TCP":{"9443":{}}}}}"#, mobileRoute
    ] {
        #expect(throws: Error.self) { try verify(conflict) }
        if conflict != mobileRoute {
            #expect(throws: Error.self) { try verify(#"{"Foreground":{"other":\#(conflict)}}"#) }
        }
    }
    for invalid in [
        "invalid", #"{"TCP":[]}"#,
        mobileActive.replacingOccurrences(of: "52123", with: "52124"),
        mobileActive.replacingOccurrences(of: "true", with: "false"),
        mobileActive.replacingOccurrences(of: #""Foreground""#, with: #""AllowFunnel":{"other:9443":true},"Foreground""#)
    ] {
        #expect(throws: Error.self) { try verify(invalid) }
    }
}

private struct ServeFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var path: String { directory.appendingPathComponent("fake").path }
    var pid: pid_t? {
        (try? String(contentsOfFile: path + ".pid", encoding: .utf8)).flatMap { pid_t($0) }
    }

    init(before: String = mobileExisting, after: String = mobileActive, seconds: Int = 10, stall: Bool = false) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let script = #"""
        #!/bin/sh
        [ "$TAILSCALE_BE_CLI" = 1 ] || exit 1
        case "$*" in
          "status --json")
            if [ "\#(stall)" = true ]; then exec /bin/sleep 10; fi
            echo '\#(mobileMachine)' ;;
          "serve status --json")
            if [ -f "$0.pid" ]; then echo '\#(after)'; else echo '\#(before)'; fi ;;
          "serve --https=9443 http://127.0.0.1:52123")
            printf %s "$$" > "$0.pid"
            exec /bin/sleep \#(seconds) ;;
          *) exit 1 ;;
        esac
        """#
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func assertStopped() async throws {
        let child = try #require(pid)
        for _ in 0..<100 {
            if kill(child, 0) == -1 && errno == ESRCH { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Fixture process still running")
    }
}

@MainActor @Test func mobileServePreservesExistingRouteAndStopsOwnProcess() async throws {
    let fixture = try ServeFixture()
    let serve = MobileServe(executable: fixture.path)
    defer { serve.stop(); fixture.remove() }
    var exits = 0
    serve.onExit = { exits += 1 }
    let url = try await serve.start(port: 52123)
    #expect(url.absoluteString == "https://mac.test.ts.net:9443/")
    await #expect(throws: Error.self) { try await serve.start(port: 52123) }
    serve.stop()
    try await fixture.assertStopped()
    #expect(exits == 0)
}

@MainActor @Test func mobileServeRejectsExistingIdenticalRouteBeforeLaunching() async throws {
    let fixture = try ServeFixture(before: mobileActive)
    let serve = MobileServe(executable: fixture.path)
    defer { serve.stop(); fixture.remove() }
    await #expect(throws: Error.self) { try await serve.start(port: 52123) }
    #expect(fixture.pid == nil)
}

@MainActor @Test func mobileServeCancellationClosesUnverifiedRoute() async throws {
    let fixture = try ServeFixture(after: mobileExisting)
    let serve = MobileServe(executable: fixture.path)
    defer { serve.stop(); fixture.remove() }
    let start = Task { try await serve.start(port: 52123) }
    for _ in 0..<200 where fixture.pid == nil { try await Task.sleep(for: .milliseconds(20)) }
    start.cancel()
    await #expect(throws: CancellationError.self) { try await start.value }
    try await fixture.assertStopped()
}

@MainActor @Test func mobileServeTimesOutOnStalledPreflight() async throws {
    let fixture = try ServeFixture(stall: true)
    let serve = MobileServe(executable: fixture.path, timeout: .milliseconds(300))
    defer { serve.stop(); fixture.remove() }
    let started = ContinuousClock.now
    await #expect(throws: Error.self) { try await serve.start(port: 52123) }
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(fixture.pid == nil)
}

@MainActor @Test func mobileServeUnexpectedExitNotifiesOnce() async throws {
    let fixture = try ServeFixture(seconds: 2)
    let serve = MobileServe(executable: fixture.path)
    defer { serve.stop(); fixture.remove() }
    var exits = 0
    serve.onExit = { exits += 1 }
    _ = try await serve.start(port: 52123)
    for _ in 0..<150 where exits == 0 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(exits == 1)
}
