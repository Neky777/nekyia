import Darwin
import Foundation

// Read-only Git operations. Every command runs with explicit arguments, a
// bounded time and output limit, and with optional Git features disabled.
struct PrismGitRepository: Sendable {
    let projectRoot: URL
    private let station: StationWorkspace?
    init(station: StationWorkspace) {
        self.station = station
        projectRoot = URL(fileURLWithPath:station.rootPath,isDirectory:true)
        runner = nil
        limits = PrismGitLimits()
    }
    let runner: PrismGitRunner?
    let limits: PrismGitLimits

    init(projectURL: URL, runner: PrismGitRunner? = PrismGitRunner.defaultRunner(),
         limits: PrismGitLimits = PrismGitLimits()) {
        self.station = nil
        self.projectRoot = projectURL.standardizedFileURL
        self.runner = runner
        self.limits = limits
    }

    func loadSnapshot(includeHistory:Bool = true) throws -> PrismGitSnapshot {
        if let station {return try station.snapshot()}
        guard let runner else { throw PrismGitError.gitUnavailable }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: projectRoot.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PrismGitError.missingFolder(projectRoot.path)
        }

        let top = try execute(runner,
                              PrismGitRunner.baseArguments(filterDrivers: []) + ["rev-parse", "--show-toplevel"],
                              at: projectRoot, timeout: limits.commandTimeout,
                              outputLimit: limits.outputLimit, stderrLimit: limits.stderrLimit)
        if top.timedOut { throw PrismGitError.timedOut }
        if top.truncated { throw PrismGitError.outputTooLarge }
        guard top.status == 0 else {
            let message = errorText(top)
            if message.localizedCaseInsensitiveContains("not a git repository") ||
                message.localizedCaseInsensitiveContains("must be run in a work tree") {
                throw PrismGitError.notRepository
            }
            throw PrismGitError.commandFailed(message)
        }
        let rootPath = decodePath(top.stdout)
        guard !rootPath.isEmpty else { throw PrismGitError.notRepository }
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL

        let gitDirectory = resolveGitDirectory(runner: runner, rootURL: rootURL)
        let commonDirectory = resolveCommonDirectory(gitDirectory: gitDirectory)
        let filters = try discoverFilterDrivers(runner: runner, rootURL: rootURL)

        let statusArgs = PrismGitRunner.baseArguments(filterDrivers: filters) +
            ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all", "--find-renames"]
        let statusResult = try execute(runner, statusArgs, at: rootURL,
                                       timeout: limits.commandTimeout,
                                       outputLimit: limits.outputLimit,
                                       stderrLimit: limits.stderrLimit)
        if statusResult.timedOut { throw PrismGitError.timedOut }
        if statusResult.truncated { throw PrismGitError.outputTooLarge }
        guard statusResult.status == 0 else {
            throw PrismGitError.commandFailed(errorText(statusResult))
        }
        let parsed = PrismGitStatusParser.parse(statusResult.stdout, root: rootURL)

        var commits = [PrismGitCommit]()
        var historyNote: String?
        if includeHistory {
            let logArgs = PrismGitRunner.baseArguments(filterDrivers: filters) +
                ["log", "-z", "-n", String(max(1, limits.historyLimit)),
                 "--format=%H%x1f%h%x1f%an%x1f%aI%x1f%P%x1f%s", "--"]
            let logResult = try execute(runner, logArgs, at: rootURL,
                                        timeout: limits.commandTimeout,
                                        outputLimit: limits.outputLimit,
                                        stderrLimit: limits.stderrLimit)
            if logResult.timedOut {
                historyNote = PrismGitError.timedOut.errorDescription
            } else if logResult.truncated {
                commits = PrismGitCommitParser.parse(logResult.stdout)
                historyNote = L("История показана частично: превышен лимит.", "History is partially shown: limit exceeded.")
            } else if logResult.status == 0 {
                commits = PrismGitCommitParser.parse(logResult.stdout)
            } else if parsed.branch.oid != nil || parsed.branch.isDetached {
                historyNote = errorText(logResult)
            }
        }

        var watchPaths = [String]()
        for url in [rootURL, gitDirectory, commonDirectory] {
            let path = url.path
            if !watchPaths.contains(path) { watchPaths.append(path) }
        }

        return PrismGitSnapshot(repositoryRoot: rootURL,
                                projectRoot: projectRoot,
                                gitDirectory: gitDirectory,
                                watchPaths: watchPaths,
                                branch: parsed.branch,
                                changes: parsed.changes,
                                commits: commits,
                                historyNote: historyNote,
                                filterDrivers: filters)
    }

    func loadDiff(snapshot: PrismGitSnapshot, selection: PrismGitSelection) throws -> PrismGitDiff {
        if let station {return try station.diff(snapshot,selection,limit:limits.untrackedFileLimit)}
        guard let runner else { throw PrismGitError.gitUnavailable }
        switch selection {
        case .file(let side, let path):
            guard let change = snapshot.changes.first(where: { $0.path == path && $0.kind(for: side) != nil }) else {
                throw PrismGitError.noSelection
            }
            if side == .unstaged, change.unstaged == .untracked {
                return PrismGitDiffBuilder.untrackedDiff(repositoryRoot: snapshot.repositoryRoot,
                                                         path: path,
                                                         maxBytes: limits.untrackedFileLimit)
            }
            var paths = [path]
            if let original = change.originalPath, !original.isEmpty, original != path,
               change.kind(for: side)?.isRenameOrCopy == true {
                paths.insert(original, at: 0)
            }
            var args = ["diff"]
            if side == .staged { args.append("--cached") }
            args += ["--no-ext-diff", "--no-textconv", "--no-color", "--find-renames", "--"]
            args += paths
            let result = try execute(runner,
                                     PrismGitRunner.baseArguments(filterDrivers: snapshot.filterDrivers) + args,
                                     at: snapshot.repositoryRoot,
                                     timeout: limits.commandTimeout,
                                     outputLimit: limits.outputLimit,
                                     stderrLimit: limits.stderrLimit)
            if result.timedOut { throw PrismGitError.timedOut }
            if result.truncated {
                return PrismGitDiffParser.parse(result.stdout, truncated: true)
            }
            guard result.status == 0 else {
                throw PrismGitError.commandFailed(errorText(result))
            }
            return PrismGitDiffParser.parse(result.stdout)

        case .commit(let hash):
            guard Self.isValidOID(hash) else { throw PrismGitError.invalidRevision }
            let args = ["show", "--no-color", "--no-ext-diff", "--no-textconv", "--find-renames",
                        "--format=fuller", "--stat", "--summary", "--patch", hash, "--"]
            let result = try execute(runner,
                                     PrismGitRunner.baseArguments(filterDrivers: snapshot.filterDrivers) + args,
                                     at: snapshot.repositoryRoot,
                                     timeout: limits.commandTimeout,
                                     outputLimit: limits.outputLimit,
                                     stderrLimit: limits.stderrLimit)
            if result.timedOut { throw PrismGitError.timedOut }
            if result.truncated {
                return PrismGitDiffParser.parse(result.stdout, truncated: true)
            }
            guard result.status == 0 else {
                throw PrismGitError.commandFailed(errorText(result))
            }
            return PrismGitDiffParser.parse(result.stdout)
        }
    }

    private func resolveGitDirectory(runner: PrismGitRunner, rootURL: URL) -> URL {
        let fallback = rootURL.appendingPathComponent(".git", isDirectory: true)
        guard let result = try? execute(runner,
                                        PrismGitRunner.baseArguments(filterDrivers: []) +
                                            ["rev-parse", "--absolute-git-dir"],
                                        at: rootURL, timeout: limits.commandTimeout,
                                        outputLimit: limits.outputLimit,
                                        stderrLimit: limits.stderrLimit),
              result.status == 0, !result.timedOut, !result.truncated else { return fallback }
        let path = decodePath(result.stdout)
        guard !path.isEmpty else { return fallback }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    private func resolveCommonDirectory(gitDirectory: URL) -> URL {
        let pointer = gitDirectory.appendingPathComponent("commondir")
        var info = stat()
        guard lstat(pointer.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size < 4096,
              let data = try? Data(contentsOf: pointer),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return gitDirectory }
        let resolved = text.hasPrefix("/")
            ? URL(fileURLWithPath: text, isDirectory: true).standardizedFileURL
            : gitDirectory.appendingPathComponent(text).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return gitDirectory }
        return resolved
    }

    private func discoverFilterDrivers(runner: PrismGitRunner, rootURL: URL) throws -> [String] {
        let args = PrismGitRunner.baseArguments(filterDrivers: []) +
            ["config", "--null", "--name-only", "--list", "--includes"]
        let result = try execute(runner, args, at: rootURL,
                                 timeout: limits.configTimeout,
                                 outputLimit: limits.configOutputLimit,
                                 stderrLimit: limits.stderrLimit)
        if result.timedOut { throw PrismGitError.timedOut }
        if result.truncated { throw PrismGitError.outputTooLarge }
        guard result.status == 0 || (result.status == 1 && result.stdout.isEmpty) else {
            throw PrismGitError.commandFailed(errorText(result))
        }
        var drivers = Set<String>()
        for key in splitNul(result.stdout) {
            let lower = key.lowercased()
            guard lower.hasPrefix("filter.") else { continue }
            guard let lastDot = key.lastIndex(of: ".") else { continue }
            let driverStart = key.index(key.startIndex, offsetBy: 7)
            guard driverStart < lastDot else { continue }
            let variable = key[key.index(after: lastDot)...].lowercased()
            guard ["clean", "smudge", "process", "required"].contains(variable) else { continue }
            let driver = String(key[driverStart..<lastDot])
            if !driver.isEmpty { drivers.insert(driver) }
        }
        return drivers.sorted()
    }

    private func execute(_ runner: PrismGitRunner, _ arguments: [String], at directory: URL,
                         timeout: TimeInterval, outputLimit: Int, stderrLimit: Int) throws -> PrismGitProcessResult {
        do {
            return try runner.run(arguments, at: directory, timeout: timeout,
                                  outputLimit: outputLimit, stderrLimit: stderrLimit)
        } catch let error as PrismGitError {
            throw error
        } catch {
            throw PrismGitError.commandFailed(L("Не удалось запустить Git.", "Couldn't start Git."))
        }
    }

    private func errorText(_ result: PrismGitProcessResult) -> String {
        let raw = String(decoding: result.stderr, as: UTF8.self)
        let collapsed = raw
            .split(whereSeparator: { $0.isNewline || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.isEmpty {
            return result.status == 0 ? "" : L("команда завершилась с кодом \(result.status).", "command exited with code \(result.status).")
        }
        return String(collapsed.prefix(260))
    }

    private func decodePath(_ data: Data) -> String {
        var bytes = data
        if bytes.last == 10 { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func splitNul(_ data: Data) -> [String] {
        data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    static func isValidOID(_ value: String) -> Bool {
        guard value.count == 40 || value.count == 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 70) || (byte >= 97 && byte <= 102)
        }
    }
}

struct PrismGitStatusResult {
    let branch: PrismGitBranch
    let changes: [PrismGitChange]
}

enum PrismGitStatusParser {
    static func parse(_ data: Data, root: URL?) -> PrismGitStatusResult {
        var head = "HEAD"
        var oid: String?
        var detached = false
        var upstream: String?
        var ahead = 0
        var behind = 0
        var changes = [PrismGitChange]()

        let tokens = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        var index = 0
        while index < tokens.count {
            let record = tokens[index]
            index += 1
            if record.isEmpty { continue }

            if record.hasPrefix("# ") {
                if record.hasPrefix("# branch.oid ") {
                    let value = String(record.dropFirst("# branch.oid ".count))
                    oid = PrismGitRepository.isValidOID(value) ? value : nil
                } else if record.hasPrefix("# branch.head ") {
                    let value = String(record.dropFirst("# branch.head ".count))
                    if value == "(detached)" {
                        detached = true
                        head = "HEAD"
                    } else if !value.isEmpty {
                        head = value
                    }
                } else if record.hasPrefix("# branch.upstream ") {
                    upstream = String(record.dropFirst("# branch.upstream ".count))
                } else if record.hasPrefix("# branch.ab ") {
                    let parts = record.dropFirst("# branch.ab ".count).split(separator: " ")
                    for part in parts {
                        if part.hasPrefix("+"), let value = Int(part.dropFirst()) { ahead = value }
                        if part.hasPrefix("-"), let value = Int(part.dropFirst()) { behind = value }
                    }
                }
                continue
            }

            guard let type = record.first else { continue }
            if type == "?" {
                let path = record.count >= 2 ? String(record.dropFirst(2)) : ""
                guard !path.isEmpty else { continue }
                let signature = "W|?|\(path)||\(statSignature(root: root, path: path))"
                changes.append(PrismGitChange(path: path, originalPath: nil,
                                              staged: nil, unstaged: .untracked,
                                              isUnmerged: false,
                                              stagedSignature: nil,
                                              unstagedSignature: signature))
                continue
            }
            if type == "!" { continue }

            if type == "1" {
                let fields = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 9 else { continue }
                let xy = Array(fields[1])
                guard xy.count >= 2 else { continue }
                let staged = PrismGitChangeKind.parse(xy[0])
                let unstaged = PrismGitChangeKind.parse(xy[1])
                let path = fields[8]
                guard !path.isEmpty, staged != nil || unstaged != nil else { continue }
                let hH = fields[6]
                let hI = fields[7]
                let submodule = fields[2]
                let stagedSignature = staged.map { "S|\($0.symbol)|\(path)||\(hH)|\(hI)|\(fields[3])|\(fields[4])|\(submodule)" }
                let unstagedSignature = unstaged.map {
                    "W|\($0.symbol)|\(path)||\(hI)|\(fields[4])|\(fields[5])|\(submodule)|\(statSignature(root: root, path: path))"
                }
                changes.append(PrismGitChange(path: path, originalPath: nil,
                                              staged: staged, unstaged: unstaged,
                                              isUnmerged: false,
                                              stagedSignature: stagedSignature,
                                              unstagedSignature: unstagedSignature))
                continue
            }

            if type == "2" {
                let fields = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 10, index < tokens.count else { continue }
                let original = tokens[index]
                index += 1
                let xy = Array(fields[1])
                guard xy.count >= 2 else { continue }
                let staged = PrismGitChangeKind.parse(xy[0])
                let unstaged = PrismGitChangeKind.parse(xy[1])
                let path = fields[9]
                guard !path.isEmpty, staged != nil || unstaged != nil else { continue }
                let originalPath = original.isEmpty || original == path ? nil : original
                let hH = fields[6]
                let hI = fields[7]
                let submodule = fields[2]
                let originalText = originalPath ?? ""
                let stagedSignature = staged.map {
                    "S|\($0.symbol)|\(path)|\(originalText)|\(hH)|\(hI)|\(fields[3])|\(fields[4])|\(submodule)"
                }
                let unstagedSignature = unstaged.map {
                    "W|\($0.symbol)|\(path)|\(originalText)|\(hI)|\(fields[4])|\(fields[5])|\(submodule)|\(statSignature(root: root, path: path))"
                }
                changes.append(PrismGitChange(path: path, originalPath: originalPath,
                                              staged: staged, unstaged: unstaged,
                                              isUnmerged: false,
                                              stagedSignature: stagedSignature,
                                              unstagedSignature: unstagedSignature))
                continue
            }

            if type == "u" {
                let fields = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 11 else { continue }
                let path = fields[10]
                guard !path.isEmpty else { continue }
                let h1 = fields[7], h2 = fields[8], h3 = fields[9]
                let signature = "U|\(path)|\(h1)|\(h2)|\(h3)|\(statSignature(root: root, path: path))"
                changes.append(PrismGitChange(path: path, originalPath: nil,
                                              staged: nil, unstaged: .unmerged,
                                              isUnmerged: true,
                                              stagedSignature: nil,
                                              unstagedSignature: signature))
                continue
            }
        }

        let branch = PrismGitBranch(name: head, isDetached: detached, oid: oid,
                                    upstream: upstream, ahead: ahead, behind: behind)
        return PrismGitStatusResult(branch: branch, changes: changes)
    }

    private static func statSignature(root: URL?, path: String) -> String {
        // Never stat a station path locally. Invalidate old working-tree reviews on refresh.
        guard let root else {return UUID().uuidString}
        let url = root.appendingPathComponent(path)
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return "missing" }
        let modified = info.st_mtimespec
        let changed = info.st_ctimespec
        var value = "\(info.st_mode & S_IFMT)|\(info.st_ino)|\(info.st_size)|\(modified.tv_sec).\(modified.tv_nsec)|\(changed.tv_sec).\(changed.tv_nsec)"
        if (info.st_mode & S_IFMT) == S_IFLNK,
           let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            value += "|" + target
        }
        return value
    }
}

enum PrismGitCommitParser {
    static func parse(_ data: Data) -> [PrismGitCommit] {
        var commits = [PrismGitCommit]()
        for record in data.split(separator: 0) {
            let text = String(decoding: record, as: UTF8.self)
            if text.isEmpty { continue }
            let fields = text.split(separator: "\u{1f}", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6 else { continue }
            let hash = fields[0]
            guard PrismGitRepository.isValidOID(hash) else { continue }
            let short = fields[1].isEmpty ? String(hash.prefix(7)) : fields[1]
            let parents = fields[4].split(separator: " ").map(String.init)
                .filter { PrismGitRepository.isValidOID($0) }
            let dateText = fields[3]
            commits.append(PrismGitCommit(hash: hash, shortHash: short, author: fields[2],
                                          date: parseDate(dateText), dateText: dateText,
                                          parents: parents, subject: fields[5]))
        }
        return commits
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
