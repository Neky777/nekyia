import Foundation
import Testing
@testable import Desktop

private func writeDiscoveryExecutable(_ url: URL) throws {
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

@Test func standaloneCLIsInstalledAfterLaunchOutrankInheritedPaths() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("NEKYIA-discovery-setup-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home", isDirectory: true)
    let stale = root.appendingPathComponent("stale", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)

    let managed: [(AgentKind, String)] = [
        (.opencode, ".opencode/bin"),
        (.agentastic, ".agentastic/bin"),
        (.agy, ".antigravity/bin")
    ]
    for (kind, _) in managed {
        try writeDiscoveryExecutable(stale.appendingPathComponent(kind.rawValue))
    }
    let runtime = AgentRuntime(home: home.path, inherited: ["PATH": stale.path])

    // These directories must be usable without restarting after a CLI appears.
    for (kind, directory) in managed {
        let folder = home.appendingPathComponent(directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let executable = folder.appendingPathComponent(kind.rawValue)
        try writeDiscoveryExecutable(executable)
        #expect(runtime.binary(kind) == executable.path)
    }

    let npmGlobal = home.appendingPathComponent(".npm-global/bin", isDirectory: true)
    try FileManager.default.createDirectory(at: npmGlobal, withIntermediateDirectories: true)
    let probe = npmGlobal.appendingPathComponent("npm-global-probe")
    try writeDiscoveryExecutable(probe)
    #expect(runtime.executable("npm-global-probe") == probe.path)

    let entries = try #require(runtime.environment["PATH"]?.split(separator: ":").map(String.init))
    let staleIndex = try #require(entries.firstIndex(of: stale.path))
    for directory in [".opencode/bin", ".agentastic/bin", ".antigravity/bin", ".npm-global/bin"] {
        let freshIndex = try #require(entries.firstIndex(of: home.appendingPathComponent(directory).path))
        #expect(freshIndex < staleIndex)
    }
}

@Test func remoteStandaloneInstallerPrioritizesHomeCLIDirectory() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("NEKYIA setup \(UUID())")
    defer { try? FileManager.default.removeItem(at: home) }
    let standalone = home.appendingPathComponent(".agentastic/bin")
    let node = home.appendingPathComponent(".nvm/versions/node/v22/bin")
    let inherited = home.appendingPathComponent("inherited")
    for (directory, code) in [(standalone, 31), (node, 32), (inherited, 33)] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cli = directory.appendingPathComponent("agentastic")
        try Data("#!/bin/sh\n[ \"$*\" = 'login --no-browser' ] || exit 10\nexit \(code)\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    }
    let runtime = AgentRuntime(home: home.path, inherited: [:], tools: "/nonexistent")
    let install = try AgentInstaller.install.launch(.agentastic, runtime: runtime, server: "alice@ai-node")
    let login = try AgentInstaller.login.launch(.agentastic, runtime: runtime, server: "alice@ai-node")
    let command = try #require(login.arguments.last)
    // Install and sign-in must construct the same PATH. Run only the sign-in
    // command with our fixture executables. Never invoke SSH or the installer.
    let suffix = try #require(command.range(of: "\nexec agentastic login --no-browser'", options: .anchored.union(.backwards)))
    let prefix = String(command[..<suffix.lowerBound])
    try #require(install.arguments.last?.hasPrefix(prefix + "\n") == true)
    for (directory, expected) in [(standalone, Int32(31)), (node, 32), (inherited, 33)] {
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/bash")
        check.environment = ["HOME": home.path, "PATH": inherited.path + ":/bin:/usr/bin"]
        check.arguments = ["-c", command]
        try check.run()
        check.waitUntilExit()
        #expect(check.terminationStatus == expected)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("agentastic"))
    }
}
