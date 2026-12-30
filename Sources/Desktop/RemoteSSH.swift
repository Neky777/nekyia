import Foundation
import CryptoKit
import Darwin

struct RemoteTarget: Codable, Equatable, Sendable {
    let host: String
    let architecture: String
    let agents: [AgentKind]
    var isStation: Bool { architecture == "station" }
    var valid: Bool {
        Self.accepts(host) && agents.allSatisfy(\.supportsRemote) && (isStation ? agents.isEmpty : ["aarch64","x86_64"].contains(architecture) && agents.contains(.zsh))
    }
    static func accepts(_ host: String) -> Bool {
        let parts = host.split(separator:"@", omittingEmptySubsequences:false)
        return parts.count <= 2 && host.utf8.count <= 254 && parts.allSatisfy { piece in
            !piece.isEmpty && piece.first != "-" && piece.first != "." && piece.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0))
            }
        }
    }
}

struct SSHIssue: LocalizedError {
    let message: String
    init(_ message: String = L("Нет ответа по SSH. Проверь адрес и войди снова через Настройки → Серверы.", "No response over SSH. Check the address and reconnect in Settings → Servers.")) { self.message = message }
    var errorDescription: String? { message }
}

// No local shell. User input (project names, CLI selection and filenames)
// travels inside a length-prefixed request, never in the remote shell command.
enum OpenSSH {
    static func process(_ host: String, forward: String? = nil, binaryUpload: Bool = false) throws -> Process {
        guard RemoteTarget.accepts(host) else { throw SSHIssue(L("Нужен SSH-псевдоним или адрес user@host.", "An SSH alias or user@host address is required.")) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/ssh")
        var args = ["-T","-oBatchMode=yes","-oStrictHostKeyChecking=yes","-oConnectTimeout=8",
                    "-oForwardAgent=no","-oControlPath=none","-oServerAliveInterval=15",
                    "-oServerAliveCountMax=2","-oPermitLocalCommand=no","-oRequestTTY=no",
                    "-oForwardX11=no","-oUpdateHostKeys=no","-oRemoteCommand=none"]
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--check-remote" {
            args += ["-F", CommandLine.arguments[2]]
        }
        if let forward { args += ["-N","-oExitOnForwardFailure=yes","-L",forward] }
        else {
            args.append("-oClearAllForwardings=yes")
            if binaryUpload { args.append("-C") }
        }
        task.arguments = args + ["--",host]
        ServerLogin.configure(task,host:host)
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        return task
    }

    static func stream(_ host: String, _ command: String, binaryUpload: Bool = false) throws -> FileHandle {
        let task = try process(host,binaryUpload:binaryUpload)
        task.arguments?.append(command)
        return try stream(task)
    }

    static func stream(_ task: Process) throws -> FileHandle {
        var fds = [Int32](repeating:-1,count:2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw SSHIssue() }
        let socket = FileHandle(fileDescriptor:fds[0],closeOnDealloc:true)
        let child = FileHandle(fileDescriptor:fds[1],closeOnDealloc:true)
        for fd in fds { _ = fcntl(fd,F_SETFD,FD_CLOEXEC) }
        var on: Int32 = 1
        setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        var wait = timeval(tv_sec:30,tv_usec:0)
        setsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        task.standardInput = child
        task.standardOutput = child
        try task.run()
        try child.close()
        return socket
    }

    static func read(_ handle: FileHandle, _ count: Int, timeout: Int32 = 25000) throws -> Data {
        var data = Data(count:count)
        try data.withUnsafeMutableBytes { buf in
            var offset = 0
            while offset < count {
                var fd = pollfd(fd:handle.fileDescriptor,events:Int16(POLLIN),revents:0)
                let result = poll(&fd,1,timeout)
                if result < 0 && errno == EINTR { continue }
                guard result > 0 else { throw SSHIssue() }
                let n = recv(handle.fileDescriptor,buf.baseAddress!.advanced(by:offset),count-offset,0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw SSHIssue() }
                offset += n
            }
        }
        return data
    }
    static func line(_ stream: FileHandle, prefix: String, deadline: TimeInterval = 30) throws -> Data {
        var line = Data()
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<16384 {
            let remaining = deadline - (ProcessInfo.processInfo.systemUptime - start)
            guard remaining > 0 else { break }
            let byte = try read(stream,1,timeout:max(1,Int32(min(remaining,deadline > 30 ? deadline : 25)*1000)))[0]
            if byte == 10 {
                if line.starts(with:prefix.utf8) { return Data(line.dropFirst(prefix.utf8.count)) }
                line.removeAll(keepingCapacity:true)
            } else { line.append(byte) }
        }
        throw SSHIssue()
    }
    // ssh can accept the entire payload into local buffers before most of it
    // reaches the server. Allow 16 KiB/s for that tail, with a hard upper bound.
    static func uploadDeadline(bytes: Int) -> TimeInterval {
        min(240, 30 + ceil(Double(max(0,bytes)) / 16_384))
    }

    static func run(_ host: String, _ command: String, input: Data? = nil) throws -> String {
        let handle = try stream(host,command,binaryUpload:input != nil)
        defer { shutdown(handle.fileDescriptor,SHUT_RDWR) }
        if let input { try handle.write(contentsOf:input) }
        shutdown(handle.fileDescriptor,SHUT_WR)
        return String(decoding:try line(handle,prefix:"NKY ",deadline:uploadDeadline(bytes:input?.count ?? 0)),as:UTF8.self)
    }
}

struct RemoteSSH: Sendable {
    let target: RemoteTarget
    private let setup: String
    private let check: String
    private let files: [(String,Data,String)]
    init(_ target: RemoteTarget) throws {
        guard !target.isStation else { throw SSHIssue(L("Для этого проекта используй существующий терминал Server AI.", "Use the existing Server AI terminal for this project.")) }
        guard target.valid, let root = Bundle.main.resourceURL else { throw SSHIssue(L("Неизвестная платформа.", "Unknown platform.")) }
        self.target = target
        let folder = root.appendingPathComponent("Linux").appendingPathComponent(target.architecture)
        func digest(_ bytes: Data) -> String { SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() }
        files = try ["nekyia-session","nekyia-team","nekyia-pi.ts"].map { name in
            let url = (name.hasSuffix(".ts") ? root : folder).appendingPathComponent(name)
            guard let data = try? Data(contentsOf:url), !data.isEmpty else { throw SSHIssue(L("В этой сборке отсутствуют компоненты Linux.", "This build is missing the Linux components.")) }
            return (name,data,digest(data))
        }
        let tag = digest(Data(files.map { $0.2 }.joined().utf8))
        // Only constants and locally derived hex digits enter shell syntax.
        setup = """
        set -eu
        umask 077
        cd "$HOME"
        for d in .nekyia-preview b-\(tag); do
          [ ! -L "$d" ]
          mkdir -p "$d"
          # A setgid home passes the group ID bit to its subdirectories.
          # Both modes require owner-only access, as in the Linux helper.
          case "$(stat -c '%u-%a' "$d")" in
            "$(id -u)-700"|"$(id -u)-2700") ;;
            *) exit 1 ;;
          esac
          cd "$d"
        done
        verify() {
          [ ! -L "$1" ] && [ -f "$1" ] && [ "$(stat -c %s "$1")" = "$2" ] &&
          [ "$(sha256sum "$1" | cut -d ' ' -f1)" = "$3" ]
        }

        """
        check = files.map { "verify \($0.0) \($0.1.count) \($0.2)" }.joined(separator:" && ")
    }
    private func install() throws {
        if try OpenSSH.run(target.host,setup+"if \(check); then echo NKY OK; else echo NKY MISSING; fi") == "OK" { return }
        for (name,bytes,sha) in files {
            let script = setup + """
            if ! verify \(name) \(bytes.count) \(sha); then
              tmp=$(mktemp .upload-XXXXXXXX)
              trap 'rm -f "$tmp"' EXIT
              cat > "$tmp"
              verify "$tmp" \(bytes.count) \(sha) || exit 1
              chmod 700 "$tmp"
              ln "$tmp" \(name) 2>/dev/null || verify \(name) \(bytes.count) \(sha) || exit 1
            else
              # A concurrent installation already verified this file. Drain stdin
              # so the sender can finish writing before it reads the acknowledgement.
              cat >/dev/null
            fi
            echo NKY OK
            """
            guard try OpenSSH.run(target.host,script,input:bytes) == "OK" else { throw SSHIssue(L("Не удалось проверить компоненты Linux.", "Couldn't verify the Linux components.")) }
        }
    }
    static func architecture(_ host: String) throws -> String {
        let platform = try OpenSSH.run(host,#"echo NKY "$(uname -sm)""#)
        guard ["Linux x86_64","Linux aarch64"].contains(platform) else { throw SSHIssue(L("Поддерживаются Linux ARM64 и x86-64.", "Linux ARM64 and x86-64 are supported.")) }
        return String(platform.dropFirst(6))
    }
    static func probe(host: String, path: String) throws -> (RemoteTarget,String) {
        guard path.hasPrefix("/"), !path.unicodeScalars.contains(where:{ $0.properties.generalCategory == .control }) else { throw SSHIssue(L("Укажи полный путь к папке Linux.", "Enter the full path to the Linux folder.")) }
        let cpu = try architecture(host)
        let ssh = try RemoteSSH(RemoteTarget(host:host,architecture:cpu,agents:[.zsh]))
        try ssh.install()
        let (reply,_) = try ssh.call("probe",["path":path])
        guard reply["version"] as? Int == 1, let list = reply["agents"] as? [String],
              let dir = reply["path"] as? String, dir.hasPrefix("/"), dir.rangeOfCharacter(from:.controlCharacters) == nil else { throw SSHIssue() }
        let target = RemoteTarget(host:host,architecture:cpu,agents:list.compactMap(AgentKind.init))
        guard target.valid else { throw SSHIssue(L("Не удалось определить оболочку на сервере.", "Couldn't detect the shell on the server.")) }
        return (target,dir)
    }
    func call(_ action: String, _ fields: [String:Any], upload: URL? = nil, initial: Data = Data()) throws -> ([String:Any],FileHandle) {
        var spec = fields
        spec["version"] = 1
        spec["action"] = action
        let data = try JSONSerialization.data(withJSONObject:spec)
        guard data.count <= (["library","project_channel"].contains(action) ? 160 * 1024 : 32768) else { throw SSHIssue(L("Слишком длинный запрос.", "Request is too long.")) }
        let command = setup + "if \(check); then exec ./nekyia-session --bridge; else echo 'NKY1 {\"missing\":true}'; fi"
        for attempt in 0...1 {
            let handle = try OpenSSH.stream(target.host,command)
            var size = UInt32(data.count).bigEndian
            try handle.write(contentsOf:withUnsafeBytes(of:&size) { Data($0) } + data + initial)
            if let upload {
                let file = try FileHandle(forReadingFrom:upload)
                defer { try? file.close() }
                while let piece = try file.read(upToCount:65536), !piece.isEmpty { try handle.write(contentsOf:piece) }
                shutdown(handle.fileDescriptor,SHUT_WR)
            }
            // Allow the server to report a verified repository even when its checkout times out.
            let deadline: TimeInterval = action == "create_github_project" ? 190 : action == "clone_project" ? 140 : 30
            let line = try OpenSSH.line(handle,prefix:"NKY1 ",deadline:deadline)
            guard let reply = try JSONSerialization.jsonObject(with:line) as? [String:Any] else { throw SSHIssue() }
            if reply["missing"] != nil && attempt == 0 { try install(); continue }
            guard reply["error"] == nil, reply["missing"] == nil else {
                throw SSHIssue(action == "probe" || action == "folders"
                    ? L("Папка Linux недоступна. Проверь путь и права на чтение.", "The Linux folder is unavailable. Check the path and read permissions.")
                    : L("Сервер не принял запрос. Проверь путь, доступ и установку CLI.", "The server rejected the request. Check the path, access, and CLI installation."))
            }
            return (reply,handle)
        }
        throw SSHIssue()
    }
    static func launchSpec(_ project: Project, _ session: Session, picker: Bool) throws -> [String:Any] {
        guard session.kind.supportsRemote else { throw SSHIssue() }
        var spec: [String:Any] = ["id":session.id.uuidString,"project":project.id.uuidString,
                                  "path":project.path,"agent":session.kind.rawValue]
        spec["agentAccess"] = AgentAccess.current.rawValue
        if isPrism && session.kind != .zsh { spec["guide"] = AgentGuide.read() }
        if session.kind.supportsStandby || project.teamLeaderID == session.id {
            spec["live"] = 1
            if isPrism { spec["prism"] = true }
        }
        if picker { spec["thread"] = "select" } else if let marker = session.codexMarker { spec["thread"] = marker }
        if let team = project.team, team.leader == session.id {
            guard team.valid(in:project.sessions), team.profiles.allSatisfy(\.supportsRemote) else { throw SSHIssue() }
            spec["profiles"] = team.profiles.map(\.rawValue)
            spec["roster"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(team.roster))
            spec["isolated"] = team.isolated
            spec["mode"] = team.mode.rawValue
            if team.github { spec["github"] = true }
        }
        return spec
    }
    func open(_ project: Project, _ session: Session, size: TerminalSize, picker: Bool) throws -> (FileHandle,Bool) {
        let (reply,stream) = try call("open",Self.launchSpec(project,session,picker:picker),initial:Data([0x41] + size.bytes))
        guard let restored = reply["attached"] as? Bool else { throw SSHIssue() }
        return (stream,restored)
    }
    func stop(_ id: UUID, handingOff project: UUID? = nil) throws {
        var fields = ["id":id.uuidString]
        if let project { fields["project"] = project.uuidString }
        let (reply,_) = try call(project == nil ? "stop" : "handoff",fields)
        if reply["busy"] as? Bool == true {
            throw SSHIssue(L("Не удалось передать задания на Linux. Дождись завершения исполнителей из прежней версии.", "Couldn't hand off tasks on Linux. Wait for workers from the previous version to finish."))
        }
        guard reply["stopped"] as? Bool == true else { throw SSHIssue() }
    }
}
