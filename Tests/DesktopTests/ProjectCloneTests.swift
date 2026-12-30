import Foundation
import Testing
@testable import Desktop

private struct CloneFixture {
    let root: URL
    let bin: URL
    let runtime: AgentRuntime
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NEKYIA-clone-\(UUID())", isDirectory: true)
        bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        runtime = AgentRuntime(home: root.path, inherited: [:], tools: bin.path)
    }
    func dispose() { try? FileManager.default.removeItem(at: root) }
    func tool(_ name: String, _ body: String) throws {
        let url = bin.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

@Test func githubReferenceNormalizesAllSupportedForms() {
    for input in ["owner/repo", "https://github.com/owner/repo", "https://github.com/owner/repo.git",
                  "https://github.com/owner/repo/", "git@github.com:owner/repo.git", "github.com/owner/repo"] {
        #expect(ProjectCreation.repository(from: input) == GitHubRepository(owner: "owner", name: "repo"), "\(input)")
    }
    #expect(ProjectCreation.repository(from: "  owner/repo  ")?.slug == "owner/repo")
    #expect(ProjectCreation.repository(from: "https://github.com/owner/app.git")?.name == "app")
    for invalid in ["", "owner", "owner/repo/extra", "https://gitlab.com/owner/repo",
                    "http://github.com/owner/repo", "https://github.com/owner/", "owner/repo name",
                    "owner/..", "-owner/repo", "git@github.com:owner/repo.git.git",
                    "https://github.com/owner/repo?tab=readme"] {
        #expect(ProjectCreation.repository(from: invalid) == nil, "\(invalid)")
    }
}

@Test func cloneUsesGitAuthHelperAndNeverOverwrites() throws {
    let f = try CloneFixture()
    defer { f.dispose() }
    let log = f.root.appendingPathComponent("git.log")
    try f.tool("git", """
    printf '%s\\n' "$*" >> '\(log.path)'
    for last in "$@"; do :; done
    mkdir -p "$last/.git"
    printf 'cloned\\n' > "$last/README.md"
    """)
    try f.tool("gh", "exit 0")

    let job = ProjectCreation(runtime: f.runtime)
    let result = try job.clone(parent: f.root, name: "MyRepo", repository: "git@github.com:owner/MyRepo.git")
    #expect(result.folder.lastPathComponent == "MyRepo")
    #expect(result.repo == .connected("owner/MyRepo"))
    #expect(result.issue == nil)
    #expect(try String(contentsOf: result.folder.appendingPathComponent("README.md"), encoding: .utf8) == "cloned\n")

    let calls = try String(contentsOf: log, encoding: .utf8)
    #expect(calls.contains("credential.https://github.com.helper=!gh auth git-credential"))
    #expect(calls.contains("clone --origin origin -- https://github.com/owner/MyRepo.git"))

    #expect(throws: ProjectCreation.Issue.self) {
        try job.clone(parent: f.root, name: "MyRepo", repository: "owner/MyRepo")
    }
    #expect(try String(contentsOf: result.folder.appendingPathComponent("README.md"), encoding: .utf8) == "cloned\n")
}

@Test func cloneWithoutGhSkipsCredentialHelper() throws {
    let f = try CloneFixture()
    defer { f.dispose() }
    let log = f.root.appendingPathComponent("git.log")
    try f.tool("git", """
    printf '%s\\n' "$*" >> '\(log.path)'
    for last in "$@"; do :; done
    mkdir -p "$last/.git"
    """)

    let job = ProjectCreation(runtime: f.runtime)
    let result = try job.clone(parent: f.root, name: "Public", repository: "https://github.com/owner/Public")
    #expect(result.repo == .connected("owner/Public"))
    let calls = try String(contentsOf: log, encoding: .utf8)
    #expect(!calls.contains("gh auth git-credential"))
    #expect(!calls.contains("credential.helper="))
}

@Test func cloneFailureRemovesOnlyItsOwnFolderAndRejectsInvalidInput() throws {
    let f = try CloneFixture()
    defer { f.dispose() }
    try f.tool("git", """
    for last in "$@"; do :; done
    mkdir -p "$last/.git"
    printf 'partial' > "$last/partial.txt"
    exit 1
    """)
    let job = ProjectCreation(runtime: f.runtime)

    #expect(throws: ProjectCreation.Issue.self) {
        try job.clone(parent: f.root, name: "Bad", repository: "not a repo")
    }
    #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("Bad").path))

    #expect(throws: ProjectCreation.Issue.self) {
        try job.clone(parent: f.root, name: "Broken", repository: "owner/Broken")
    }
    #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("Broken").path))

    let existing = f.root.appendingPathComponent("Existing")
    try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
    try "keep".write(to: existing.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
    #expect(throws: ProjectCreation.Issue.self) {
        try job.clone(parent: f.root, name: "Existing", repository: "owner/Existing")
    }
    #expect(try String(contentsOf: existing.appendingPathComponent("keep.txt"), encoding: .utf8) == "keep")
}
