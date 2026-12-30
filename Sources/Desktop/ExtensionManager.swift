import Foundation

// Pure manager rules shared by the Settings UI and tests. It never logs
// command arguments, MCP endpoints or other user input.
enum ExtensionManagerIssue: LocalizedError, Equatable, Sendable {
    case stationUnavailable
    case invalidScope
    case invalidName
    case invalidMCPServerName
    case agentsRequired
    case unsupportedAgent
    case invalidCommand
    case invalidArguments
    case invalidEndpoint
    case updateUnavailable

    var errorDescription: String? {
        switch self {
        case .stationUnavailable:
            return L("Не удалось подтвердить станцию Server AI. Проверь привязку и подключение.", "Could not verify the Server AI station. Check its assignment and connection.")
        case .invalidScope:
            return L("Не удалось определить папку проекта для выбранной области.", "Could not determine the project folder for the selected scope.")
        case .invalidName:
            return L("Имя навыка должно быть от 1 до 64 символов: латиница, цифры, «-», «_» и «.», без точки в начале.", "Skill name must be 1–64 characters: Latin letters, digits, “-”, “_”, and “.”, with no leading dot.")
        case .invalidMCPServerName:
            return L("Имя MCP: латиница, цифры, «-» и «_», до 64 символов, без точек и без начала «nekyia».", "MCP name: Latin letters, digits, “-”, and “_”, up to 64 characters, without dots or a leading “nekyia”.")
        case .agentsRequired:
            return L("Выбери хотя бы одного агента.", "Select at least one agent.")
        case .unsupportedAgent:
            return L("Этот агент не поддерживает навыки и MCP.", "This agent does not support skills or MCP.")
        case .invalidCommand:
            return L("Укажи команду MCP: имя программы или абсолютный путь, без аргументов.", "Enter the MCP command: a program name or absolute path, with no arguments.")
        case .invalidArguments:
            return L("Аргументы MCP: по одному в строке, до 64 аргументов, без управляющих символов и не длиннее 4096 байт.", "MCP arguments: one per line, up to 64 arguments, no control characters, max 4096 bytes.")
        case .invalidEndpoint:
            return L("Укажи https:// адрес или http://localhost / http://127.0.0.1 без параметров, якоря и учётных данных.", "Enter an https:// URL or http://localhost / http://127.0.0.1 with no query, fragment, or credentials.")
        case .updateUnavailable:
            return L("Обновить можно только навык, установленный из GitHub.", "Only a skill installed from GitHub can be updated.")
        }
    }
}

struct ExtensionOperationFailure: Error, Equatable, Sendable {
    let message: String
}

// User-facing errors stay in Russian and never echo supplied values.
enum ExtensionErrorText {
    static func message(_ error: Error) -> String {
        if let issue = error as? ExtensionManagerIssue {
            return issue.errorDescription ?? L("Не удалось выполнить операцию.", "Could not complete the operation.")
        }
        if let issue = error as? ProjectCreation.Issue {
            return issue.errorDescription ?? L("Не удалось выполнить операцию.", "Could not complete the operation.")
        }
        if let issue = error as? SSHIssue {
            return issue.message
        }
        if let failure = error as? ExtensionOperationFailure {
            return failure.message
        }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled:
                return L("Операция отменена.", "Operation canceled.")
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return L("Нет связи с GitHub. Проверь подключение и повтори.", "Could not reach GitHub. Check your connection and try again.")
            default:
                return L("Не удалось получить данные из GitHub. Повтори позже.", "Could not fetch data from GitHub. Try again later.")
            }
        }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileReadTooLarge, .fileWriteOutOfSpace:
                return L("Файл слишком большой для библиотеки расширений.", "The file is too large for the extension library.")
            case .fileReadCorruptFile:
                return L("Повреждён ответ библиотеки расширений.", "The extension library response is corrupted.")
            case .fileNoSuchFile:
                return L("Не найден исполняемый файл NEKYIA для библиотеки расширений.", "The NEKYIA executable for the extension library was not found.")
            case .fileWriteInvalidFileName:
                return L("Недопустимое имя файла.", "Invalid file name.")
            case .fileWriteNoPermission, .fileReadNoPermission:
                return L("Нет доступа к файлам библиотеки расширений.", "No access to the extension library files.")
            case .fileWriteUnknown:
                return L("Не удалось изменить библиотеку расширений. Попробуй ещё раз.", "Could not update the extension library. Try again.")
            default:
                return L("Не удалось выполнить операцию с файлами.", "Could not complete the file operation.")
            }
        }
        return L("Не удалось выполнить операцию. Проверь подключение и права доступа.", "Could not complete the operation. Check your connection and access permissions.")
    }
}

enum ExtensionRules {
    static let supportedAgents = AgentKind.allCases.filter(\.supportsManagedExtensions)

    static func validAtom(_ text: String, allowDot: Bool = true) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 64, !text.hasPrefix(".") else { return false }
        return text.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
                byte == 45 || byte == 95 || (allowDot && byte == 46)
        }
    }

    static func validSkillName(_ name: String) -> Bool {
        name != "synced" && validAtom(name, allowDot: true)
    }

    static func validMCPName(_ name: String) -> Bool {
        name != "synced" && !name.hasPrefix("nekyia") && validAtom(name, allowDot: false)
    }

    static func validatedAgents(_ agents: [AgentKind]) throws -> [AgentKind] {
        guard !agents.isEmpty else { throw ExtensionManagerIssue.agentsRequired }
        var seen = Set<AgentKind>()
        var result: [AgentKind] = []
        for agent in agents {
            guard supportedAgents.contains(agent) else { throw ExtensionManagerIssue.unsupportedAgent }
            if seen.insert(agent).inserted { result.append(agent) }
        }
        return result
    }

    static func parseCommand(_ raw: String) throws -> String {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, command.utf8.count <= 1024,
              !command.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              command.hasPrefix("/") || validAtom(command, allowDot: true) else {
            throw ExtensionManagerIssue.invalidCommand
        }
        return command
    }

    static func parseArguments(_ raw: String) throws -> [String] {
        var result: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let item = line.trimmingCharacters(in: .whitespaces)
            if item.isEmpty { continue }
            guard item.utf8.count <= 1024,
                  !item.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw ExtensionManagerIssue.invalidArguments
            }
            result.append(item)
        }
        guard result.count <= 64, let encoded = try? JSONEncoder().encode(result), encoded.count <= 4096 else {
            throw ExtensionManagerIssue.invalidArguments
        }
        return result
    }

    static func parseStdio(_ command: String, arguments: String) throws -> ServerTransport {
        .process(try parseCommand(command), try parseArguments(arguments))
    }

    static func parseEndpoint(_ raw: String) throws -> ServerTransport {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, url.utf8.count <= 1024,
              !url.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !url.contains(where: { "@?#\\ ".contains($0) }) else {
            throw ExtensionManagerIssue.invalidEndpoint
        }
        let rest: String
        let local: Bool
        if url.hasPrefix("https://") {
            rest = String(url.dropFirst(8))
            local = false
        } else if url.hasPrefix("http://") {
            rest = String(url.dropFirst(7))
            local = true
        } else {
            throw ExtensionManagerIssue.invalidEndpoint
        }
        guard !rest.isEmpty, !rest.hasPrefix("/") else { throw ExtensionManagerIssue.invalidEndpoint }
        let authority = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        let host: String
        if let colon = authority.firstIndex(of: ":") {
            host = String(authority[..<colon])
            let port = String(authority[authority.index(after: colon)...])
            guard !port.isEmpty, port.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(port), (1...65535).contains(number) else {
                throw ExtensionManagerIssue.invalidEndpoint
            }
        } else {
            host = authority
        }
        guard !host.isEmpty, host.utf8.count <= 1024 else { throw ExtensionManagerIssue.invalidEndpoint }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !labels.isEmpty, labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.count <= 64 &&
                !label.hasPrefix("-") && !label.hasSuffix("-") && !label.contains("_") &&
                label.utf8.allSatisfy { byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
                }
        }) else { throw ExtensionManagerIssue.invalidEndpoint }
        if local && host != "localhost" && host != "127.0.0.1" { throw ExtensionManagerIssue.invalidEndpoint }
        return .http(url)
    }
}

extension AgentKind {
    var extensionTitle: String {
        switch self {
        case .codex: return "Codex"
        case .pi: return "Pi"
        case .opencode: return "OpenCode"
        case .agy: return "Antigravity"
        case .claude: return "Claude Code"
        case .cursor: return "Cursor"
        case .devin: return "Devin"
        case .agentastic: return "Agentastic"
        case .daimon: return "DAIMON"
        case .zsh: return "zsh"
        }
    }
}

enum ExtensionMCPMode: String, CaseIterable, Sendable {
    case stdio, http
    var title: String { rawValue }
}

struct ExtensionMCPServerDraft: Equatable, Sendable {
    var name = ""
    var mode: ExtensionMCPMode = .stdio
    var command = ""
    var arguments = ""
    var url = ""

    func validated() throws -> (name: String, transport: ServerTransport) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ExtensionRules.validMCPName(clean) else { throw ExtensionManagerIssue.invalidMCPServerName }
        switch mode {
        case .stdio:
            return (clean, try ExtensionRules.parseStdio(command, arguments: arguments))
        case .http:
            return (clean, try ExtensionRules.parseEndpoint(url))
        }
    }
}

struct ExtensionProjectScope: Equatable, Sendable {
    let id: UUID
    let title: String
    let path: String
}

enum ExtensionScope: Equatable, Sendable {
    case global
    case project(ExtensionProjectScope)

    var root: String? {
        switch self {
        case .global: return nil
        case .project(let project): return project.path
        }
    }

    var title: String {
        switch self {
        case .global: return L("Глобально", "Global")
        case .project(let project): return project.title
        }
    }

    var menuTitle: String {
        switch self {
        case .global: return L("Все проекты", "All projects")
        case .project(let project): return L("Проект · \(project.title)", "Project · \(project.title)")
        }
    }
}

struct ExtensionDevice: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable { case local, remote, station }

    static let localID = "local"
    static let localMachine = ExtensionDevice(id: localID, kind: .local, title: L("Этот Mac", "This Mac"), remote: nil)

    let id: String
    let kind: Kind
    let title: String
    let remote: RemoteTarget?

    var isSupported: Bool {
        switch kind {
        case .local: return remote?.isStation != true
        case .remote: return remote?.isStation != true
        case .station: return remote?.isStation == true && remote?.valid == true
        }
    }
}

struct ExtensionManagerCatalog: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let device: ExtensionDevice
        let projects: [ExtensionProjectScope]
    }

    let entries: [Entry]
    let defaultDeviceID: String
    let defaultScope: ExtensionScope

    init(projects: [Project], focusedProjectID: UUID?) {
        var order: [String] = [ExtensionDevice.localID]
        var devices: [String: ExtensionDevice] = [ExtensionDevice.localID: .localMachine]
        var scopes: [String: [ExtensionProjectScope]] = [ExtensionDevice.localID: []]
        var focused: (String, ExtensionScope)?

        for project in projects {
            let device: ExtensionDevice
            if project.station != nil || project.remote?.isStation == true {
                let host = project.remote?.host ?? "Станция"
                let displayHost = project.remote?.host ?? L("Станция", "Station")
                // Invalid or unpaired station projects never contribute a
                // usable station target; every project sharing the device must
                // be valid before the station is supported.
                let target: RemoteTarget? = project.validStation ? project.remote : nil
                device = ExtensionDevice(id: "station:" + host, kind: .station,
                                         title: L("\(displayHost) · станция", "\(displayHost) · station"), remote: target)
            } else if let remote = project.remote {
                device = ExtensionDevice(id: "remote:" + remote.host, kind: .remote,
                                         title: remote.host, remote: remote)
            } else {
                device = .localMachine
            }
            if let existing = devices[device.id] {
                if existing.kind == .station, device.kind == .station,
                   existing.remote == nil || device.remote == nil {
                    devices[device.id] = ExtensionDevice(id: existing.id, kind: .station,
                                                         title: existing.title, remote: nil)
                }
            } else {
                devices[device.id] = device
                scopes[device.id] = []
                order.append(device.id)
            }
            let folder = URL(fileURLWithPath: project.path).lastPathComponent
            let title = project.station != nil ? project.title : (folder.isEmpty ? project.title : folder)
            let scope = ExtensionProjectScope(id: project.id, title: title, path: project.path)
            scopes[device.id, default: []].append(scope)
            if project.id == focusedProjectID {
                focused = (device.id, .project(scope))
            }
        }

        entries = order.compactMap { id in
            guard let device = devices[id] else { return nil }
            return Entry(device: device, projects: scopes[id] ?? [])
        }
        if let focused {
            defaultDeviceID = focused.0
            defaultScope = focused.1
        } else {
            defaultDeviceID = ExtensionDevice.localID
            defaultScope = .global
        }
    }

    func entry(_ deviceID: String) -> Entry? {
        entries.first { $0.device.id == deviceID }
    }

    func scopes(for deviceID: String) -> [ExtensionScope] {
        guard let entry = entry(deviceID) else { return [.global] }
        return [.global] + entry.projects.map { .project($0) }
    }
}

struct ExtensionManagerTarget: Equatable, Sendable {
    let device: ExtensionDevice
    let scope: ExtensionScope

    var root: String? { scope.root }
    var isSupported: Bool { device.isSupported }
    var cacheKey: String { "\(device.id)|\(device.kind.rawValue)|\(scope.root ?? "")|\(device.isSupported ? "on" : "off")" }
    var summary: String {
        switch scope {
        case .global: return L("\(device.title) · Глобально", "\(device.title) · Global")
        case .project(let project): return L("\(device.title) · Проект «\(project.title)»", "\(device.title) · Project “\(project.title)”")
        }
    }

    func makeManager(
        home: URL? = nil,
        resolveStation: @Sendable (RemoteTarget) throws -> RemoteTarget = { try $0.projectToolsTarget() }
    ) throws -> ExtensionManager {
        try ExtensionManager(device: device, scope: scope, home: home, resolveStation: resolveStation)
    }

    func makeManager(library: any ExtensionLibraryProviding) throws -> ExtensionManager {
        try ExtensionManager(device: device, scope: scope, library: library)
    }
}

protocol ExtensionLibraryProviding: Sendable {
    func list(check: Bool) throws -> [ExtensionReceipt]
    func install(_ bundle: SkillBundle, agents: [AgentKind], root: String?,
                 replacing: ExtensionReceipt?) throws -> ExtensionReceipt
    func update(_ item: ExtensionReceipt) async throws -> ExtensionReceipt
    func server(_ name: String, _ transport: ServerTransport, agents: [AgentKind], root: String?,
                replacing: ExtensionReceipt?) throws -> ExtensionReceipt
    func enable(_ item: ExtensionReceipt, _ value: Bool) throws -> ExtensionReceipt
    func assign(_ item: ExtensionReceipt, to agents: [AgentKind]) throws -> ExtensionReceipt
    func remove(_ item: ExtensionReceipt) throws
}

extension ExtensionLibrary: ExtensionLibraryProviding {}

struct ExtensionManager: Sendable {
    let device: ExtensionDevice
    let scope: ExtensionScope
    private let library: any ExtensionLibraryProviding

    init(device: ExtensionDevice, scope: ExtensionScope, library: any ExtensionLibraryProviding) throws {
        let hasStationTarget = device.remote?.isStation == true
        if device.kind == .station {
            guard let remote = device.remote, hasStationTarget, remote.valid else {
                throw ExtensionManagerIssue.stationUnavailable
            }
        } else if hasStationTarget {
            throw ExtensionManagerIssue.stationUnavailable
        }
        if case .project(let project) = scope {
            guard project.path.hasPrefix("/"), !project.path.contains("\0"),
                  !project.path.unicodeScalars.contains(where: { $0.value == 10 || $0.value == 13 }) else {
                throw ExtensionManagerIssue.invalidScope
            }
        }
        self.device = device
        self.scope = scope
        self.library = library
    }

    init(device: ExtensionDevice, scope: ExtensionScope, home: URL? = nil,
         resolveStation: @Sendable (RemoteTarget) throws -> RemoteTarget = { try $0.projectToolsTarget() }) throws {
        let hasStationTarget = device.remote?.isStation == true
        let library: any ExtensionLibraryProviding
        if device.kind == .station {
            guard let remote = device.remote, hasStationTarget else {
                throw ExtensionManagerIssue.stationUnavailable
            }
            // Station verification may perform network I/O and pins the
            // authorized host. Callers must invoke this off the UI actor.
            let target = try ExtensionLibrary.resolvedRemote(remote, resolveStation: resolveStation)
            library = ExtensionLibrary(remote: target, home: nil)
        } else {
            guard !hasStationTarget else {
                throw ExtensionManagerIssue.stationUnavailable
            }
            switch device.kind {
            case .local:
                library = ExtensionLibrary(remote: nil, home: home)
            case .remote:
                guard let remote = device.remote, !remote.isStation else {
                    throw ExtensionManagerIssue.stationUnavailable
                }
                library = ExtensionLibrary(remote: remote, home: nil)
            case .station:
                throw ExtensionManagerIssue.stationUnavailable
            }
        }
        try self.init(device: device, scope: scope, library: library)
    }

    private func matchesScope(_ item: ExtensionReceipt) -> Bool {
        if item.root == scope.root { return true }
        guard device.kind == .local, let path = scope.root, let root = item.root else { return false }
        return URL(fileURLWithPath:path).resolvingSymlinksInPath().path ==
            URL(fileURLWithPath:root).resolvingSymlinksInPath().path
    }

    private func ensureInScope(_ item: ExtensionReceipt) throws {
        guard matchesScope(item), !item.isExternal else { throw ExtensionManagerIssue.invalidScope }
    }

    func list(check: Bool = true) throws -> [ExtensionReceipt] {
        try library.list(check: check).filter(matchesScope)
    }

    func addSkill(_ bundle: SkillBundle, agents: [AgentKind]) throws -> ExtensionReceipt {
        guard ExtensionRules.validSkillName(bundle.name) else { throw ExtensionManagerIssue.invalidName }
        let selected = try ExtensionRules.validatedAgents(agents)
        return try library.install(bundle, agents: selected, root: scope.root, replacing: nil)
    }

    func updateSkill(_ item: ExtensionReceipt) async throws -> ExtensionReceipt {
        try ensureInScope(item)
        guard item.kind == "skill", item.source != nil else {
            throw ExtensionManagerIssue.updateUnavailable
        }
        return try await library.update(item)
    }

    func addServer(name: String, transport: ServerTransport, agents: [AgentKind]) throws -> ExtensionReceipt {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ExtensionRules.validMCPName(clean) else { throw ExtensionManagerIssue.invalidMCPServerName }
        let selected = try ExtensionRules.validatedAgents(agents)
        return try library.server(clean, transport, agents: selected, root: scope.root, replacing: nil)
    }

    func setEnabled(_ item: ExtensionReceipt, _ value: Bool) throws -> ExtensionReceipt {
        try ensureInScope(item)
        return try library.enable(item, value)
    }

    func assign(_ item: ExtensionReceipt, agents: [AgentKind]) throws -> ExtensionReceipt {
        try ensureInScope(item)
        let selected = try ExtensionRules.validatedAgents(agents)
        return try library.assign(item, to: selected)
    }

    func remove(_ item: ExtensionReceipt) throws {
        try ensureInScope(item)
        try library.remove(item)
    }
}

enum ExtensionManagerText {
    static func kindTitle(_ kind: String) -> String {
        kind == "skill" ? L("Навык", "Skill") : L("MCP-сервер", "MCP server")
    }

    static func count(_ number: Int) -> String {
        let lastTwo = number % 100
        let last = number % 10
        let word: String
        if (11...14).contains(lastTwo) {
            word = "расширений"
        } else if last == 1 {
            word = "расширение"
        } else if (2...4).contains(last) {
            word = "расширения"
        } else {
            word = "расширений"
        }
        return L("\(number) \(word)", "\(number) \(number == 1 ? "extension" : "extensions")")
    }

    static func deleteTitle(_ item: ExtensionReceipt) -> String {
        let kind = item.kind == "skill" ? "навык" : "MCP-сервер"
        let englishKind = item.kind == "skill" ? "skill" : "MCP server"
        return L("Удалить \(kind) «\(item.name)»?", "Delete \(englishKind) “\(item.name)”?")
    }

    static func deleteExplanation(_ item: ExtensionReceipt, target: String) -> String {
        let kind = item.kind == "skill" ? "Навык" : "MCP-сервер"
        let englishKind = item.kind == "skill" ? "Skill" : "MCP server"
        return L("\(kind) «\(item.name)»: NEKYIA удалит только управляемые файлы и записи для выбранных агентов в области «\(target)». Файлы, изменённые вручную, не будут удалены: при конфликте операция остановится.",
                 "\(englishKind) “\(item.name)”: NEKYIA will delete only managed files and entries for the selected agents in “\(target)”. Files changed by hand will not be deleted: if there is a conflict, the operation stops.")
    }
}
