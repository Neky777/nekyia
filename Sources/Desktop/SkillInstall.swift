import Foundation

struct SkillSource: Sendable {
    let repo: String
    let revision: String
    let prefix: String
    static func component(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 120 && !s.hasPrefix(".") && s.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0)
        }
    }
    init(_ text: String) throws {
        let bad = ProjectCreation.Issue(L("Вставь ссылку GitHub на репозиторий, папку навыка или файл SKILL.md.", "Paste a GitHub link to a repository, skill folder, or SKILL.md file."))
        guard let parts = URLComponents(string:text.trimmingCharacters(in:.whitespacesAndNewlines)),
              parts.host == "github.com",parts.scheme == "https",parts.user == nil,parts.password == nil,parts.port == nil else { throw bad }
        var names = parts.path.split(separator:"/").map(String.init)
        guard names.count >= 2, names.allSatisfy(Self.component) else { throw bad }
        repo = names.prefix(2).joined(separator:"/")
        if names.count == 2 { revision = "HEAD"; prefix = ""; return }
        guard names.count >= 4,["tree","blob"].contains(names[2]) else { throw bad }
        if names[2] == "blob" {
            guard names.last == "SKILL.md" else { throw bad }
            names.removeLast()
        }
        revision = names[3]
        prefix = names.dropFirst(4).joined(separator:"/")
    }


    func fetch() async throws -> SkillBundle {
        let list = try await discover()
        guard list.count == 1 else { throw SkillReview.multiple }
        return try await list[0].download()
    }

    func discover() async throws -> [SkillReview] {
        try await discover { try await SkillNetwork.read($0) }
    }

    func load(_ get: @escaping @Sendable (String) async throws -> Data) async throws -> SkillBundle {
        let list = try await discover(get)
        guard list.count == 1 else { throw SkillReview.multiple }
        return try await list[0].download()
    }
}

struct SkillBundle: Sendable {
    let repo,revision,name:String
    let files:[(String,Data)]
    var source: String? = nil
    func install(_ project: Project, dest: String, home: URL? = nil) throws {
        let agents: [String:[AgentKind]] = [".agents":[.codex,.agy], ".pi":[.pi],
                                            ".claude":[.claude], ".opencode":[.opencode], ".cursor":[.cursor]]
        guard let selected = agents[dest] else { throw CocoaError(.fileWriteInvalidFileName) }
        let library = ExtensionLibrary(remote: project.remote, home: home)
        _ = try library.install(self, agents: selected, root: project.path)
    }
}
