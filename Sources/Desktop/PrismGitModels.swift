import Foundation

// Read-only Git data used by the Prism review panel. Nothing in these types
// mutates a repository, index, working tree, or server state.

enum PrismGitError: Error, Equatable, LocalizedError, Sendable {
    case remoteProject
    case stationProject
    case missingFolder(String)
    case notRepository
    case gitUnavailable
    case timedOut
    case outputTooLarge
    case invalidRevision
    case noSelection
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .remoteProject:
            return L("Удалённый проект. Git-панель не обращается к серверу и работает только с локальной папкой.", "Remote project. The Git panel does not contact the server and works only with a local folder.")
        case .stationProject:
            return L("Проверь привязку проекта Server AI.", "Check the Server AI project assignment.")
        case .missingFolder(let path):
            return L("Папка проекта не найдена:\n", "Project folder not found:\n") + path
        case .notRepository:
            return L("В этой папке нет Git-репозитория.", "There is no Git repository in this folder.")
        case .gitUnavailable:
            return L("Git недоступен на этом Mac.", "Git is unavailable on this Mac.")
        case .timedOut:
            return L("Git не ответил вовремя. Операция остановлена.", "Git timed out. The operation was stopped.")
        case .outputTooLarge:
            return L("Слишком большой вывод Git. Показана только безопасная часть.", "Git output is too large. Only the safe part is shown.")
        case .invalidRevision:
            return L("Некорректный идентификатор коммита.", "Invalid commit ID.")
        case .noSelection:
            return L("Ничего не выбрано.", "Nothing selected.")
        case .commandFailed(let detail):
            return detail.isEmpty ? L("Git завершился с ошибкой.", "Git failed.") : "Git: " + detail
        }
    }
}

enum PrismGitSide: String, Equatable, Sendable {
    case staged
    case unstaged

    var title: String {
        switch self {
        case .staged: return L("Индекс", "Staged")
        case .unstaged: return L("Рабочая копия", "Unstaged")
        }
    }
}

enum PrismGitChangeKind: Equatable, Sendable {
    case modified
    case added
    case deleted
    case renamed
    case copied
    case typeChanged
    case unmerged
    case untracked
    case unknown(String)

    init(code: Character) {
        switch code {
        case "M": self = .modified
        case "A": self = .added
        case "D": self = .deleted
        case "R": self = .renamed
        case "C": self = .copied
        case "T": self = .typeChanged
        case "U": self = .unmerged
        case "?": self = .untracked
        default: self = .unknown(String(code))
        }
    }

    static func parse(_ code: Character?) -> PrismGitChangeKind? {
        guard let code, code != "." else { return nil }
        return PrismGitChangeKind(code: code)
    }

    var symbol: String {
        switch self {
        case .modified: return "M"
        case .added: return "A"
        case .deleted: return "D"
        case .renamed: return "R"
        case .copied: return "C"
        case .typeChanged: return "T"
        case .unmerged: return "U"
        case .untracked: return "?"
        case .unknown(let value): return value.isEmpty ? "•" : String(value.prefix(1))
        }
    }

    var title: String {
        switch self {
        case .modified: return L("изменён", "modified")
        case .added: return L("новый файл", "added")
        case .deleted: return L("удалён", "deleted")
        case .renamed: return L("переименован", "renamed")
        case .copied: return L("копия", "copied")
        case .typeChanged: return L("сменил тип", "type changed")
        case .unmerged: return L("конфликт", "conflict")
        case .untracked: return L("не отслеживается", "untracked")
        case .unknown: return L("изменён", "modified")
        }
    }

    var isDeleted: Bool {
        if case .deleted = self { return true }
        return false
    }

    var isNew: Bool {
        switch self {
        case .added, .untracked: return true
        default: return false
        }
    }

    var isRenameOrCopy: Bool {
        switch self {
        case .renamed, .copied: return true
        default: return false
        }
    }
}

struct PrismGitChange: Equatable, Sendable {
    // Paths are relative to the repository worktree root, exactly as Git
    // reports them in porcelain v2 -z output.
    let path: String
    let originalPath: String?
    let staged: PrismGitChangeKind?
    let unstaged: PrismGitChangeKind?
    let isUnmerged: Bool
    let stagedSignature: String?
    let unstagedSignature: String?

    var hasStaged: Bool { staged != nil && !isUnmerged }
    var hasUnstaged: Bool { unstaged != nil }

    func kind(for side: PrismGitSide) -> PrismGitChangeKind? {
        switch side {
        case .staged: return hasStaged ? staged : nil
        case .unstaged: return unstaged
        }
    }

    func signature(for side: PrismGitSide) -> String? {
        switch side {
        case .staged: return hasStaged ? stagedSignature : nil
        case .unstaged: return unstagedSignature
        }
    }

    var displayPath: String {
        guard let originalPath, !originalPath.isEmpty, originalPath != path else { return path }
        return originalPath + " → " + path
    }
}

struct PrismGitBranch: Equatable, Sendable {
    let name: String
    let isDetached: Bool
    let oid: String?
    let upstream: String?
    let ahead: Int
    let behind: Int

    var displayName: String {
        if isDetached {
            if let oid, !oid.isEmpty { return "HEAD · " + String(oid.prefix(7)) }
            return "HEAD"
        }
        return name.isEmpty ? "HEAD" : name
    }

    var syncText: String? {
        guard !isDetached else { return nil }
        var parts = [String]()
        if ahead > 0 { parts.append("↑\(ahead)") }
        if behind > 0 { parts.append("↓\(behind)") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct PrismGitCommit: Equatable, Sendable {
    let hash: String
    let shortHash: String
    let author: String
    let date: Date?
    let dateText: String
    let parents: [String]
    let subject: String

    var isMerge: Bool { parents.count > 1 }
}

struct PrismGitSnapshot: Equatable, Sendable {
    let repositoryRoot: URL
    let projectRoot: URL
    let gitDirectory: URL
    let watchPaths: [String]
    let branch: PrismGitBranch
    let changes: [PrismGitChange]
    let commits: [PrismGitCommit]
    let historyNote: String?
    let filterDrivers: [String]

    var stagedCount: Int { changes.filter(\.hasStaged).count }
    var unstagedCount: Int { changes.filter(\.hasUnstaged).count }
    var totalChangeEntries: Int { stagedCount + unstagedCount }

    // The editor receives a path relative to the project folder. The usual
    // case is a repository at the project root; nested folders are also safe.
    func projectRelativePath(forRepositoryPath path: String) -> String {
        if repositoryRoot.path == projectRoot.path {return path}
        let root = repositoryRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let project = projectRoot.resolvingSymlinksInPath().standardizedFileURL.path
        if root == project { return path }
        let rootPrefix = root.hasSuffix("/") ? root : root + "/"
        let projectPrefix = project.hasSuffix("/") ? project : project + "/"
        guard projectPrefix.hasPrefix(rootPrefix) else { return path }
        let nested = String(projectPrefix.dropFirst(rootPrefix.count))
        guard !nested.isEmpty else { return path }
        if path == nested { return "." }
        let nestedPrefix = nested.hasSuffix("/") ? nested : nested + "/"
        if path.hasPrefix(nestedPrefix) { return String(path.dropFirst(nestedPrefix.count)) }
        return path
    }

    func openPath(for change: PrismGitChange) -> String {
        projectRelativePath(forRepositoryPath: change.path)
    }
}

enum PrismGitSelection: Equatable, Sendable {
    case file(PrismGitSide, String)
    case commit(String)

    var fileKey: String? {
        if case .file(let side, let path) = self { return side.rawValue + ":" + path }
        return nil
    }
}

struct PrismGitFileEntry: Equatable, Sendable {
    let side: PrismGitSide
    let change: PrismGitChange
    let kind: PrismGitChangeKind
    let signature: String

    var path: String { change.path }
    var identity: String { side.rawValue + ":" + change.path }
    var selection: PrismGitSelection { .file(side, change.path) }
}

struct PrismGitDiffLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case meta
        case fileHeader
        case hunkHeader
        case context
        case addition
        case deletion
        case noNewline
        case binary
        case note
    }

    let kind: Kind
    let oldNumber: Int?
    let newNumber: Int?
    let text: String
}

struct PrismGitDiff: Equatable, Sendable {
    let lines: [PrismGitDiffLine]
    let additions: Int
    let deletions: Int
    let isBinary: Bool
    let truncated: Bool

    static let empty = PrismGitDiff(lines: [], additions: 0, deletions: 0, isBinary: false, truncated: false)

    var isEmpty: Bool { lines.isEmpty }

    var summary: String {
        var parts = [String]()
        if additions > 0 { parts.append("+\(additions)") }
        if deletions > 0 { parts.append("−\(deletions)") }
        if isBinary { parts.append(L("двоичный", "binary")) }
        if truncated { parts.append(L("частично", "partial")) }
        return parts.joined(separator: " ")
    }
}

struct PrismGitLimits: Equatable, Sendable {
    var commandTimeout: TimeInterval = 5
    var configTimeout: TimeInterval = 2
    var outputLimit: Int = 2 * 1024 * 1024
    var stderrLimit: Int = 64 * 1024
    var configOutputLimit: Int = 256 * 1024
    var historyLimit: Int = 80
    var untrackedFileLimit: Int = 512 * 1024
}

enum PrismGitProjectGate {
    static func validate(_ project: Project) -> PrismGitError? {
        if project.workspaceStation != nil {return nil}
        if project.station != nil { return .stationProject }
        if project.remote != nil { return .remoteProject }
        return nil
    }
}

// Review state is deliberately separate from the repository. A mark stores
// the signature of the exact change the reviewer saw. Refreshing keeps marks
// for unchanged files and drops a mark when an agent edits that file again.
struct PrismGitReviewState: Equatable, Sendable {
    private(set) var viewed: [String: String] = [:]

    static func key(side: PrismGitSide, path: String) -> String {
        side.rawValue + ":" + path
    }

    mutating func reconcile(with snapshot: PrismGitSnapshot?) {
        guard let snapshot else {
            viewed.removeAll(keepingCapacity: false)
            return
        }
        var next = [String: String]()
        for change in snapshot.changes {
            if change.hasStaged, let signature = change.stagedSignature {
                let key = Self.key(side: .staged, path: change.path)
                if viewed[key] == signature { next[key] = signature }
            }
            if change.hasUnstaged, let signature = change.unstagedSignature {
                let key = Self.key(side: .unstaged, path: change.path)
                if viewed[key] == signature { next[key] = signature }
            }
        }
        viewed = next
    }

    func isViewed(side: PrismGitSide, path: String, signature: String?) -> Bool {
        guard let signature else { return false }
        return viewed[Self.key(side: side, path: path)] == signature
    }

    mutating func setViewed(_ value: Bool, side: PrismGitSide, path: String, signature: String?) {
        let key = Self.key(side: side, path: path)
        if value, let signature {
            viewed[key] = signature
        } else {
            viewed.removeValue(forKey: key)
        }
    }

    @discardableResult
    mutating func toggle(side: PrismGitSide, path: String, signature: String?) -> Bool {
        guard let signature else { return false }
        let next = !isViewed(side: side, path: path, signature: signature)
        setViewed(next, side: side, path: path, signature: signature)
        return next
    }
}
