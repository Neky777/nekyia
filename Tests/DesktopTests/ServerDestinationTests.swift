import Foundation
import Testing
@testable import Desktop

private let machine = ServerDestination(host:"dev@test-host", name:"Server AI", paired:true)

@Test func projectDestinationsPreferPairAndKeepDistinctHosts() {
    let choices = ServerDestination.choices(pairedHost:machine.host,saved:[
        SavedServer(host:machine.host, name:"Alias"),
        SavedServer(host:"-F", name:"Invalid"),
        SavedServer(host:"other", name:"Server AI"),
        SavedServer(host:"alias", name:"Studio"),
        SavedServer(host:"second", name:"Studio")
    ])
    #expect(choices.map(\.host) == [machine.host,"other","alias","second"])
    #expect(choices.first == machine)
    #expect(Set(choices.map(\.name)).count == choices.count)
    #expect(choices.dropFirst().allSatisfy { !$0.paired })
    #expect(ServerDestination.choices(pairedHost:"bad host",saved:[]).isEmpty)
}

@Test func serverDestinationAcceptsOneLinuxComponent() {
    let parent = "/home/dev/My Projects"
    #expect(ServerDestination.destination(parent:parent,name:"Экран 1") == parent + "/Экран 1")
    #expect(ServerDestination.destination(parent:"/",name:"$HOME 'x'") == "/$HOME 'x'")
    for name in ["", ".", "..", " a", "a ", "/a", "a/b", "a\\b", "\n", "a\u{0}b", "/\u{301}", String(repeating:"я",count:128)] {
        #expect(ServerDestination.destination(parent:parent,name:name) == nil)
    }
    for invalid in ["", "relative", "/a/../b", "//b", "/a/", "/a/.", "/a\nb", "/" + String(repeating:"a",count:256)] {
        #expect(ServerDestination.destination(parent:invalid,name:"test") == nil)
    }
    #expect(ServerDestination.destination(parent:parent,name:String(repeating:"x",count:255)) != nil)
    let full = "/" + (Array(repeating:String(repeating:"a",count:255),count:15) + [String(repeating:"b",count:254)]).joined(separator:"/")
    #expect(ServerDestination.destination(parent:full,name:"a") == nil)
}

@Test func projectRepliesAreBoundToServerFolderAndAgent() throws {
    let reply: [String:Any] = ["version":1, "path":"/home/dev/café", "agents":["zsh","pi"]]
    let (target, path) = try machine.decode(reply,cpu:"aarch64",expecting:"/home/dev/café",agent:.pi)
    #expect(target.valid && !target.isStation)
    #expect(target.host == machine.host && path == "/home/dev/café")
    #expect(target.agents == [.zsh,.pi])
    for folder in ["/home/dev/other", "/home/dev/cafe\u{301}"] {
        #expect(throws:SSHIssue.self) { _ = try machine.decode(reply,cpu:"aarch64",expecting:folder) }
    }
    #expect(throws:SSHIssue.self) { _ = try machine.decode(reply,cpu:"x86_64",agent:.codex) }
    #expect(throws:SSHIssue.self) { _ = try machine.decode(reply,cpu:"station") }
    for list in [["pi"],["zsh","daimon"],["zsh","invalid"],["zsh","zsh"]] {
        var invalid = reply
        invalid["agents"] = list
        #expect(throws:SSHIssue.self) { _ = try machine.decode(invalid,cpu:"x86_64") }
    }
    #expect(throws:SSHIssue.self) { _ = try machine.decode(["version":2],cpu:"x86_64") }
}

@Test func ambiguousServerCreationRequiresFolderCheck() {
    for code in ["exists","unknown","failed","permission","name","agent","parent"] {
        do {
            _ = try machine.decode(["version":1,"issue":code],cpu:"x86_64")
            Issue.record("Accepted a failed creation")
        } catch let issue as ServerDestination.ProjectIssue {
            #expect(issue.checkFolder == ["exists","unknown","failed"].contains(code))
        } catch { Issue.record("Unexpected project error") }
    }
}

@Test func serverProjectCreationRequiresExplicitCanonicalPublication() throws {
    func request(_ repository: String? = nil, slug: String? = nil) throws -> (action:String,fields:[String:Any]) {
        try ServerDestination.creationRequest(parent:"/home/lab", name:"Project One", agent:.codex,
                                              repository:repository, privateSlug:slug)
    }
    let plain = try request()
    #expect(plain.action == "create_project")
    #expect(Set(plain.fields.keys) == ["agent","parent","name"])
    let checkout = try request("Owner/Project-One")
    #expect(checkout.action == "clone_project")
    #expect(checkout.fields["repository"] as? String == "Owner/Project-One")
    #expect(checkout.fields["slug"] == nil)
    let publish = try request(slug:"Project-One")
    #expect(publish.action == "create_github_project")
    #expect(publish.fields["slug"] as? String == "Project-One")
    #expect(publish.fields["repository"] == nil)
    #expect(throws:ServerDestination.ProjectIssue.self) { _ = try request("a/b",slug:"Project-One") }
    for slug in ["","other","Project One","../Project-One","abc.GIT","Owner/Project-One"] {
        #expect(throws:ServerDestination.ProjectIssue.self) { _ = try request(slug:slug) }
    }
    for raw in ["","/repo","github.com/u/repo","u/repo.git","a/../repo","a/b\n"," https://github.com/u/r"] {
        #expect(throws:ServerDestination.ProjectIssue.self) { _ = try request(raw) }
    }
}

@Test func serverPostRecoveryClonesOnlyTheConfirmedRepository() {
    for value in ["Owner/Project-One","Owner/other","https://github.com/u/Project-One","../../Project-One",""] {
        do {
            _ = try machine.decode(["version":1, "issue":"github_created", "repository":value],
                                   cpu:"x86_64", privateSlug:"Project-One")
            Issue.record("Reported a checkout failure as success")
        } catch let issue as ServerDestination.ProjectIssue {
            if value == "Owner/Project-One" {
                #expect(!issue.checkFolder)
                #expect(issue.repository == value)
            } else {
                #expect(issue.checkFolder)
                #expect(issue.repository == nil)
            }
        } catch { Issue.record("Unexpected error type") }
    }
    #expect(ServerDestination.ProjectIssue(code:"github_unconfirmed").checkFolder)
    #expect(!ServerDestination.ProjectIssue(code:"github_login").checkFolder)
}

@Test func helperUploadHasBoundedBudgetAndLeavesTerminalAndForwardingAlone() throws {
    #expect(OpenSSH.uploadDeadline(bytes:0) == 30)
    #expect(OpenSSH.uploadDeadline(bytes:1_706_896) == 135)
    #expect(OpenSSH.uploadDeadline(bytes:.max) == 240)
    let upload = try #require(OpenSSH.process("fixture.invalid",binaryUpload:true).arguments)
    #expect(upload.contains("-C"))
    #expect(upload.contains("-T"))
    #expect(upload.contains("-oStrictHostKeyChecking=yes"))
    #expect(upload.contains("-oClearAllForwardings=yes"))
    let terminal = try OpenSSH.process("fixture.invalid")
    let tunnel = try OpenSSH.process("fixture.invalid",forward:"127.0.0.1:3000:127.0.0.1:3000")
    #expect(terminal.arguments?.contains("-C") == false)
    #expect(tunnel.arguments?.contains("-C") == false)
}
