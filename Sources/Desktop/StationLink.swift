import AppKit
import Darwin

enum PrismStationData {
    static func stationReports(_ station:StationLink) throws -> [TeamReport] {
        try station.read("reports")
    }
    static func stationUsage(_ station:StationLink) throws -> [StationUsageRow] {
        try station.read("usage")
    }
}

/// Only the existing terminal is connected. The paired Rust client validates
/// the Engine, owner, project, role and Linux process birth on every attach.
struct StationLink: Codable, Equatable, Sendable {
    let target, project, session, path, name, identity: String
    var mode:String? = nil
    var permission:LeaderMode { mode.flatMap(LeaderMode.init(rawValue:)) ?? .coordinate }

    static let adapter = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/art.nekyia.PrismStudio/Adapters/v29/station-terminal")
    private static let profile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/NEKYIA/Server AI/station.json")
    static var installed:Bool {
        var s = stat()
        return lstat(adapter.path,&s) == 0 && s.st_uid == geteuid() && s.st_mode & S_IFMT == S_IFREG &&
            s.st_mode & 0o077 == 0 && FileManager.default.isExecutableFile(atPath:adapter.path) &&
            FileManager.default.isReadableFile(atPath:profile.path)
    }
    var valid:Bool {
        func identifier(_ text:String,_ prefix:String)->Bool {
            text.hasPrefix(prefix) && (3...96).contains(text.utf8.count) &&
                text.dropFirst(2).allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") }
        }
        return RemoteTarget.accepts(target) && identifier(session,"s_") && identifier(project,"p_") &&
            path.hasPrefix("/") && path.rangeOfCharacter(from:.controlCharacters) == nil &&
            !identity.isEmpty && identity.utf8.count < 1024 && (mode == nil || mode == permission.rawValue)
    }
    var suggestedName:String {
        let url=URL(fileURLWithPath:path,isDirectory:true)
        if url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "worktrees" {
            return url.deletingLastPathComponent().lastPathComponent
        }
        return name
    }
    func makeProject(title:String, color:Int)->Project {
        let target=RemoteTarget(host:target,architecture:"station",agents:[])
        var p=Project(URL(fileURLWithPath:path,isDirectory:true),color:color,sessions:[Session("Codex",agent:.codex)],remote:target)
        p.station=self
        let trimmed=String(title.filter { !$0.isNewline }.prefix(80)).trimmingCharacters(in:.whitespaces)
        p.stationTitle=trimmed.isEmpty ? suggestedName : trimmed
        return p
    }

    private static func task(_ action:String, link:StationLink? = nil, extra:String? = nil) throws -> Process {
        guard installed else {throw SSHIssue(L("Клиент Server AI или его профиль недоступен.", "The Server AI client or its profile is unavailable."))}
        let p=Process()
        p.executableURL=adapter
        var args=[action]
        if let link {
            guard link.valid else {throw SSHIssue(L("Проверь привязку Server AI.", "Check the Server AI assignment."))}
            args.append(String(decoding:try JSONEncoder().encode(link),as:UTF8.self))
        }
        if let extra { args.append(extra) }
        p.arguments=args
        p.environment=["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/usr/bin:/bin"]
        p.standardError=FileHandle.nullDevice
        return p
    }
    private static func output(_ task:Process) throws -> Data {
        let pipe=Pipe()
        task.standardInput=FileHandle.nullDevice
        task.standardOutput=pipe
        try task.run()
        let data=try pipe.fileHandleForReading.readToEnd() ?? Data()
        task.waitUntilExit()
        switch task.terminationStatus {
        case 21,22:throw SSHIssue(L("Server AI не смог подтвердить процесс Codex.", "Server AI couldn't verify the Codex process."))
        case 23:throw SSHIssue(L("Смена режима не подтверждена. Дождись завершения задач и проверь текущую сессию через Server AI.", "Mode change not confirmed. Wait for tasks to finish and check the current session via Server AI."))
        case 24,25:throw SSHIssue(L("Оркестратор изменился. Подключись к текущей сессии через Server AI.", "The orchestrator changed. Connect to the current session via Server AI."))
        case 26:throw SSHIssue(L("Исполнитель завершил работу.", "The worker finished."))
        default:break
        }
        guard task.terminationStatus == 0, data.count < 4 << 20 else {
            throw SSHIssue(L("Server AI не подтвердил операцию. Проверь соединение и доступность прежней сессии.", "Server AI didn't confirm the operation. Check the connection and whether the previous session is available."))
        }
        return data
    }
    static func list() throws -> [Self] {
        try JSONDecoder().decode([Self].self,from:output(task("list"))).filter(\.valid)
    }
    func read<T:Decodable>(_ action:String, extra:String? = nil) throws -> T {
        try JSONDecoder().decode(T.self,from:Self.output(Self.task(action,link:self,extra:extra)))
    }
    func watch() throws -> FileHandle { try OpenSSH.stream(Self.task("watch",link:self)) }
    func attach(_ size:TerminalSize, worker:String? = nil) throws -> FileHandle {
        let stream=try OpenSSH.stream(Self.task(worker == nil ? "attach":"worker",link:self,extra:worker))
        try stream.write(contentsOf:Data([0x52]+size.bytes))
        // Do not accept user input until the exact live terminal sent its first frame.
        var fd=pollfd(fd:stream.fileDescriptor,events:Int16(POLLIN),revents:0)
        var first:UInt8=0
        guard poll(&fd,1,30000)>0, recv(stream.fileDescriptor,&first,1,MSG_PEEK)==1, first==0x48 else {
            try? stream.close()
            throw SSHIssue(L("Нет связи с прежним оркестратором Server AI. Новый процесс не запускался.", "No connection to the previous Server AI orchestrator. No new process was started."))
        }
        return stream
    }

    static var pairedHost: String? {
        struct Pair: Decodable { let target: String }
        guard installed, let data = try? Data(contentsOf:profile),
              let pair = try? JSONDecoder().decode(Pair.self,from:data),
              RemoteTarget.accepts(pair.target) else { return nil }
        return pair.target
    }

    static func verifyHost(_ host:String) throws {
        guard pairedHost == host else {
            throw SSHIssue(L("Проверь привязку Server AI.", "Check the Server AI assignment."))
        }
    }
    static func upload(_ url:URL,target:String) throws -> URL {
        struct Pair:Decodable {let target:String}
        guard try JSONDecoder().decode(Pair.self,from:Data(contentsOf:profile)).target == target,
              ["png","jpg","jpeg","gif","webp","heic","tiff"].contains(url.pathExtension.lowercased()) else {
            throw SSHIssue(L("Оркестратору Server AI можно прикрепить изображение.", "Only images can be attached to the Server AI orchestrator."))
        }
        let task=Process()
        task.executableURL=adapter.deletingLastPathComponent().appendingPathComponent("between-station")
        task.environment=["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/usr/bin:/bin",
                          "DIRIJOR_APP_SUPPORT":profile.deletingLastPathComponent().path]
        task.arguments=[profile.path,"--upload-image",url.path]
        task.standardError=FileHandle.nullDevice
        let path=String(decoding:try output(task),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        guard path.hasPrefix("/home/"), path.contains("/.between-cto/Incoming/"), !path.contains(".."),
              path.rangeOfCharacter(from:.controlCharacters)==nil else { throw SSHIssue(L("Server AI не подтвердил загрузку.", "Server AI didn't confirm the upload.")) }
        return URL(fileURLWithPath:path)
    }
}

extension Host {
    func openStation(request:String? = nil,title:String? = nil) {
        guard window.attachedSheet==nil, !testing else {return}
        let alert=NSAlert()
        alert.messageText=L("Подключение к Server AI…", "Connecting to Server AI…")
        alert.informativeText=L("Проверяю, какие оркестраторы уже работают.", "Checking which orchestrators are already running.")
        alert.addButton(withTitle:L("Отмена", "Cancel"))
        alert.beginSheetModal(for:window) { _ in }
        Task { @MainActor in
            do {
                let choices=try await Task.detached { try StationLink.list() }.value
                guard window.attachedSheet===alert.window else {return}
                window.endSheet(alert.window)
                guard !choices.isEmpty else {throw SSHIssue(L("На Server AI нет доступного оркестратора.", "No orchestrator is available on Server AI."))}
                let link:StationLink
                var label=title ?? ""
                if let request {
                    guard let chosen=choices.first(where:{$0.session==request}) else {throw SSHIssue(L("Нужная сессия недоступна.", "The requested session is unavailable."))}
                    link=chosen
                } else {
                    let choose=NSAlert()
                    choose.messageText=L("Оркестратор Server AI", "Server AI Orchestrator")
                    choose.informativeText=L("Подключится только выбранный терминал. При закрытии NEKYIA он продолжит работать.", "Only the selected terminal will connect. It will keep running after NEKYIA closes.")
                    let view=NSView(frame:CGRect(x:0,y:0,width:380,height:76))
                    let list=NSPopUpButton(frame:CGRect(x:0,y:42,width:380,height:30))
                    list.addItems(withTitles:choices.map { $0.suggestedName + " · " + $0.session })
                    view.addSubview(list)
                    let input=NSTextField(frame:CGRect(x:0,y:4,width:380,height:28))
                    input.placeholderString=L("Название проекта в NEKYIA", "Project name in NEKYIA")
                    view.addSubview(input)
                    choose.accessoryView=view
                    choose.addButton(withTitle:L("Подключиться", "Connect"))
                    choose.addButton(withTitle:L("Отмена", "Cancel"))
                    guard choose.runModal() == .alertFirstButtonReturn, choices.indices.contains(list.indexOfSelectedItem) else {return}
                    link=choices[list.indexOfSelectedItem]
                    label=input.stringValue
                }
                if examples {switchSpace()}
                let p=link.makeProject(title:label,color:workspace.projects.count % 6)
                guard p.validStation else {throw SSHIssue(L("Проверь профиль Server AI.", "Check the Server AI profile."))}
                let id: UUID
                if let old = workspace.projects.compactMap(\.station).first(where:{
                    $0.target == link.target && $0.project == link.project && $0.path == link.path
                }), old.session != link.session {
                    // Explicit selection after an interrupted handoff. A reused
                    // session ID with a different process birth never qualifies.
                    guard request == nil, changingRoles.isEmpty,
                          confirm(L("Подключить текущего оркестратора?", "Connect the current orchestrator?"), L("Прежняя привязка этого проекта будет заменена на выбранную сессию Server AI. Раскладка сохранится.", "The project's previous assignment will be replaced with the selected Server AI session. The layout will be preserved."), L("Подключить", "Connect")),
                          let updated = workspace.replaceStation(old,with:link) else { return }
                    id = updated
                    feeds[id] = nil
                    if let key = workspace.project(id)?.leaderID { windows[key]?.disconnect() }
                } else {
                    guard !workspace.projects.contains(where:{ $0.station?.target == link.target &&
                        $0.station?.session == link.session && $0.station?.identity != link.identity }) else { throw SSHIssue(L("Изменилась идентичность процесса Server AI.", "The Server AI process identity changed.")) }
                    id = workspace.include(p)
                }
                show(.project(id))
                if let key=current.focus,let pane=windows[key],pane.started,!pane.available,!pane.opening {pane.start()}
            } catch {
                if window.attachedSheet===alert.window {window.endSheet(alert.window)}
                if window.attachedSheet==nil {info(error.localizedDescription)}
            }
        }
    }
}
