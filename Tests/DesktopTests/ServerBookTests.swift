import Foundation
import Testing
@testable import Desktop

@Test func serverAddresses() throws {
    let host = try SavedServer.make(address:"100.64.1.2",user:" dev ",label:" Studio ")
    #expect(host.host == "dev@100.64.1.2")
    #expect(host.name == "Studio")
    let alias = try SavedServer.make(address:" my-box ",user:"",label:"")
    #expect(alias.host == alias.name && alias.host == "my-box")
    for address in ["", "x@-J", "a@b@c", "host;other", "foo bar", "-F", "dev:pw@host", "dev@host:2222"] {
        #expect(throws:SSHIssue.self) { try SavedServer.make(address:address,user:"",label:"") }
    }
    #expect(throws:SSHIssue.self) { try SavedServer.make(address:"dev@host",user:"user",label:"") }
}

@Test @MainActor func serverBookmarksRoundTrip() throws {
    let suite = "art.nekyia.server-fixture." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName:suite))
    defer { prefs.removePersistentDomain(forName:suite) }
    let profiles = ServerBook(defaults:prefs)
    #expect(profiles.saved.isEmpty)
    let a = SavedServer(host:"a@host",name:"A")
    let b = SavedServer(host:"b@host",name:"B")
    profiles[a.host] = a
    profiles[b.host] = b
    profiles[a.host]?.lastPath = "/проект/hello world"
    profiles[a.host]?.name = "Studio"
    let copy = ServerBook(defaults:prefs)
    #expect(copy.saved.count == 2 && copy[a.host]?.lastPath == "/проект/hello world")
    #expect(copy[a.host]?.name == "Studio")
    copy[a.host] = nil
    #expect(ServerBook(defaults:prefs).saved == [b])
}

@Test func threeFingerHandoff() {
    var contacts = TrackpadContacts()
    contacts.update(2,at:1)
    contacts.update(0,cancelled:true,observed:3,at:1.02)
    #expect(contacts.matches(touch:true,at:1.13))
    #expect(!contacts.matches(touch:false,at:1.13))
    #expect(!contacts.matches(touch:true,at:1.3))
    contacts.update(3,at:2)
    contacts.update(0,cancelled:false,at:2.01)
    #expect(!contacts.matches(touch:true,at:2.02))
    contacts.update(0,cancelled:true,observed:4,at:2.05)
    #expect(!contacts.matches(touch:true,at:2.06))
    contacts.update(3,at:3)
    contacts.update(0,cancelled:true,at:3.01)
    contacts.update(1,at:3.02)
    #expect(!contacts.matches(touch:true,at:3.03))
}
