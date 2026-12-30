import Foundation
@testable import Desktop

struct PrismGitTestSupportError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

func prismGitTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("prism-git-tests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func prismGitGitExecutable() -> URL {
    PrismGitRunner.defaultExecutable() ?? URL(fileURLWithPath: "/usr/bin/git")
}

func prismGitRunner(executable: URL? = nil, limits: PrismGitLimits = PrismGitLimits()) -> PrismGitRunner {
    PrismGitRunner(executable: executable ?? prismGitGitExecutable(),
                   outputLimit: limits.outputLimit, stderrLimit: limits.stderrLimit)
}

func prismGitRepository(_ url: URL, limits: PrismGitLimits = PrismGitLimits()) -> PrismGitRepository {
    PrismGitRepository(projectURL: url, runner: prismGitRunner(limits: limits), limits: limits)
}

@discardableResult
func prismGitRun(_ arguments: [String], in directory: URL, allowFailure: Bool = false) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = directory
    var env = [String: String]()
    env["HOME"] = NSHomeDirectory()
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    env["LC_ALL"] = "C"
    env["LANG"] = "C"
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_AUTHOR_NAME"] = "Prism Test"
    env["GIT_AUTHOR_EMAIL"] = "prism-test@example.invalid"
    env["GIT_COMMITTER_NAME"] = "Prism Test"
    env["GIT_COMMITTER_EMAIL"] = "prism-test@example.invalid"
    process.environment = env
    let pipe = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    try? pipe.fileHandleForWriting.close()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus != 0 && !allowFailure {
        let text = String(decoding: output, as: UTF8.self)
        throw PrismGitTestSupportError(message: "git \(arguments.joined(separator: " ")) failed: \(text)")
    }
    return output
}

func prismGitInit(_ url: URL, branch: String = "main") throws {
    try prismGitRun(["init", "-q", "-b", branch], in: url)
}

func prismGitWrite(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
}

func prismGitWrite(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

func prismGitCommitAll(_ url: URL, message: String) throws {
    try prismGitRun(["add", "-A"], in: url)
    try prismGitRun(["commit", "-q", "-m", message], in: url)
}

func prismGitMakeRepo(_ url: URL, branch: String = "main") throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try prismGitInit(url, branch: branch)
    try prismGitWrite("one\n", to: url.appendingPathComponent("a.txt"))
    try prismGitCommitAll(url, message: "initial")
}

func prismGitCreateScript(_ path: URL, content: String) throws {
    try prismGitWrite(content, to: path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
}

func prismGitFileTree(_ root: URL) throws -> [String: Data] {
    var result = [String: Data]()
    let keys: [URLResourceKey] = [.isRegularFileKey]
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [], errorHandler: nil) else {
        return result
    }
    let prefix = root.standardizedFileURL.path
    for case let url as URL in enumerator {
        let values = try url.resourceValues(forKeys: Set(keys))
        guard values.isRegularFile == true else { continue }
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix + "/") else { continue }
        let relative = String(path.dropFirst(prefix.count + 1))
        result[relative] = try Data(contentsOf: url)
    }
    return result
}

func prismGitModificationDate(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
}
