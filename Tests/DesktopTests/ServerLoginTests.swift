import Foundation

#if ASKPASS_TEST
// The signed helper is a separate executable. Exercise its parser without UI:
// cat scripts/server-askpass.swift Tests/DesktopTests/ServerLoginTests.swift | swift -DASKPASS_TEST -
let checkPrompts: Void = {
    let sha = "SHA256:" + String(repeating:"A",count:43)
    let host = "fixture.invalid (192.0.2.1)"
    let question = """
    The authenticity of host '\(host)' can't be established.
    ED25519 key fingerprint is: \(sha).
    This key is not known by any other names.
    Are you sure you want to continue connecting (yes/no/[fingerprint])?
    """
    precondition(Prompt(question) == .trust(host,"ED25519 " + sha))
    precondition(Prompt(question.replacingOccurrences(of:"is:",with:"is")) == .trust(host,"ED25519 " + sha))
    precondition(Prompt(question.replacingOccurrences(of:sha,with:"SHA256:a")) == nil)
    precondition(Prompt("WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!\n" + question) == nil)
    precondition(Prompt("Are you sure you want to continue connecting (yes/no)?") == nil)
    precondition(Prompt("user@fixture.invalid's password: ") == .password("user@fixture.invalid"))
    precondition(Prompt("Enter passphrase for key '/fixture/identity': ") == .passphrase("identity"))
    precondition(Prompt("Enter new password: ") == nil)
}()
#else
import Testing
@testable import Desktop

@Test func loginIsExplicitAndHostSpecific() throws {
    let host = "person@fixture.invalid"
    let task = try OpenSSH.process(host)
    let before = try #require(task.arguments)
    ServerLogin.configure(task,host:host)
    #expect(task.arguments == before)
    #expect(before.contains("-oBatchMode=yes"))
    #expect(before.contains("-oStrictHostKeyChecking=yes"))
    #expect(before.contains("-oControlPath=none"))
    #expect(throws:SSHIssue.self) { try ServerLogin.connect(host:"-F") }
    #expect(throws:SSHIssue.self) { try ServerLogin.connect(host:"person@fixture.invalid\nother") }
}

@Test func loginUsesOpenSSHTrustAndNoCredentialStorage() {
    let args = ServerLogin.arguments(host:"user@fixture.invalid",dir:"/fixture")
    #expect(args.suffix(3).prefix(2) == ["--","user@fixture.invalid"])
    for option in ["BatchMode=no","StrictHostKeyChecking=ask","VerifyHostKeyDNS=no","FingerprintHash=sha256",
                   "UpdateHostKeys=no","AddKeysToAgent=no","UseKeychain=no","KbdInteractiveAuthentication=no",
                   "ControlMaster=yes","ControlPath=/fixture/%C","ControlPersist=600","ClearAllForwardings=yes",
                   "ForwardAgent=no","ForwardX11=no","PermitLocalCommand=no"] {
        #expect(args.contains("-o" + option))
    }
    #expect(!args.contains("-F"))
    #expect(!args.contains(where:{ $0.contains("KnownHostsFile") }))
}

@Test func loginProbeRequiresSupportedLinux() throws {
    #expect(try ServerLogin.architecture(Data("banner\nNKY Linux aarch64\n".utf8)) == "aarch64")
    #expect(try ServerLogin.architecture(Data("NKY Linux x86_64\r\n".utf8)) == "x86_64")
    for invalid in ["", "NKY Darwin x86_64", "NKY Linux arm64", "banner NKY Linux x86_64", "NKY Linux aarch64 extra"] {
        #expect(throws:SSHIssue.self) { try ServerLogin.architecture(Data(invalid.utf8)) }
    }
}

@Test func loginDisplaysOnlyCompleteTailscaleCheckLinks() {
    let link = "https://login.tailscale.com/a/fixture"
    #expect(ServerLogin.checkURL(Data("# To authenticate, visit: \(link)\r\n".utf8)) == link)
    for text in [link, link + "?next=bad\n", link + "/..\n", link + "%20\n", "bad" + link + "\n",
                 "https://login.tailscale.com.invalid/a/fixture\n", "https://login.tailscale.com@bad.invalid/a/fixture\n",
                 "http://login.tailscale.com/a/fixture\n", "https://login.tailscale.com/a/\n"] {
        #expect(ServerLogin.checkURL(Data(text.utf8)) == nil)
    }
}

@Test func loginFailuresNeverEchoRemoteOutput() {
    let errors = ["REMOTE HOST IDENTIFICATION HAS CHANGED!", "Host key verification failed.",
                  "Permission denied", "Connection timed out", "unexpected banner"].map {
        ServerLogin.failure(Data(($0 + " REMOTE_MARKER").utf8)).message
    }
    #expect(Set(errors).count == errors.count)
    #expect(!errors.contains(where:{ $0.contains("REMOTE_MARKER") }))
}
#endif
