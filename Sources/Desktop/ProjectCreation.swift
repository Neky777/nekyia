import Foundation
import Darwin

enum ProjectRepo: Codable, Equatable, Sendable {
    case pending(String)
    case unlinked(String)
    case connected(String)

    var webURL: URL? {
        switch self {
        case .pending: return nil
        case .connected(let name), .unlinked(let name):
            let pieces = name.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count == 2, pieces.allSatisfy({ ProjectCreation.validSlug(String($0)) }) else { return nil }
            return URL(string: "https://github.com/" + name)
        }
    }
}

struct GitHubRepository: Equatable, Sendable {
    let owner: String
    let name: String
    var slug: String { owner + "/" + name }
    var cloneURL: String { "https://github.com/" + slug + ".git" }
}

struct ProjectCreation: Sendable {
    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    struct Result: Sendable {
        let folder: URL
        let repo: ProjectRepo?
        let issue: String?
    }
    private struct Created: Decodable {
        let fullName: String
        let isPrivate: Bool
        let defaultBranch: String
        enum CodingKeys: String, CodingKey {
            case fullName = "full_name"
            case isPrivate = "private"
            case defaultBranch = "default_branch"
        }
    }
    let runtime: AgentRuntime

    static func validSlug(_ slug: String) -> Bool {
        !slug.isEmpty && slug.count <= 100 && slug != "." && slug != ".." &&
        !slug.lowercased().hasSuffix(".git") &&
        slug.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [45,46,95].contains($0) }
    }
    static func slug(for name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
        let ascii = latin.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let safe = ascii.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
        return String(safe.trimmingCharacters(in: CharacterSet(charactersIn: ".-")).prefix(100))
    }
    static func validOwner(_ owner: String) -> Bool {
        !owner.isEmpty && owner.count <= 39 && owner.first != "-" && owner.last != "-" &&
        owner.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || $0 == 45 }
    }
    /// Accepts owner/repo, https://github.com/owner/repo(.git), github.com/owner/repo
    /// and git@github.com:owner/repo.git, returning the canonical owner/repo slug.
    static func repository(from input: String) -> GitHubRepository? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 512,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let lower = trimmed.lowercased()
        var rest: Substring
        if lower.hasPrefix("git@github.com:") {
            rest = trimmed.dropFirst("git@github.com:".count)
        } else if lower.hasPrefix("https://github.com/") {
            rest = trimmed.dropFirst("https://github.com/".count)
        } else if lower.hasPrefix("github.com/") {
            rest = trimmed.dropFirst("github.com/".count)
        } else if trimmed.contains("://") || trimmed.contains("@") || trimmed.contains(":") {
            return nil
        } else {
            rest = Substring(trimmed)
        }
        while rest.hasSuffix("/") { rest = rest.dropLast() }
        if rest.lowercased().hasSuffix(".git") { rest = rest.dropLast(4) }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]), name = String(parts[1])
        guard validOwner(owner), validSlug(name) else { return nil }
        return GitHubRepository(owner: owner, name: name)
    }
    static func location(parent: URL, name: String) throws -> URL {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard parent.isFileURL, !label.isEmpty, label != ".", label != "..", label.lowercased() != ".git",
              !label.contains("/"), !label.contains(":"), label.utf8.count <= 255,
              label.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Issue(L("Выбери название папки без / и двоеточия.", "Choose a folder name without / or a colon."))
        }
        let base = parent.resolvingSymlinksInPath().standardizedFileURL
        return base.appendingPathComponent(label, isDirectory: true)
    }

    // Called off the main thread. Only the directory successfully created by
    // this request is initialized. Never reuse or remove a pre-existing tree.
    func create(parent: URL, name: String, github: Bool) throws -> Result {
        let folder = try Self.location(parent: parent, name: name)
        let slug = Self.slug(for: folder.lastPathComponent)
        guard !github || Self.validSlug(slug) else { throw Issue(L("Измени название для GitHub.", "Change the name for GitHub.")) }
        guard mkdir(folder.path, 0o700) == 0 else {
            throw Issue(errno == EEXIST
                        ? L("Такая папка уже есть. Открой её через ⌘O.", "That folder already exists. Open it with ⌘O.")
                        : L("Не удалось создать папку. Проверь доступ или выбери другое место.", "Couldn't create the folder. Check access or choose another location."))
        }
        return setup(folder: folder, repo: github ? .pending(slug) : nil)
    }

    // Clones into a folder atomically claimed by this request. An existing
    // tree is never reused, overwritten, or removed after a failed clone.
    func clone(parent: URL, name: String, repository: String) throws -> Result {
        guard let remote = Self.repository(from: repository) else {
            throw Issue(L("Укажи репозиторий GitHub: owner/repo или ссылку на него.",
                          "Enter a GitHub repository: owner/repo or its link."))
        }
        let folder = try Self.location(parent: parent, name: name)
        guard runtime.executable("git") != nil else {
            throw Issue(L("Команда git не найдена в PATH.", "Command git was not found in PATH."))
        }
        let exists = Issue(L("Такая папка уже есть. Открой её через ⌘O.", "That folder already exists. Open it with ⌘O."))
        let denied = Issue(L("Не удалось создать папку. Проверь доступ.", "Could not create the folder. Check access."))
        var info = stat()
        guard lstat(folder.path,&info) != 0 else { throw exists }
        guard errno == ENOENT else { throw denied }
        // Publish only a complete clone. A competing creator wins without losing any files.
        let stage = folder.deletingLastPathComponent().appendingPathComponent(".nekyia-clone-" + UUID().uuidString, isDirectory:true)
        guard mkdir(stage.path,0o700) == 0 else { throw denied }
        defer { try? FileManager.default.removeItem(at:stage) }
        let checkout = stage.appendingPathComponent("repo",isDirectory:true)
        try clone(into:checkout, remote:remote)
        guard lstat(checkout.appendingPathComponent(".git").path,&info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw denied }
        guard renamex_np(checkout.path,folder.path,UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? exists : denied
        }
        return Result(folder:folder,repo:.connected(remote.slug),issue:nil)
    }

    // Share the same sign-in for clone and the initial fetch. Keep the helper
    // scoped to this invocation, including when retrying after a failed fetch.
    private var githubCredentials: [String] {
        guard runtime.executable("gh") != nil else { return [] }
        return ["-c", "credential.https://github.com.helper=!gh auth git-credential"]
    }

    private func clone(into folder: URL, remote: GitHubRepository) throws {
        var arguments = ["-c", "protocol.allow=never", "-c", "protocol.https.allow=always"] + githubCredentials
        arguments += ["-c", "advice.detachedHead=false", "clone", "--origin", "origin", "--",
                      remote.cloneURL, folder.path]
        let (status, _) = try execute("git", arguments, folder.deletingLastPathComponent(), timeout: 300)
        guard status == 0 else {
            throw Issue(L("Не удалось клонировать \(remote.slug). Проверь адрес и доступ; для приватного репозитория войди в gh.",
                          "Couldn't clone \(remote.slug). Check the address and access; sign in to gh for a private repository."))
        }
    }

    func setup(folder: URL, repo: ProjectRepo?) -> Result {
        var state = repo
        do {
            if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                _ = try run("git", ["init", "-b", "main"], folder)
            }
            guard let repo else { return Result(folder: folder, repo: nil, issue: nil) }
            if case .connected = repo { return Result(folder: folder, repo: repo, issue: nil) }

            let created: Created
            switch repo {
            case .pending(let slug):
                guard Self.validSlug(slug) else { throw Issue(L("Недопустимое имя репозитория.", "Invalid repository name.")) }
                try requireFresh(folder)
                guard try optional("git", ["remote", "get-url", "origin"], folder) == nil else {
                    throw Issue(L("В папке уже есть origin. Существующее подключение сохранено.",
                                  "The folder already has an origin. The existing connection was preserved."))
                }
                let response = try run("gh", ["api", "--hostname", "github.com", "--method", "POST",
                                              "user/repos", "-f", "name=" + slug,
                                              "-F", "private=true", "-F", "auto_init=true"], folder)
                created = try decode(response)
                guard created.isPrivate, created.fullName.hasSuffix("/" + slug),
                      ProjectRepo.unlinked(created.fullName).webURL != nil else {
                    throw Issue(L("GitHub не подтвердил создание приватного репозитория. Проверь свой аккаунт.",
                                  "GitHub didn't confirm the private repository. Check your account."))
                }
                state = .unlinked(created.fullName)
            case .unlinked(let name):
                guard ProjectRepo.unlinked(name).webURL != nil else {
                    throw Issue(L("Некорректный репозиторий в настройках проекта.", "Invalid repository in the project settings."))
                }
                let response = try run("gh", ["api", "--hostname", "github.com", "repos/" + name], folder)
                created = try decode(response)
                guard created.isPrivate, created.fullName == name else {
                    throw Issue(L("GitHub не подтвердил, что этот репозиторий приватный.",
                                  "GitHub didn't confirm that this repository is private."))
                }
            case .connected:
                return Result(folder: folder, repo: repo, issue: nil)
            }

            guard Self.validBranch(created.defaultBranch) else {
                throw Issue(L("GitHub вернул некорректную основную ветку.", "GitHub returned an invalid default branch."))
            }
            try connect(folder: folder, name: created.fullName, branch: created.defaultBranch)
            state = .connected(created.fullName)
            return Result(folder: folder, repo: state, issue: nil)
        } catch {
            return Result(folder: folder, repo: state, issue: error.localizedDescription)
        }
    }

    private func decode(_ response: Data) throws -> Created {
        guard let result = try? JSONDecoder().decode(Created.self, from: response) else {
            throw Issue(L("GitHub не подтвердил приватный репозиторий. Проверь свой аккаунт.",
                          "GitHub didn't confirm the private repository. Check your account."))
        }
        return result
    }

    // Provisioning applies only to the empty tree created for this project.
    // Existing files or commits are never uploaded, replaced, or attached.
    private func requireFresh(_ folder: URL) throws {
        guard try optional("git", ["rev-parse", "--verify", "--quiet", "HEAD"], folder) == nil else {
            throw Issue(L("В папке уже есть коммиты. GitHub не подключён и ничего не изменено.",
                          "The folder already has commits. GitHub was not connected and nothing was changed."))
        }
        let status = try run("git", ["status", "--porcelain", "--untracked-files=all"], folder)
        guard status.isEmpty else {
            throw Issue(L("В папке уже есть файлы. GitHub не подключён: файлы не отправлены и не перезаписаны.",
                          "The folder already contains files. GitHub was not connected: nothing was uploaded or overwritten."))
        }
    }

    private func connect(folder: URL, name: String, branch: String) throws {
        let remote = "https://github.com/\(name).git"
        let head = try optional("git", ["rev-parse", "--verify", "--quiet", "HEAD"], folder)
        let currentOrigin = try optional("git", ["remote", "get-url", "origin"], folder)
            .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        if let original = currentOrigin, original != remote {
            throw Issue(L("В папке уже есть другой origin. Существующее подключение сохранено.",
                          "The folder already has a different origin. The existing connection was preserved."))
        }

        if head != nil {
            let current = try run("git", ["symbolic-ref", "--quiet", "--short", "HEAD"], folder)
                .trimmed
            let upstream = try optional("git", ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], folder)?.trimmed
            guard currentOrigin == remote, current == branch, upstream == "origin/\(branch)" else {
                throw Issue(L("В папке уже есть коммиты. GitHub не подключён и ничего не изменено.",
                              "The folder already has commits. GitHub was not connected and nothing was changed."))
            }
            return
        }

        try requireFresh(folder)
        if currentOrigin == nil {
            _ = try run("git", ["remote", "add", "origin", remote], folder)
        }
        let (status, _) = try execute("git", githubCredentials + ["fetch", "--no-tags", "origin"], folder)
        guard status == 0 else {
            throw Issue(L("Репозиторий создан. Не удалось получить ветку с GitHub. Проверь подключение и вход в gh, затем повтори.",
                          "Repository created. Couldn't fetch the branch from GitHub. Check the connection and gh sign-in, then retry."))
        }
        guard try optional("git", ["rev-parse", "--verify", "--quiet",
                                   "refs/remotes/origin/" + branch], folder) != nil else {
            throw Issue(L("GitHub не вернул основную ветку \(branch).", "GitHub didn't return the default branch \(branch)."))
        }

        let current = try run("git", ["symbolic-ref", "--quiet", "--short", "HEAD"], folder).trimmed
        if current != branch {
            _ = try run("git", ["branch", "-m", branch], folder)
        }
        _ = try run("git", ["merge", "--ff-only", "origin/" + branch], folder)
        _ = try run("git", ["branch", "--set-upstream-to=origin/" + branch, branch], folder)
    }

    static func validBranch(_ branch: String) -> Bool {
        guard !branch.isEmpty, branch != "@", branch != "HEAD", !branch.hasPrefix("-"), !branch.hasPrefix("/"),
              !branch.hasSuffix("/"), !branch.hasSuffix("."), !branch.contains(".."),
              !branch.contains("@{"), !branch.contains("//"),
              branch.utf8.allSatisfy({ $0 > 32 && $0 != 127 && ![92, 126, 94, 58, 63, 42, 91].contains($0) }) else {
            return false
        }
        return branch.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".lock")
        }
    }

    private func run(_ name: String, _ args: [String], _ folder: URL) throws -> Data {
        let (status, data) = try execute(name, args, folder)
        guard status == 0 else {
            if name == "gh" {
                throw Issue(L("GitHub не подтвердил приватный репозиторий. Проверь вход в gh, подключение и доступность имени.",
                              "GitHub didn't confirm the private repository. Check your gh sign-in, connection, and whether the name is available."))
            }
            throw Issue(L("Не удалось выполнить git \(args.first ?? ""). Проверь локальный репозиторий.",
                          "Couldn't run git \(args.first ?? ""). Check the local repository."))
        }
        return data
    }

    private func optional(_ name: String, _ args: [String], _ folder: URL) throws -> Data? {
        let (status, data) = try execute(name, args, folder)
        return status == 0 ? data : nil
    }

    private func execute(_ name: String, _ args: [String], _ folder: URL,
                         timeout: TimeInterval = 35) throws -> (Int32, Data) {
        guard let path = runtime.executable(name) else {
            throw Issue(L("Команда \(name) не найдена в PATH.", "Command \(name) was not found in PATH."))
        }
        let task = Process()
        var env = runtime.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_HOST"] = "github.com"
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.environment = env
        task.currentDirectoryURL = folder
        task.standardOutput = output
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        let kill = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
        defer { kill.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, data)
    }
}

private extension Data {
    var trimmed: String {
        String(decoding: self, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
