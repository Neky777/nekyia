import Foundation

struct ExtensionReceipt: Codable, Sendable {
    let id, revision, kind, name: String
    let agents: [AgentKind]
    let root, repo, source, commit: String?
    let enabled: Bool
    let intact: Bool?
    var identity: [String:String] { ["id":id,"revision":revision] }
}

enum ServerTransport: Sendable, Equatable {
    case process(String, [String])
    case http(String)

    var spec: [String:Any] {
        switch self {
        case let .process(path, args): return ["command":path, "args":args]
        case let .http(url): return ["url":url]
        }
    }
}

// Call off the main actor. An absent root explicitly selects this host's global
// library. Receipts never include command arguments or endpoint details.
struct ExtensionLibrary: Sendable {
    let remote: RemoteTarget?
    var home: URL? = nil
    var sessionHelper: URL? = nil
    // Only used for explicit station targets. The default performs the paired
    // station verification and can do network I/O; call off the UI actor.
    var resolveStation: @Sendable (RemoteTarget) throws -> RemoteTarget = { try $0.projectToolsTarget() }
    private struct Reply: Decodable {
        let issue: String?
        let entry: ExtensionReceipt?
        let items: [ExtensionReceipt]?
    }
    // Resolves an explicit station target through the paired station engine
    // and requires a regular, validated Linux target for the same host. Never
    // falls back to the local Mac library. May perform network I/O: call only
    // from off-main-actor work.
    static func resolvedRemote(
        _ remote: RemoteTarget,
        resolveStation: @Sendable (RemoteTarget) throws -> RemoteTarget = { try $0.projectToolsTarget() }
    ) throws -> RemoteTarget {
        guard remote.isStation else { return remote }
        guard remote.valid else { throw ExtensionManagerIssue.stationUnavailable }
        let target = try resolveStation(remote)
        guard !target.isStation, target.valid, target.host == remote.host else {
            throw ExtensionManagerIssue.stationUnavailable
        }
        return target
    }
    private func request(_ fields: [String:Any], _ payload: Data = Data()) throws -> Reply {
        let message = try JSONSerialization.data(withJSONObject: fields)
        guard message.count <= 160 * 1024, payload.count <= 8 << 20 else { throw CocoaError(.fileReadTooLarge) }
        let data: Data
        if let remote {
            let target = try Self.resolvedRemote(remote, resolveStation: resolveStation)
            let bridge = try RemoteSSH(target)
            // Bootstrap before sending an attachment larger than the SSH pipe.
            if !payload.isEmpty { _ = try bridge.call("library",["op":"list"]) }
            let (meta, stream) = try bridge.call("library",fields,initial:payload)
            defer { try? stream.close() }
            guard let n = meta["bytes"] as? Int, (1...2097152).contains(n) else { throw SSHIssue() }
            data = try OpenSSH.read(stream,n)
        } else {
            guard let bin = Bundle.main.executableURL?.deletingLastPathComponent() else { throw CocoaError(.fileNoSuchFile) }
            let proc = Process(), input = Pipe(), output = Pipe()
            proc.executableURL = sessionHelper ?? bin.appendingPathComponent("nekyia-session")
            proc.arguments = ["--library"]
            if let home { proc.environment = ["HOME":home.path] }
            proc.standardInput = input
            proc.standardOutput = output
            proc.standardError = FileHandle.nullDevice
            var length = UInt32(message.count).bigEndian
            try proc.run()
            do {
                try input.fileHandleForWriting.write(contentsOf:withUnsafeBytes(of:&length) { Data($0) } + message + payload)
                try input.fileHandleForWriting.close()
                data = try output.fileHandleForReading.readToEnd() ?? Data()
            } catch {
                try? input.fileHandleForWriting.close()
                try? output.fileHandleForReading.close()
                proc.waitUntilExit()
                throw error
            }
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        let result = try JSONDecoder().decode(Reply.self,from:data)
        switch result.issue {
        case nil: return result
        case "conflict": throw ProjectCreation.Issue(L("Версия изменилась или путь занят. Существующие файлы сохранены.", "The version changed or the path is in use. Existing files were preserved."))
        case "busy": throw ProjectCreation.Issue(L("Идёт другое обновление библиотеки.", "Another library update is in progress."))
        case "missing": throw ProjectCreation.Issue(L("Папка или файл больше не доступны.", "The folder or file is no longer available."))
        default: throw ProjectCreation.Issue(L("Проверь параметры, путь и права доступа.", "Check the parameters, path, and access permissions."))
        }
    }
    private func put(_ fields: [String:Any], _ replacing: ExtensionReceipt?, _ payload: Data = Data()) throws -> ExtensionReceipt {
        var spec = fields
        spec["op"] = "put"
        if let replacing { spec.merge(replacing.identity) { _,new in new } }
        guard let receipt = try request(spec,payload).entry else { throw CocoaError(.fileWriteUnknown) }
        return receipt
    }
    func list(check: Bool = false) throws -> [ExtensionReceipt] {
        guard let rows = try request(["op":check ? "check":"list"]).items else { throw CocoaError(.fileReadCorruptFile) }
        return rows
    }
    func install(_ bundle: SkillBundle, agents: [AgentKind], root: String?, replacing: ExtensionReceipt? = nil) throws -> ExtensionReceipt {
        var spec: [String:Any] = ["kind":"skill","name":bundle.name,"repo":bundle.repo,"commit":bundle.revision,
            "agents":agents.map(\.rawValue),"root":root as Any? ?? NSNull(),
            "files":bundle.files.map { ["path":$0.0,"bytes":$0.1.count] as [String:Any] }]
        spec["source"] = bundle.source
        return try put(spec,replacing,bundle.files.reduce(into:Data()) { $0.append($1.1) })
    }
    func update(_ item: ExtensionReceipt) async throws -> ExtensionReceipt {
        guard item.kind == "skill", let address = item.source else { throw URLError(.badURL) }
        let bundle = try await SkillSource(address).fetch()
        guard bundle.name == item.name, bundle.repo == item.repo else { throw URLError(.badServerResponse) }
        return try install(bundle,agents:item.agents,root:item.root,replacing:item)
    }
    func server(_ name: String, _ transport: ServerTransport, agents: [AgentKind], root: String?,
                replacing: ExtensionReceipt? = nil) throws -> ExtensionReceipt {
        try put(["kind":"mcp","name":name,"server":transport.spec,"agents":agents.map(\.rawValue),
                 "root":root as Any? ?? NSNull()],replacing)
    }
    func enable(_ item: ExtensionReceipt, _ value: Bool) throws -> ExtensionReceipt {
        let spec = item.identity.merging(["op":value ? "enable":"disable"]) { _,new in new }
        guard let result = try request(spec).entry else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
    func assign(_ item: ExtensionReceipt, to agents: [AgentKind]) throws -> ExtensionReceipt {
        var spec: [String:Any] = item.identity
        spec["op"] = "assign"
        spec["agents"] = agents.map(\.rawValue)
        guard let result = try request(spec).entry else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
    func remove(_ item: ExtensionReceipt) throws {
        _ = try request(item.identity.merging(["op":"remove"]) { _,new in new })
    }
}
