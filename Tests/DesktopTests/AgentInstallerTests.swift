import Foundation
import Testing
@testable import Desktop

@Test func settingsInstallAndLoginUseSelectedDevice() throws {
    let runtime = AgentRuntime(home:"/tmp/NEKYIA-empty",inherited:[:],tools:"/nonexistent")
    for kind in AgentKind.allCases where kind != .zsh && kind != .daimon {
        let installer = try #require(AgentInstaller.installer(kind))
        let mac = try AgentInstaller.install.launch(kind,runtime:runtime,server:nil)
        #expect(mac.executable == "/bin/bash")
        #expect(mac.arguments == ["-c",installer])
        #expect(!installer.contains("sudo"))
        for action in [AgentInstaller.install,.login] {
            let launch = try action.launch(kind,runtime:runtime,server:"alice@ai-node")
            #expect(launch.executable == "/usr/bin/ssh")
            #expect(launch.arguments.contains("-tt"))
            #expect(launch.arguments.contains("-oStrictHostKeyChecking=yes"))
            #expect(launch.arguments.contains("-oForwardAgent=no"))
            #expect(launch.arguments.dropLast().suffix(2) == ["--","alice@ai-node"])
            let command = try #require(launch.arguments.last)
            if kind == .agentastic {
                #expect(command.contains("$HOME/.agentastic/bin"))
                if action == .login { #expect(command.contains("exec agentastic login --no-browser")) }
            }
            #expect(!command.contains("alice"))
            #expect(!command.contains("NEKYIA-empty"))
            let check = Process()
            check.executableURL = URL(fileURLWithPath:"/bin/bash")
            check.arguments = ["-n","-c",command]
            try check.run()
            check.waitUntilExit()
            #expect(check.terminationStatus == 0)
            #expect(throws:SSHIssue.self) { try action.launch(kind,runtime:runtime,server:"-oProxyCommand=other") }
        }
    }
    #expect(AgentInstaller.loginArgs(.codex,remote:true) == ["login","--device-auth"])
    #expect(AgentInstaller.loginArgs(.agentastic,remote:true) == ["login","--no-browser"])
    #expect(AgentInstaller.loginArgs(.devin,remote:true) == ["auth","login"])
    #expect(AgentInstaller.loginArgs(.claude,remote:false) == ["auth","login"])
    #expect(AgentInstaller.loginArgs(.daimon,remote:false) == ["login"])
    for kind in [AgentKind.zsh,.daimon] {
        #expect(AgentInstaller.installer(kind) == nil)
        #expect(throws:SSHIssue.self) { try AgentInstaller.login.launch(kind,runtime:runtime,server:"ai") }
    }
}

@Test func agentasticStandaloneIsDetectedAfterInstallWithoutRestart() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bin = home.appendingPathComponent(".agentastic/bin")
    try FileManager.default.createDirectory(at:bin,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:home) }
    let runtime = AgentRuntime(home:home.path,inherited:["PATH":"/usr/bin:/bin"])
    // Keep this independent of any Homebrew copy earlier on the developer's PATH.
    let cli = bin.appendingPathComponent("agentastic-test")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to:cli)
    try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
    #expect(runtime.environment["PATH"]?.split(separator:":").contains(Substring(bin.path)) == true)
    #expect(runtime.executable("agentastic-test") == cli.path)
}

@Test func cursorLoginSkipsReassignedHostOnTheSelectedDevice() throws {
    let files = FileManager.default
    let home = files.temporaryDirectory.appendingPathComponent("NEKYIA CLI \(UUID())")
    let wrong = home.appendingPathComponent(".grok/downloads/agent-host-linux")
    let alias = home.appendingPathComponent(".local/bin/cursor-agent")
    let real = home.appendingPathComponent(".cargo/bin/cursor-agent")
    defer { try? files.removeItem(at: home) }
    for file in [wrong,alias,real] {
        try files.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
    }
    try "#!/bin/sh\nexit 65\n".write(to:wrong,atomically:true,encoding:.utf8)
    try "#!/bin/sh\n[ \"$#\" = 1 ] && [ \"$1\" = login ] && exit 33\nexit 66\n".write(to:real,atomically:true,encoding:.utf8)
    for file in [wrong,real] { try files.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path) }
    try files.createSymbolicLink(at:alias,withDestinationURL:wrong)
    let runtime = AgentRuntime(home:home.path,inherited:[:],tools:"/nonexistent")
    let launch = try AgentInstaller.login.launch(.cursor,runtime:runtime,server:"alice@ai-node")
    let command = try #require(launch.arguments.last)
    // Only run the fixed remote command against the synthetic home. No SSH or account.
    let process = Process()
    process.executableURL = URL(fileURLWithPath:"/bin/bash")
    process.environment = ["HOME":home.path,"PATH":"/bin:/usr/bin"]
    process.arguments = ["-c",command]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 33)
}
