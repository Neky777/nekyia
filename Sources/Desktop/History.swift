import Foundation
import SQLite3

// Only stable identities live in preferences. Never replay old CLI arguments,
// credentials, prompts, terminal output or the source application's environment.
struct HistoryLink: Codable, Equatable, Sendable {
    let source: String
    let conversation: String
    let wasLeader: Bool

    static func validSource(_ id: String) -> Bool {
        id.range(of: #"^s_[a-f0-9]{12}$"#, options: .regularExpression) != nil && id.utf8.count == 14
    }
    static func validOpenCode(_ id: String) -> Bool {
        id.range(of: #"^ses_[A-Za-z0-9_-]{12,64}$"#, options: .regularExpression) != nil && !id.contains("\n")
    }
    func valid(_ kind: AgentKind) -> Bool {
        guard Self.validSource(source) else { return false }
        switch kind {
        case .codex, .pi, .claude:
            return UUID(uuidString:conversation)?.uuidString.lowercased() == conversation
        case .opencode: return Self.validOpenCode(conversation)
        default: return false
        }
    }
}

struct HistoryStore {
    typealias Record = [String:Any]
    let env: [String:String]
    let home: String
    init(_ env: [String:String]) {
        self.env = env
        home = env["HOME"] ?? NSHomeDirectory()
    }
    var legacy: URL { URL(fileURLWithPath:home + "/Library/Application Support/NEKYIA",isDirectory:true) }

    static func regular(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path,&st) == 0 && st.st_mode & S_IFMT == S_IFREG &&
               st.st_uid == geteuid() && st.st_size > 0
    }

    static func read(_ url: URL, limit:Int, header:Bool = false) -> Record? {
        let fd = open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(),
              header || st.st_size <= limit, let bytes = try? handle.read(upToCount:limit) else { return nil }
        let data = header ? bytes.prefix(while:{ $0 != 10 }) : bytes
        return try? JSONSerialization.jsonObject(with:data) as? Record
    }

    @discardableResult
    static func select(_ path:String, _ sql:String, _ values:[String] = [], uri:Bool = false,
                       row:(OpaquePointer) -> Void) -> Int32 {
        var db:OpaquePointer?
        defer { sqlite3_close(db) }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | (uri ? SQLITE_OPEN_URI : 0)
        let opened = sqlite3_open_v2(path,&db,flags,nil)
        guard opened == SQLITE_OK else { return opened }
        var stmt:OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let prepared = sqlite3_prepare_v2(db,sql,-1,&stmt,nil)
        guard prepared == SQLITE_OK, let stmt else { return prepared }
        for (i,value) in values.enumerated() {
            let bound = sqlite3_bind_text(stmt,Int32(i+1),value,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
            guard bound == SQLITE_OK else { return bound }
        }
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            row(stmt)
            result = sqlite3_step(stmt)
        }
        return result
    }

    func state() throws -> Record {
        guard let object = Self.read(legacy.appendingPathComponent("state.json"),limit:32*1024*1024),
              object["version"] as? Int == 1,object["projects"] is [Record], object["sessions"] is [Record] else {
            throw ProjectCreation.Issue(L("Не удалось прочитать список проектов NEKYIA 1. Существующие окна сохранены.", "Couldn't read the NEKYIA 1 project list. Existing windows were preserved."))
        }
        return object
    }

    func leaders() -> Set<String> {
        var result = Set<String>()
        Self.select(legacy.appendingPathComponent("team-v1.sqlite").path,
                    "SELECT json_extract(value,'$.cto') FROM team_config_v1 WHERE json_valid(value)") { row in
            guard let raw = sqlite3_column_text(row,0) else { return }
            let id = String(cString:raw)
            if HistoryLink.validSource(id) { result.insert(id) }
        }
        return result
    }

    // The Codex index may keep the .jsonl path after a native .zst rotation.
    func codex(_ id:String, cwd:String) -> URL? {
        guard UUID(uuidString:id) != nil else { return nil }
        let root = env["CODEX_HOME"] ?? home + "/.codex"
        let sessions = URL(fileURLWithPath:root + "/sessions",isDirectory:true).resolvingSymlinksInPath()
        guard let row = try? CodexIndex.lookup(env,"SELECT rollout_path,cwd FROM threads WHERE id=? AND archived=0",[id]),
              let recorded = row.second,
              recorded == cwd || URL(fileURLWithPath:recorded).resolvingSymlinksInPath().path ==
                URL(fileURLWithPath:cwd).resolvingSymlinksInPath().path else { return nil }
        let raw = row.first
        let item = URL(fileURLWithPath:raw.hasSuffix(".zst") ? String(raw.dropLast(4)) : raw)
        let parent = item.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard item.lastPathComponent.hasSuffix(id + ".jsonl"),
              parent.hasPrefix(sessions.path + "/") || parent == sessions.path else { return nil }
        return [item,item.appendingPathExtension("zst")].first(where:Self.regular)
    }

    func claude(_ id:String, cwd:String) -> URL? {
        guard UUID(uuidString:id) != nil else { return nil }
        let slug = cwd.replacingOccurrences(of:"[^a-zA-Z0-9]", with:"-",options:.regularExpression)
        let url = URL(fileURLWithPath:(env["CLAUDE_CONFIG_DIR"] ?? home+"/.claude") + "/projects/\(slug)/\(id).jsonl")
        return Self.regular(url) ? url : nil
    }

    func originalPi(_ source:String,cwd:String) -> (String,URL)? {
        guard HistoryLink.validSource(source) else { return nil }
        let folder = legacy.appendingPathComponent("sessions/\(source)/provider",isDirectory:true)
        guard folder.resolvingSymlinksInPath().path.hasPrefix(legacy.resolvingSymlinksInPath().path+"/sessions/"),
              let files = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) else { return nil }
        let matches = files.filter { $0.pathExtension == "jsonl" }
        guard matches.count == 1, let file = matches.first,
              let id = Self.piID(file,cwd:cwd),file.lastPathComponent.hasSuffix("_\(id).jsonl") else { return nil }
        return (id,file)
    }

    private static func piID(_ url:URL,cwd:String) -> String? {
        guard let header = read(url,limit:16384,header:true),header["type"] as? String == "session",
              header["cwd"] as? String == cwd,let id = header["id"] as? String,UUID(uuidString:id) != nil else { return nil }
        return id.lowercased()
    }
    func piCopy(_ link:HistoryLink) -> URL {
        URL(fileURLWithPath:home + "/Library/Application Support/\(appSupportID)/Imported/v1/Pi",
            isDirectory:true).appendingPathComponent(link.conversation+".jsonl")
    }
    func piFile(_ link:HistoryLink,cwd:String,prepare:Bool = false) -> URL? {
        guard link.valid(.pi) else { return nil }
        let dest = piCopy(link)
        if Self.regular(dest) { return Self.piID(dest,cwd:cwd) == link.conversation ? dest : nil }
        guard let (id,original) = originalPi(link.source,cwd:cwd),id == link.conversation else { return nil }
        if !prepare { return original }
        let folder = dest.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            var st = stat()
            guard lstat(folder.path,&st) == 0,st.st_mode & S_IFMT == S_IFDIR,
                  st.st_uid == geteuid(),st.st_mode & 0o077 == 0 else { return nil }
            let temp = folder.appendingPathComponent(".copy-" + UUID().uuidString)
            defer { try? fm.removeItem(at:temp) }
            try fm.copyItem(at:original,to:temp)
            guard Self.piID(temp,cwd:cwd) == id, chmod(temp.path,0o600) == 0,
                  Darwin.link(temp.path,dest.path) == 0 || errno == EEXIST,Self.piID(dest,cwd:cwd) == id else { return nil }
            return dest
        } catch { return nil }
    }

    var openCodeDB:String { (env["XDG_DATA_HOME"] ?? home + "/.local/share") + "/opencode/opencode.db" }
    func openCode(_ id:String,cwd:String) -> Bool {
        guard HistoryLink.validOpenCode(id) else { return false }
        var found = false
        for table in ["session_v2","session"] {
            Self.select(openCodeDB,"SELECT 1 FROM \(table) WHERE id=? AND directory=? LIMIT 1",[id,cwd]) { _ in found = true }
            if found { break }
        }
        return found
    }
    func tab(_ directory:URL,cwd:String) -> String? {
        guard let object = Self.read(directory.appendingPathComponent("opencode/latest/tui/tabs.json"),limit:4*1024*1024),
              let folders = object["cwd"] as? Record, let folder = folders[cwd] as? Record,
              let tabs = folder["tabs"] as? [Record],tabs.count == 1,
              let id = tabs.first?["sessionID"] as? String,openCode(id,cwd:cwd) else { return nil }
        return id
    }
}

extension HistoryStore {
    func check(_ session:Session, cwd:String, preparing:Bool) throws {
        guard let link = session.history else { return }
        let unavailable = ProjectCreation.Issue(L("Не удалось подтвердить прежний ID и проект. Новая беседа не создана.", "Couldn't verify the previous ID and project. No new conversation was created."))
        guard link.valid(session.kind) else { throw unavailable }
        let source = legacy.appendingPathComponent("state.json")
        var rows = [Record]()
        // Recheck immediately before every fresh launch, even after Preview
        // itself was restarted. A live PTY reattach never enters this path.
        if FileManager.default.fileExists(atPath:source.path) {
            rows = try state()["sessions"] as? [Record] ?? []
        } else if FileManager.default.fileExists(atPath:legacy.path) { throw unavailable }
        for row in rows {
            let same = row["id"] as? String == link.source
            let native = row["agentSessionID"] as? String
            let matches = session.kind == .opencode ? native == link.conversation : native?.lowercased() == link.conversation
            if !same && !matches { continue }
            if same && row["cwd"] as? String != cwd { throw unavailable }
            if (row["status"] as? Record)?["exited"] == nil {
                if session.kind == .codex, same, matches,
                   abandonedLocalCodex(row,link:link,cwd:cwd) { continue }
                throw ProjectCreation.Issue(L("Беседа ещё открыта в NEKYIA 1. Заверши там только этот сеанс и снова нажми «Продолжить».", "This conversation is still open in NEKYIA 1. End just this session there, then click Continue again."))
            }
        }
        switch session.kind {
        case .codex:
            guard let marker = session.codexMarker,
                  let resolved = CodexHistory.resolve(marker,in:URL(fileURLWithPath:cwd),env:env),
                  resolved == link.conversation, codex(resolved,cwd:cwd) != nil else { throw unavailable }
        case .pi: guard piFile(link,cwd:cwd,prepare:preparing) != nil else { throw unavailable }
        case .opencode: guard openCode(link.conversation,cwd:cwd) else { throw unavailable }
        case .claude: guard claude(link.conversation,cwd:cwd) != nil else { throw unavailable }
        default: throw unavailable
        }
    }
}

extension HistoryStore {
    enum FolderIssue { case missing, permission }
    static func folderIssue(_ path:String) -> FolderIssue? {
        var st = stat()
        if stat(path,&st) != 0 { return errno == ENOENT || errno == ENOTDIR ? .missing : .permission }
        guard st.st_mode & S_IFMT == S_IFDIR else { return .missing }
        return access(path,R_OK | X_OK) == 0 ? nil : .permission
    }

    // Explicit diagnostics from the installed app check its own preferences and
    // filesystem permissions. Print aggregate counts only. Never start the GUI or CLI.
    static func verifySavedHistory() -> Bool {
        guard let data = UserDefaults.standard.data(forKey:"Folders.v1"),
              let workspace = try? JSONDecoder().decode(Workspace.self,from:data), workspace.valid else { return false }
        let env = AgentRuntime(home:NSHomeDirectory(),inherited:ProcessInfo.processInfo.environment).environment
        guard let catalog = try? ImportCatalog(store:HistoryStore(env),workspace:Workspace()) else { return false }
        var total = 0, verified = 0, active = 0, attached = 0, projects = 0, missing = 0, permission = 0
        for project in workspace.projects where project.remote == nil {
            let imported = project.sessions.filter { $0.history != nil }
            if imported.isEmpty { continue }
            projects += 1
            switch folderIssue(project.path) {
            case .missing: missing += 1
            case .permission: permission += 1
            case nil: break
            }
            for session in imported {
                total += 1
                if SessionSocket(id:session.id).exists { attached += 1 }
                if let match = catalog.rows.first(where:{
                    $0.kind == session.kind && $0.root == project.path && $0.link.source == session.history?.source &&
                    $0.link.conversation == session.historyID
                }) {
                    verified += 1
                    if match.active { active += 1 }
                }
            }
        }
        print("Imported \(total) verified \(verified) older-live \(active) local-sockets \(attached)")
        print("Projects \(projects) missing \(missing) permission \(permission)")
        return verified == total
    }
}
