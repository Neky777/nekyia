import Foundation
import Testing
@testable import Desktop

@Test func browserBackReturnsToExplicitExternalPageAfterLocalVisit() throws {
    let external = try #require(WebAddress.parse("https://example.com/docs?q=1#top"))
    var gate = PrismWebExternalGate()
    gate.approve(external)
    let firstVisit = gate.grant(for: external, reload: false)
    #expect(firstVisit)
    gate.recordLocal()
    let missing = !gate.revisit(external, history: [])
    #expect(missing)
    let other = try #require(WebAddress.parse("https://example.com/different"))
    let unrelated = !gate.revisit(other, history: [external])
    #expect(unrelated)
    let blocked = !gate.continueVisit(to: other, kind: .other)
    #expect(blocked)
    let restored = gate.revisit(external, history: [external])
    #expect(restored && gate.isExplicit(external))
    let continued = gate.continueVisit(to: other, kind: .linkActivated)
    #expect(continued)

    for canvas in [false, true] {
        #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: true, targetIsNil: false,
                                     kind: .backForward, local: false, canvas: canvas, granted: restored) == .allow)
        #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: true, targetIsNil: false,
                                     kind: .other, local: false, canvas: canvas, granted: false) != .allow)
    }
}

@Test func browserTunnelCompletionsKeepOnlyTheLatestRequest() {
    var order = PrismWebNavigationOrder()
    let older = order.begin()
    let newer = order.begin()
    #expect(!order.isCurrent(older))
    #expect(order.isCurrent(newer))
}

@Test func browserForwardingPreservesPathQueryAndFragment() throws {
    let first = try #require(WebAddress.parse("http://localhost:4173/app/a%20b?q=one%20two&raw=a%2Fb#section-2"))
    let second = try #require(WebAddress.parse("http://localhost:4173/other?x=2#top"))
    let original = try #require(URLComponents(url: first, resolvingAgainstBaseURL: false))
    let forwarded = try LoopbackTunnel.localURL(first, port: 53211)
    let parts = try #require(URLComponents(url: forwarded, resolvingAgainstBaseURL: false))

    #expect(forwarded.host == "127.0.0.1" && forwarded.port == 53211)
    #expect(parts.percentEncodedPath == original.percentEncodedPath)
    #expect(parts.percentEncodedQuery == original.percentEncodedQuery)
    #expect(parts.fragment == original.fragment)
    #expect(LoopbackTunnel.key("dev@example", first) == LoopbackTunnel.key("dev@example", second))
    #expect(LoopbackTunnel.key("dev@example", first) != LoopbackTunnel.key("other@example", first))
    let third = try #require(WebAddress.parse("http://localhost:4174/other?x=2#top"))
    #expect(LoopbackTunnel.key("dev@example", first) != LoopbackTunnel.key("dev@example", third))
}
