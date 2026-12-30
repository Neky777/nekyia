import AppKit
import LabTerm

/// Fixed recipes only. No project, prompt or password becomes part of a command.
enum AgentInstaller {
    case install, login

    static func installer(_ kind: AgentKind) -> String? {
        switch kind {
        case .codex: return #"npm install --global --prefix "$HOME/.local" @openai/codex"#
        case .pi: return download("https://pi.dev/install.sh", shell:"sh")
        case .opencode: return download("https://opencode.ai/v2/install")
        case .agy: return download("https://antigravity.google/cli/install.sh")
        case .claude: return download("https://claude.ai/install.sh")
        case .cursor: return download("https://cursor.com/install")
        case .devin: return download("https://cli.devin.ai/install.sh")
        case .agentastic: return download("https://releases.agentastic.ai/agent/install.sh", shell:"sh")
        case .daimon,.zsh: return nil
        }
    }

    private static func download(_ url:String, shell:String = "bash") -> String {
        // Do not execute a partial transfer. Keep the interactive terminal for installer prompts.
        #"script=$(mktemp) || exit 1; trap 'rm -f "$script"' EXIT; curl --proto '=https' --proto-redir '=https' -fsSL \#(url) -o "$script" && \#(shell) "$script""#
    }

    static func loginArgs(_ kind:AgentKind, remote:Bool) -> [String]? {
        switch kind {
        case .zsh: return nil
        case .pi: return [] // Pi has an interactive /login picker.
        case .opencode, .claude, .devin: return ["auth","login"]
        case .agentastic: return remote ? ["login","--no-browser"] : ["login"]
        case .codex: return remote ? ["login","--device-auth"] : ["login"]
        case .cursor, .agy: return ["login"]
        case .daimon: return remote ? nil : ["login"]
        }
    }

    func launch(_ kind:AgentKind, runtime: AgentRuntime, server:String?) throws -> Launch {
        let remote = server != nil
        guard !remote || kind.supportsRemote else { throw SSHIssue() }
        let command: String
        switch self {
        case .install:
            guard let recipe = Self.installer(kind) else { throw SSHIssue() }
            if !remote { return Launch(executable:"/bin/bash", arguments:["-c",recipe]) }
            command = recipe
        case .login:
            guard let args = Self.loginArgs(kind,remote:remote) else { throw SSHIssue() }
            if !remote {
                guard let path = runtime.binary(kind) else {
                    throw SSHIssue(L("CLI не найден. Обнови список.", "CLI not found. Refresh the list."))
                }
                return Launch(executable:path,arguments:args)
            }
            if kind == .cursor {
                // Match Linux project discovery. A bare exec via PATH can log
                // the user into a different CLI when agent-host is reassigned.
                command = #"""
                IFS=: read -r -a dirs <<< "$PATH"
                for cli in cursor-agent agent; do
                  for dir in "${dirs[@]}"; do
                    [[ "$dir" = /* ]] || continue
                    bin="$dir/$cli"
                    [[ -f "$bin" && -x "$bin" ]] || continue
                    target=$(command -p readlink -f -- "$bin") || continue
                    case "$target" in */.grok/*|*/grok|*/gork) continue ;; esac
                    [[ "$cli" = cursor-agent || "$target/" = */cursor-agent/* ]] || continue
                    exec "$bin" login
                  done
                done
                echo "Cursor CLI not found. Refresh the agent list." >&2
                exit 127
                """#
            } else {
                command = (["exec", kind.rawValue] + args).joined(separator:" ")
            }
        }
        guard let server else { throw SSHIssue() }
        // An ephemeral interactive SSH command, separate from the framed project transport.
        // Keep the verified server identity and the existing, scoped login connection.
        let ssh = try OpenSSH.process(server)
        guard var argv = ssh.arguments, let executable = ssh.executableURL,
              let tty = argv.firstIndex(of:"-T"), let noTTY = argv.firstIndex(of:"-oRequestTTY=no")
        else { throw SSHIssue() }
        argv[tty] = "-tt"
        argv.remove(at:noTTY)
        let path = #"export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/.opencode/bin:$HOME/.agentastic/bin:$HOME/.antigravity/bin:$HOME/.npm-global/bin:$PATH:/usr/local/bin:/usr/bin:/bin""#
        let nvm = #"for bin in "$HOME"/.nvm/versions/node/*/bin; do if [ -d "$bin" ]; then PATH="$bin:$PATH"; fi; done"#
        let script = "cd ~ || exit 1\n" + nvm + "\n" + path + "\n" + command
        argv.append("bash -c '" + script.replacingOccurrences(of:"'",with:"'\\''") + "'")
        return Launch(executable:executable.path,arguments:argv)
    }
}

/// This PTY is never added to project history, screen sharing or agent tools.
final class AgentInstallerPanel: NSPanel, LocalProcessTerminalViewDelegate {
    private let term = LocalProcessTerminalView(frame:NSRect(x:16,y:55,width:724,height:408))
    private let state = NSTextField(labelWithString:"")
    private let done = NSButton(title:L("Закрыть","Close"),target:nil,action:nil)
    let followUp = NSButton(title:"",target:nil,action:nil)
    private var active = false
    private var installed = false
    var verifyInstallation: (() async throws -> Bool)?
    private var verification: Task<Void,Never>?

    init(title:String, hint:String) {
        super.init(contentRect:NSRect(x:0,y:0,width:756,height:525),styleMask:[.titled],backing:.buffered,defer:false)
        self.title = title
        isReleasedWhenClosed = false
        let heading = NSTextField(labelWithString:title)
        heading.font = .systemFont(ofSize:13,weight:.semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.toolTip = title
        heading.frame = NSRect(x:16,y:494,width:724,height:18)
        let label = NSTextField(labelWithString:hint)
        label.font = .systemFont(ofSize:12)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x:16,y:471,width:724,height:18)
        state.setAccessibilityIdentifier("agent-setup-status")
        state.frame = NSRect(x:16,y:16,width:574,height:22)
        done.frame = NSRect(x:600,y:10,width:144,height:32)
        followUp.frame = NSRect(x:454,y:10,width:144,height:32)
        followUp.target = self
        followUp.action = #selector(nextStep)
        followUp.setAccessibilityIdentifier("agent-setup-next")
        followUp.isHidden = true
        done.target = self
        done.action = #selector(finish)
        term.processDelegate = self
        term.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        for view in [heading,label,term,state,followUp,done] as [NSView] { contentView?.addSubview(view) }
    }
    func run(_ launch:Launch, runtime:AgentRuntime) {
        active = true
        state.stringValue = verifyInstallation == nil ? L("Ожидаю входа…","Waiting for sign-in…") : L("Идёт установка…","Installing…")
        done.title = L("Остановить","Stop")
        makeFirstResponder(term)
        let keep = ["HOME","USER","LOGNAME","SHELL","LANG","LC_ALL","LC_CTYPE","TMPDIR","PATH","TERM","COLORTERM","TERM_PROGRAM","SSH_AUTH_SOCK","XDG_CONFIG_HOME","XDG_DATA_HOME","AGENTASTIC_HOME","CODEX_HOME","CLAUDE_CONFIG_DIR","PI_CODING_AGENT_DIR"]
        let env = runtime.environment.filter { keep.contains($0.key) }.map { $0.key+"="+$0.value }
        term.startProcess(executable:launch.executable,args:launch.arguments,environment:env,currentDirectory:runtime.environment["HOME"])
    }
    @objc private func finish() {
        end(.cancel)
    }
    private func end(_ response:NSApplication.ModalResponse) {
        verification?.cancel()
        verifyInstallation = nil
        followUp.isHidden = true
        if active {
            active = false
            term.terminate()
        }
        sheetParent?.endSheet(self,returnCode:response)
    }
    @objc private func nextStep() {
        guard !active, !followUp.isHidden, verifyInstallation != nil else { return }
        if installed { end(.OK) }
        else { checkInstallation() }
    }
    override func cancelOperation(_ sender:Any?) { if !active { finish() } }
    func sizeChanged(source:LocalProcessTerminalView,newCols:Int,newRows:Int) {}
    func setTerminalTitle(source:LocalProcessTerminalView,title:String) {}
    func hostCurrentDirectoryUpdate(source:TerminalView,directory:String?) {}
    func processTerminated(source:TerminalView,exitCode:Int32?) {
        guard active else { return }
        active = false
        done.title = L("Закрыть","Close")
        guard exitCode == 0 else {
            state.stringValue = L("Команда завершилась с ошибкой. Проверь вывод выше.", "Command failed. Check the output above.")
            return
        }
        guard verifyInstallation != nil else {
            state.stringValue = L("Команда выполнена.", "Command finished.")
            return
        }
        checkInstallation()
    }
    private func checkInstallation() {
        guard let verifyInstallation else { return }
        // Retrying discovery must never repeat the vendor installation.
        followUp.isHidden = true
        state.stringValue = L("Проверяю установку…", "Checking installation…")
        verification = Task { [weak self] in
            let found = try? await verifyInstallation()
            guard let self, !Task.isCancelled, self.sheetParent != nil else { return }
            self.installed = found == true
            self.state.frame.size.width = 433
            switch found {
            case true?: self.state.stringValue = L("CLI найден. Можно войти.", "Installed. Ready to sign in.")
            case false?: self.state.stringValue = L("CLI не найден. Проверь путь установки.", "CLI not found. Check the installation path.")
            case nil: self.state.stringValue = L("Не удалось проверить установку.", "Couldn't verify installation.")
            }
            self.followUp.title = self.installed ? L("Настроить", "Set Up") : L("Проверить ещё", "Check Again")
            self.followUp.isHidden = false
            NSAccessibility.post(element:self.state,notification:.valueChanged)
        }
    }
    func processFailedToStart(source:TerminalView,error:LocalProcessError) {
        processTerminated(source:source,exitCode:nil)
    }
}
