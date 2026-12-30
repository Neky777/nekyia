import AppKit
import Darwin

/// Only Connect may authenticate. A normal OpenSSH.process remains a strict
/// batch client, even if the private master disappears during process launch.
enum ServerLogin {
    private static let lock = NSLock()
    private static var pending = [String:String]()
    private static var active = [String:String]()

    static func configure(_ task: Process, host: String) {
        // A multiplexed -L listener would outlive LoopbackTunnel's process.
        guard var args = task.arguments, args.suffix(2) == ["--",host],
              !args.contains("-N"), !args.contains("-F"),
              let i = args.firstIndex(of:"-oControlPath=none"),
              let dir = lock.withLock({ active[host] }), socket(in:dir) != nil else { return }
        // %C also binds the resolved host, port, SSH user and jump host.
        args.replaceSubrange(i...i,with:["-oControlPath=\(dir)/%C","-oControlMaster=no","-oControlPersist=no"])
        task.arguments = args
    }

    static func disconnect(host: String) {
        let dir = lock.withLock {
            pending[host] = nil
            return active.removeValue(forKey:host)
        }
        if let dir { retire(dir) }
    }

    static func connect(host: String) throws -> String {
        guard RemoteTarget.accepts(host) else {
            throw SSHIssue(L("Укажи SSH-псевдоним или user@host.", "Enter an SSH alias or user@host."))
        }
        guard let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("nekyia-askpass"),
              FileManager.default.isExecutableFile(atPath:helper.path) else {
            throw SSHIssue(L("В сборке нет помощника входа SSH. Переустанови NEKYIA.", "Missing SSH login helper. Reinstall NEKYIA."))
        }
        // Leave room for OpenSSH's temporary socket suffix under sun_path.
        var template = Array("/private/tmp/nky-XXXXXXXXXXXX".utf8CString)
        guard mkdtemp(&template) != nil else { throw localError }
        let dir = String(cString:template)
        lock.withLock { pending[host] = dir }
        do {
            guard mkdir(dir + "/ask",0o700) == 0 else { throw localError }
            let cpu = try login(host,dir:dir,helper:helper.path)
            guard socket(in:dir) != nil else { throw localError }
            let old: String? = try lock.withLock {
                guard pending[host] == dir, !Task.isCancelled else { throw cancelled }
                pending[host] = nil
                return active.updateValue(dir,forKey:host)
            }
            if let old { retire(old) }
            // ControlPersist bounds idle time. Bound reuse even for a busy master.
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now() + 3600) {
                lock.withLock {
                    guard active[host] == dir else { return }
                    active[host] = nil
                    retire(dir)
                }
            }
            return cpu
        } catch {
            lock.withLock { if pending[host] == dir { pending[host] = nil } }
            retire(dir)
            throw error
        }
    }

    static func arguments(host: String, dir: String) -> [String] {
        // Keyboard-interactive challenges are server-supplied text and could
        // impersonate a local private-key passphrase or fingerprint prompt.
        ["-T","-oBatchMode=no","-oStrictHostKeyChecking=ask","-oFingerprintHash=sha256",
         "-oVerifyHostKeyDNS=no","-oUpdateHostKeys=no","-oUseKeychain=no","-oAddKeysToAgent=no",
         "-oKbdInteractiveAuthentication=no","-oNumberOfPasswordPrompts=2",
         "-oControlMaster=yes","-oControlPersist=600","-oControlPath=\(dir)/%C",
         "-oConnectTimeout=12","-oConnectionAttempts=1","-oServerAliveInterval=15","-oServerAliveCountMax=2",
         "-oClearAllForwardings=yes","-oForwardAgent=no","-oForwardX11=no","-oPermitLocalCommand=no",
         "-oRemoteCommand=none","-oLogLevel=INFO","--",host,#"echo NKY "$(uname -sm)""#]
    }

    private static func login(_ host: String, dir: String, helper: String) throws -> String {
        let task = Process(), output = Pipe(), errors = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/ssh")
        task.arguments = arguments(host:host,dir:dir)
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS"] = helper
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["SSH_ASKPASS_PROMPT"] = nil
        env["NEKYIA_LOGIN_DIR"] = dir
        env["NEKYIA_LOGIN_HOST"] = host
        env["NEKYIA_LOGIN_LANG"] = L("ru","en")
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = errors
        defer {
            rmdir(dir + "/ask")
            if task.isRunning { task.terminate() } // Only our unpublished probe.
        }
        for pipe in [output,errors] {
            guard fcntl(pipe.fileHandleForReading.fileDescriptor,F_SETFL,O_NONBLOCK) == 0 else { throw localError }
        }
        guard !Task.isCancelled, lock.withLock({ pending[host] == dir }) else { throw cancelled }
        do { try task.run() } catch { throw localError }
        let deadline = DispatchTime.now() + 180
        var stdout = Data(), stderr = Data(), showedCheck = false
        while true {
            let running = task.isRunning
            guard !Task.isCancelled, lock.withLock({ pending[host] == dir }),
                  !exists(dir + "/cancel") else { throw cancelled }
            guard DispatchTime.now() < deadline, !exists(dir + "/timeout") else { throw timeout }
            if exists(dir + "/unsupported") {
                throw SSHIssue(L("Неизвестный запрос SSH. Проверь ключ хоста и настрой вход по ключу или паролю.",
                                 "Unrecognized SSH prompt. Verify the host key and configure key or password authentication."))
            }
            try drain(output,into:&stdout)
            let previous = stderr.count
            try drain(errors,into:&stderr)
            if !running { break }
            if !showedCheck, previous != stderr.count, let url = checkURL(stderr) {
                showedCheck = true
                DispatchQueue.main.async { presentCheck(url,host:host,dir:dir) }
            }
            usleep(50_000)
        }
        guard task.terminationStatus == 0 else { throw failure(stderr) }
        return try architecture(stdout)
    }

    // A ControlPersist child may retain a pipe after the probe exits. Never
    // wait for EOF or allow banners and startup files to fill memory.
    private static func drain(_ pipe: Pipe, into data: inout Data) throws {
        var bytes = [UInt8](repeating:0,count:4096)
        while true {
            let n = read(pipe.fileHandleForReading.fileDescriptor,&bytes,bytes.count)
            if n < 0 && errno == EINTR { continue }
            if n == 0 || (n < 0 && errno == EAGAIN) { return }
            guard n > 0, data.count + n <= 65536 else { throw localError }
            data.append(contentsOf:bytes.prefix(n))
        }
    }

    static func architecture(_ output: Data) throws -> String {
        let line = String(decoding:output,as:UTF8.self).split(whereSeparator:\.isNewline).last
        switch line {
        case "NKY Linux x86_64": return "x86_64"
        case "NKY Linux aarch64": return "aarch64"
        default: throw SSHIssue(L("Проверь uname -sm. Нужен Linux ARM64 или x86-64.", "Check uname -sm. Linux ARM64 or x86-64 is required."))
        }
    }

    static func checkURL(_ banner: Data) -> String? {
        // Require a complete token, including its trailing delimiter. Never
        // render arbitrary SSH output or send a banner directly to a browser.
        let text = String(decoding:banner,as:UTF8.self)
        guard let range = text.range(of:#"(?<!\S)https://login\.tailscale\.com/a/[A-Za-z0-9_-]{1,128}(?=\s)"#,
                                     options:.regularExpression) else { return nil }
        return String(text[range])
    }

    @MainActor private static func presentCheck(_ url: String, host: String, dir: String) {
        guard lock.withLock({ pending[host] == dir }) else { return }
        let alert = NSAlert()
        alert.messageText = "Tailscale SSH · " + host
        alert.informativeText = L("Подтверди вход в браузере по этой ссылке.", "Verify this login in your browser at this address.")
        let link = NSTextField(wrappingLabelWithString:url)
        if let destination = URL(string:url) {
            link.allowsEditingTextAttributes = true
            link.attributedStringValue = NSAttributedString(string:url,attributes:[.link:destination,.font:NSFont.systemFont(ofSize:13)])
        }
        link.isSelectable = true
        link.frame.size = NSSize(width:390,height:70)
        alert.accessoryView = link
        alert.addButton(withTitle:L("Отмена","Cancel"))
        let timer = Timer(timeInterval:0.25,repeats:true) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow === alert.window, lock.withLock({ pending[host] != dir }) { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(timer,forMode:.modalPanel)
        defer { timer.invalidate() }
        if alert.runModal() == .alertFirstButtonReturn {
            lock.withLock { if pending[host] == dir { pending[host] = nil } }
        }
    }

    private static func exists(_ path: String) -> Bool { access(path,F_OK) == 0 }

    private static func socket(in dir: String) -> String? {
        var st = stat()
        guard lstat(dir,&st) == 0, st.st_uid == geteuid(), st.st_mode & S_IFMT == S_IFDIR,
              st.st_mode & 0o077 == 0, let files = try? FileManager.default.contentsOfDirectory(atPath:dir),
              let name = files.first(where:{ $0.count == 40 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        let path = dir + "/" + name
        guard lstat(path,&st) == 0, st.st_uid == geteuid(), st.st_mode & S_IFMT == S_IFSOCK else { return nil }
        return path
    }

    // -O stop unlinks the listener and lets existing channels drain. Never
    // send -O exit, signal the master or consult another profile on teardown.
    private static func retire(_ dir: String) {
        DispatchQueue.global(qos:.utility).async {
            if let path = socket(in:dir) {
                let stop = Process()
                stop.executableURL = URL(fileURLWithPath:"/usr/bin/ssh")
                stop.arguments = ["-F","/dev/null","-S",path,"-O","stop","--","localhost"]
                stop.standardInput = FileHandle.nullDevice
                stop.standardOutput = FileHandle.nullDevice
                stop.standardError = FileHandle.nullDevice
                if (try? stop.run()) != nil {
                    for _ in 0..<40 where stop.isRunning { usleep(50_000) }
                    if stop.isRunning { stop.terminate() }
                }
                // On a failed control request, revoke the private pathname.
                // Already connected clients keep their file descriptors.
                if socket(in:dir) == path { unlink(path) }
            }
            for name in ["ask","cancel","timeout","unsupported"] { rmdir(dir + "/" + name) }
            rmdir(dir)
        }
    }

    private static var localError: SSHIssue {
        SSHIssue(L("Не удалось создать частное подключение SSH. Проверь OpenSSH и доступ к временной папке.", "Couldn't start a private SSH connection. Check OpenSSH and temporary folder access."))
    }
    private static var cancelled: SSHIssue { SSHIssue(L("Вход по SSH отменён.", "SSH login cancelled.")) }
    private static var timeout: SSHIssue { SSHIssue(L("Время входа истекло. Проверь сеть и повтори подключение.", "Login timed out. Check the network and reconnect.")) }

    static func failure(_ output: Data) -> SSHIssue {
        let text = String(decoding:output,as:UTF8.self).lowercased()
        if text.contains("identification has changed") || text.contains("offending ") || text.contains("revoked host key") {
            return SSHIssue(L("Ключ SSH изменился или отозван. Сверь отпечаток с администратором перед повторным входом.", "SSH host key changed or was revoked. Verify the fingerprint with the administrator before reconnecting."))
        }
        if text.contains("host key verification failed") {
            return SSHIssue(L("Ключ SSH не подтверждён. Проверь отпечаток и known_hosts.", "SSH host key not verified. Check the fingerprint and known_hosts."))
        }
        if text.contains("permission denied") || text.contains("authentication failed") {
            return SSHIssue(L("SSH отказал во входе. Проверь имя пользователя, ключ или пароль.", "SSH login denied. Check the username, key or password."))
        }
        if text.contains("timed out") { return timeout }
        return SSHIssue(L("Нет подключения по SSH. Проверь имя хоста, порт, доступ к сети и Tailscale.", "SSH connection failed. Check the hostname, port, network and Tailscale access."))
    }
}
