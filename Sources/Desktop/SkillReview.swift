import Foundation
import CryptoKit

enum SkillNetwork {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    static func read(_ address: String) async throws -> Data {
        try Task.checkCancellation()
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 24)
        request.setValue("NEKYIA", forHTTPHeaderField: "User-Agent")
        let (data, reply) = try await session.data(for: request)
        guard let response = reply as? HTTPURLResponse, response.url?.host == url.host,
              response.url?.scheme == "https", response.statusCode == 200 else {
            throw ProjectCreation.Issue(L("GitHub не вернул файлы. Проверь доступ, ветку и лимит запросов.",
                                          "GitHub could not return the files. Check public access, the branch and rate limit."))
        }
        guard data.count <= 12 << 20 else { throw SkillReview.tooLarge }
        return data
    }
}

struct SkillReview: Sendable {
    struct File: Decodable, Sendable {
        let path, mode, type: String
        let size: Int?
    }
    let name, summary, instructions, folder: String
    let files: [File]
    let bytes: Int
    let download: @Sendable () async throws -> SkillBundle

    static var multiple: ProjectCreation.Issue {
        .init(L("Здесь несколько навыков. Выбери их в разделе «Навыки».",
                "This collection has several skills. Choose them under Skills in Settings."))
    }
    static var missing: ProjectCreation.Issue {
        .init(L("Не найден SKILL.md. Выбери папку навыка или репозиторий с навыками.",
                "No SKILL.md found. Choose a skill folder or a repository containing skills."))
    }
    static var tooLarge: ProjectCreation.Issue {
        .init(L("Слишком большой навык. Лимит на один навык — 512 файлов и 8 МБ.",
                "A skill can contain up to 512 files and 8 MB. Choose a smaller folder."))
    }
    static var unsafeFile: ProjectCreation.Issue {
        .init(L("Проверь имена файлов. Ссылки, дубликаты и скрытые файлы не поддерживаются.",
                "Check the file names. Links, duplicate paths and hidden files are unsupported."))
    }
    static func header(_ data: Data) throws -> (String, String, String) {
        let invalid = ProjectCreation.Issue(L("В начале SKILL.md нужны заголовок --- и поле name.",
                                              "SKILL.md needs a front matter block with a name field."))
        guard let text = String(data: data, encoding: .utf8) else { throw invalid }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")).components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { throw invalid }
        func field(_ key: String) -> String {
            guard let index = lines[1..<end].firstIndex(where: { $0.hasPrefix(key + ":") }) else { return "" }
            var value = String(lines[index].dropFirst(key.count+1)).trimmingCharacters(in: .whitespaces)
            if [">",">-","|","|-"].contains(value) {
                value = lines[(index+1)..<end].prefix { $0.hasPrefix(" ") }.joined(separator:" ")
            }
            return value.trimmingCharacters(in: .whitespaces.union(.init(charactersIn:"'\"")))
        }
        let name = field("name")
        guard ExtensionRules.validSkillName(name) else { throw invalid }
        return (name, field("description"), text)
    }

    // Treat each manifest as a package boundary. Never import sibling skills,
    // the parent repository, or a nested skill that the user did not choose.
    static func discover(_ entries: [File], prefix: String = "", repo: String, commit: String,
                         branch: String? = nil,
                         read: @escaping @Sendable (String) async throws -> Data) async throws -> [Self] {
        let filter = prefix.isEmpty ? "" : prefix + "/"
        let nodes = entries.filter { $0.type != "tree" && $0.path.hasPrefix(filter) }
        let roots = Set(nodes.compactMap { file -> String? in
            guard file.path == "SKILL.md" || file.path.hasSuffix("/SKILL.md") else { return nil }
            let folder = String(file.path.dropLast(8))
            let parts = folder.split(separator:"/")
            guard !parts.contains(where:{ $0.hasPrefix(".") }) else { return nil }
            return folder
        })
        guard !roots.isEmpty else { throw missing }
        guard roots.count <= 128 else { throw multiple }
        var packages = [String:[File]]()
        for file in nodes {
            // Repository metadata is never installed, including in a template.
            if file.type == "blob", ["100644","100755"].contains(file.mode),
               let leaf = file.path.split(separator:"/").last,
               [".gitignore",".gitkeep",".DS_Store"].contains(String(leaf)) { continue }
            var parent = file.path
            while true {
                parent = parent.lastIndex(of:"/").map { String(parent[...$0]) } ?? ""
                if roots.contains(parent) {
                    packages[parent, default: []].append(File(path:String(file.path.dropFirst(parent.count)),
                        mode:file.mode, type:file.type, size:file.size))
                    break
                }
                if parent.isEmpty { break }
                parent.removeLast()
            }
        }
        var results = [Self]()
        var failures = [String]()
        var readBytes = 0
        for root in roots.sorted() {
            try Task.checkCancellation()
            do {
                let rows = packages[root,default:[]].sorted { $0.path < $1.path }
                guard rows.count <= 512 else { throw tooLarge }
                var bytes = 0, seen = Set<String>()
                for entry in rows {
                    let parts = entry.path.components(separatedBy:"/")
                    guard ["100644","100755"].contains(entry.mode), entry.type == "blob",
                          entry.path.utf8.count <= 200, parts.count <= 9,
                          parts.allSatisfy(SkillSource.component), seen.insert(entry.path.lowercased()).inserted,
                          let size = entry.size, size >= 0 else { throw unsafeFile }
                    guard size <= (8 << 20) - bytes else { throw tooLarge }
                    bytes += size
                }
                guard let manifest = rows.first(where:{ $0.path == "SKILL.md" }), let n = manifest.size else { throw missing }
                readBytes += n
                guard readBytes <= 16 << 20 else { throw tooLarge }
                let data = try await read(root + "SKILL.md")
                guard data.count == n else { throw URLError(.badServerResponse) }
                let (name, summary, text) = try header(data)
                let source = branch.map { "https://github.com/\(repo)/tree/\($0)/\(root)" }
                let total = bytes
                results.append(Self(name:name,summary:summary,instructions:text,folder:root,
                    files:rows,bytes:total) {
                    // The exact manifest shown during review travels with the selected files.
                    var items: [(String,Data)] = [("SKILL.md",data)]
                    let remaining = rows.filter { $0.path != "SKILL.md" }
                    try await withThrowingTaskGroup(of:(String,Data).self) { group in
                        var next = remaining.makeIterator()
                        func enqueue(_ file:File) {
                            group.addTask {
                                try Task.checkCancellation()
                                let contents = try await read(root + file.path)
                                guard contents.count == file.size else { throw URLError(.badServerResponse) }
                                return (file.path,contents)
                            }
                        }
                        for _ in 0..<6 { if let file = next.next() { enqueue(file) } }
                        while let item = try await group.next() {
                            items.append(item)
                            if let file = next.next() { enqueue(file) }
                        }
                    }
                    items.sort { $0.0 < $1.0 }
                    return SkillBundle(repo:repo,revision:commit,name:name,files:items,source:source)
                })
            } catch {
                try Task.checkCancellation()
                if roots.count == 1 { throw error }
                failures.append(root + " · " + ExtensionErrorText.message(error))
            }
        }
        if let first = failures.first {
            if results.isEmpty { throw ProjectCreation.Issue(first) }
            results[0].skipped = failures
        }
        return results
    }
    var skipped: [String] = []
}

extension SkillSource {
    func discover(_ get: @escaping @Sendable (String) async throws -> Data) async throws -> [SkillReview] {
        struct Commit: Decodable { let sha:String }
        struct Tree: Decodable { let truncated:Bool; let tree:[SkillReview.File] }
        let api = "https://api.github.com/repos/" + repo
        let decoder = JSONDecoder()
        let sha = try decoder.decode(Commit.self, from:try await get(api+"/commits/"+revision)).sha
        guard sha.utf8.count == 40, sha.allSatisfy(\.isHexDigit) else { throw URLError(.badServerResponse) }
        let result = try decoder.decode(Tree.self, from:try await get(api+"/git/trees/"+sha+"?recursive=1"))
        guard !result.truncated else {
            throw ProjectCreation.Issue(L("GitHub вернул неполный список файлов. Выбери локальную папку.",
                                          "GitHub returned an incomplete tree. Import a local folder instead."))
        }
        return try await SkillReview.discover(result.tree,prefix:prefix,repo:repo,commit:sha,branch:revision) { path in
            guard path.split(separator:"/").allSatisfy({ SkillSource.component(String($0)) }) else { throw SkillReview.unsafeFile }
            return try await get("https://raw.githubusercontent.com/\(repo)/\(sha)/\(path)")
        }
    }
}
