import Foundation
import Testing
@testable import Desktop

private func tailnetStatus(_ peers: String) -> Data {
    Data(#"""
    {"BackendState":"Running","TailscaleIPs":["100.64.0.1"],
     "Self":{"ID":"self","PublicKey":"local","TailscaleIPs":["100.64.0.2"]},
     "Peer":{\#(peers)}}
    """#.utf8)
}

@Test func tailnetUsesStableIDsCanonicalIPv4AndFriendlyNames() throws {
    let data = tailnetStatus(#"""
    "rotated":{"ID":"n1","OS":"Linux","HostName":"  Сборка\n\u202e 02  ","Online":true,
               "TailscaleIPs":["fd7a:115c:a1e0::1","192.168.1.4","100.127.255.254"]},
    "b":{"ID":"n2","OS":"linux","ExitNode":true,"HostName":"\u0000","DNSName":"dev.example.ts.net.",
         "TailscaleIPs":["100.64.0.3"],"Online":true},
    "c":{"ID":"n3","OS":"linux","TailscaleIPs":["100.64.0.4"],"Online":false}
    """#)
    let peers = try TailnetDiscovery.parse(data)
    #expect(peers.map(\.id) == ["n2", "n1", "n3"])
    #expect(peers.map(\.name) == ["dev", "Сборка 02", "100.64.0.4"])
    #expect(peers.map(\.host) == ["100.64.0.3", "100.127.255.254", "100.64.0.4"])
    #expect(peers.map(\.online) == [true, true, false])
}

@Test func tailnetDeduplicatesAfterSortingIndependentlyOfMapOrder() throws {
    let entries = [
        #""a":{"ID":"1","OS":"linux","TailscaleIPs":["100.65.1.1"],"Online":false,"HostName":"a"}"#,
        #""b":{"ID":"1","OS":"linux","TailscaleIPs":["100.65.1.2"],"Online":true,"HostName":"Beta"}"#,
        #""c":{"ID":"2","OS":"linux","TailscaleIPs":["100.65.1.2"],"Online":false,"HostName":"b"}"#,
        #""d":{"ID":"3","OS":"linux","TailscaleIPs":["100.65.1.3"],"Online":true,"HostName":"beta"}"#,
        #""e":{"ID":"4","OS":"linux","TailscaleIPs":["100.65.1.4"],"Online":true,"HostName":"alpha"}"#
    ]
    for order in [entries, Array(entries.reversed())] {
        let peers = try TailnetDiscovery.parse(tailnetStatus(order.joined(separator: ",")))
        #expect(peers.map(\.id) == ["4", "1", "3"])
        #expect(peers.map(\.host) == ["100.65.1.4", "100.65.1.2", "100.65.1.3"])
    }
}

@Test func tailnetSkipsSelfUnusablePeersAndMalformedRecords() throws {
    let invalid: [[String: Any]] = [
        ["ID": "self"], ["PublicKey": "local"], ["ID": ""], ["ID": "a\nb"],
        ["OS": "macOS"], ["OS": "windows"], ["Expired": true], ["Exited": true],
        ["InNetworkMap": false], ["Online": 1], ["TailscaleIPs": []]
    ]
    let addresses = ["100.64.0.1", "100.64.0.2", "100.100.100.100", "100.63.255.255",
                     "100.064.0.5", "100.64.0.05", "100.64.0.+5", "100.128.0.0",
                     "100.64.0.256", "100.64.0.5\0x", "100.64.0.5\n",
                     "100.64.0.5/32", "127.0.0.1", "fd7a:115c:a1e0::1", "host.ts.net"]
    let valid: [String: Any] = ["ID":"ok", "OS":"linux", "Online":true, "TailscaleIPs":["100.64.0.5"]]
    var entries: [String: Any] = ["local": valid, "bad": "invalid"]
    for (i, patch) in (invalid + addresses.map { ["TailscaleIPs": [$0]] }).enumerated() {
        entries[String(i)] = valid.merging(patch) { _, new in new }
    }
    let payload = try JSONSerialization.data(withJSONObject: entries)
    let data = tailnetStatus(String(decoding: payload.dropFirst().dropLast(), as: UTF8.self))
    #expect(try TailnetDiscovery.parse(data).isEmpty)
    #expect(try TailnetDiscovery.parse(tailnetStatus("")).isEmpty)
}

@Test func tailnetReportsLocalErrorsWithoutReturningPartialOrRawStatus() throws {
    for state in ["Stopped", "NeedsLogin", "NeedsMachineAuth", "Starting", "unknown"] {
        let data = Data(#"{"BackendState":"\#(state)","AuthURL":"private-marker"}"#.utf8)
        let issue = try #require(throws: SSHIssue.self) { try TailnetDiscovery.parse(data) }
        #expect(!issue.message.isEmpty && !issue.message.contains("private-marker"))
    }
    let data = tailnetStatus("")
    #expect(throws: SSHIssue.self) { try TailnetDiscovery.parse(data, succeeded: false) }
    #expect(throws: SSHIssue.self) { try TailnetDiscovery.parse(data.dropLast()) }
    #expect(throws: SSHIssue.self) { try TailnetDiscovery.parse(data + Data(repeating: 32, count: 8 * 1024 * 1024)) }
}
