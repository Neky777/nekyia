import Foundation

/// A paired station contributes its SSH address only. Its existing terminal
/// and the SSH projects on the same machine have separate lifecycles.
struct ServerDestination: Equatable, Sendable {
    let host: String
    let name: String
    let paired: Bool

    @MainActor static func choices(_ owner: Host) -> [Self] {
        guard !owner.testing, !isFlowPreview else { return [] }
        return choices(pairedHost: StationLink.pairedHost, saved: owner.servers.saved)
    }

    static func choices(pairedHost: String?, saved: [SavedServer]) -> [Self] {
        var result = [Self]()
        if let host = pairedHost, RemoteTarget.accepts(host) {
            result.append(Self(host:host, name:"Server AI", paired:true))
        }
        var labels = Set(result.map(\.name) + [L("Этот Mac", "This Mac"), "Server AI"])
        for item in saved where RemoteTarget.accepts(item.host) && !result.contains(where: { $0.host == item.host }) {
            var label = item.name
            if !labels.insert(label).inserted {
                label += " · " + item.host
                while !labels.insert(label).inserted { label += " " }
            }
            result.append(Self(host:item.host, name:label, paired:false))
        }
        return result
    }

    func verify() throws {
        guard RemoteTarget.accepts(host) else { throw SSHIssue() }
        if paired { try StationLink.verifyHost(host) }
    }

    func inspect() throws -> (RemoteTarget, String) {
        let info = try inspectProject()
        return (info.target, info.home)
    }

    func inspectProject() throws -> (target: RemoteTarget, home: String, canCreatePrivate: Bool) {
        try verify()
        let cpu = try RemoteSSH.architecture(host)
        let ssh = try RemoteSSH(RemoteTarget(host:host, architecture:cpu, agents:[.zsh]))
        let (reply, stream) = try ssh.call("project_info", [:])
        defer { try? stream.close() }
        let (target, home) = try decode(reply, cpu:cpu)
        return (target, home, reply["canCreatePrivate"] as? Bool == true)
    }

    private static func validFolder(_ path: String) -> Bool {
        guard path.utf8.count < 4096, path.utf8.first == 47,
              !path.unicodeScalars.contains(where:{ $0.properties.generalCategory == .control }) else { return false }
        return path == "/" || path.utf8.dropFirst().split(separator:47, omittingEmptySubsequences:false).allSatisfy {
            !$0.isEmpty && $0.count <= 255 && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8)
        }
    }

    static func destination(parent: String, name: String) -> String? {
        guard validFolder(parent), !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
              name == name.trimmingCharacters(in:.whitespacesAndNewlines),
              !name.unicodeScalars.contains(where:{ $0 == "/" || $0 == "\\" || $0.properties.generalCategory == .control })
        else { return nil }
        let path = (parent == "/" ? "" : parent) + "/" + name
        return path.utf8.count < 4096 ? path : nil
    }

    func decode(_ reply: [String:Any], cpu: String, expecting: String? = nil,
                agent: AgentKind? = nil, privateSlug: String? = nil) throws -> (RemoteTarget, String) {
        guard reply["version"] as? Int == 1 else { throw SSHIssue() }
        if let issue = reply["issue"] as? String {
            if issue == "github_created" {
                guard let privateSlug, let value = reply["repository"] as? String,
                      let repo = ProjectCreation.repository(from:value), repo.slug == value, repo.name == privateSlug
                else { throw ProjectIssue(code:"github_unconfirmed") }
                throw ProjectIssue(code:issue, repository:value)
            }
            throw ProjectIssue(code:issue)
        }
        guard let path = reply["path"] as? String, Self.validFolder(path),
              expecting.map({ $0.utf8.elementsEqual(path.utf8) }) ?? true,
              let list = reply["agents"] as? [String], Set(list).count == list.count else { throw SSHIssue() }
        let target = RemoteTarget(host:host, architecture:cpu, agents:list.compactMap(AgentKind.init))
        guard target.valid, !target.isStation, target.agents.count == list.count,
              agent.map(target.agents.contains) ?? true else { throw SSHIssue() }
        return (target, path)
    }

    // Plain folders, clones and private publication are distinct intents.
    // A missing or invalid repository must never turn into a new publication.
    static func creationRequest(parent: String, name: String, agent: AgentKind,
                                repository: String? = nil, privateSlug: String? = nil)
    throws -> (action: String, fields: [String:Any]) {
        var fields: [String:Any] = ["parent":parent, "name":name, "agent":agent.rawValue]
        if let repository {
            guard privateSlug == nil, ProjectCreation.repository(from:repository)?.slug == repository
            else { throw ProjectIssue(code:"repository") }
            fields["repository"] = repository
            return ("clone_project", fields)
        }
        if let privateSlug {
            guard ProjectCreation.validSlug(privateSlug), ProjectCreation.slug(for:name) == privateSlug
            else { throw ProjectIssue(code:"repository") }
            fields["slug"] = privateSlug
            return ("create_github_project", fields)
        }
        return ("create_project", fields)
    }

    func create(target: RemoteTarget, parent: String, name: String, agent: AgentKind,
                repository: String? = nil, privateSlug: String? = nil) throws -> (RemoteTarget, String) {
        try verify()
        guard target.valid, !target.isStation, target.host == host, target.agents.contains(agent),
              let path = Self.destination(parent:parent, name:name) else { throw SSHIssue() }
        let request = try Self.creationRequest(parent:parent, name:name, agent:agent,
                                               repository:repository, privateSlug:privateSlug)
        let ssh = try RemoteSSH(target)
        do {
            let (reply, stream) = try ssh.call(request.action, request.fields)
            defer { try? stream.close() }
            return try decode(reply, cpu:target.architecture, expecting:path, agent:agent, privateSlug:privateSlug)
        } catch let issue as ProjectIssue {
            throw issue
        } catch {
            // A dropped acknowledgement may follow a successful rename.
            throw ProjectIssue(code:privateSlug == nil ? "unknown" : "github_unconfirmed")
        }
    }

    struct ProjectIssue: LocalizedError {
        let code: String
        let repository: String?
        init(code: String, repository: String? = nil) {
            self.code = code
            self.repository = repository
        }
        var checkFolder: Bool { !["parent","name","agent","permission","repository","clone","timeout","gh","github_created","github_login"].contains(code) }
        var errorDescription: String? {
            switch code {
            case "gh": return L("На сервере нужны Git и GitHub CLI (gh).", "Install Git and GitHub CLI (gh) on the server.")
            case "github_login": return L("Проверь сеть и gh auth login на сервере.", "Check the connection and gh auth login on the server.")
            case "github_created": return L("Репозиторий создан. Повтори клонирование.", "Repository created. Retry the clone below.")
            case "github_unconfirmed": return L("Проверь GitHub и папку перед повтором.", "No confirmation. Check GitHub and the folder first.")
            case "exists": return L("Папка уже есть. Нажми «Открыть папку…».", "Folder already exists. Use Open Folder…")
            case "parent": return L("Выбери доступную родительскую папку.", "Choose an accessible parent folder.")
            case "name": return L("Проверь название папки.", "Check the folder name.")
            case "agent": return L("Агент недоступен. Обнови список.", "Agent unavailable. Refresh the list.")
            case "permission": return L("Нет прав на создание папки. Выбери другую.", "Permission denied. Choose a different parent folder.")
            case "repository": return L("Укажи репозиторий GitHub как owner/repo.", "Enter the GitHub repository as owner/repo.")
            case "clone": return L("Не удалось клонировать репозиторий по HTTPS.", "Couldn't clone the repository over HTTPS.")
            case "timeout": return L("Клонирование репозитория заняло слишком много времени.", "Cloning the repository timed out.")
            default: return L("Нет подтверждения. Проверь через «Открыть папку…».", "Creation unconfirmed. Check with Open Folder…")
            }
        }
    }
}
