import AppKit
import Darwin

// Standalone signed helper. Only a live OpenSSH request can present UI.
// No prompt text or answer goes to diagnostics, preferences or a clipboard.
enum Prompt: Equatable {
    case trust(String,String)
    case password(String)
    case passphrase(String)

    init?(_ raw: String) {
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.utf8.count <= 16384 else { return nil }
        if text.hasPrefix("The authenticity of host '") {
            let lines = text.split(whereSeparator:\.isNewline)
            guard lines.count >= 3, lines[0].hasSuffix("' can't be established."),
                  lines.last == "Are you sure you want to continue connecting (yes/no/[fingerprint])?",
                  !text.contains("keys of different type"), !text.localizedCaseInsensitiveContains("warning:"),
                  lines[1].range(of:#"^[A-Z0-9-]+ key fingerprint is:? SHA256:[A-Za-z0-9+/]{43}\.?$"#,
                                 options:.regularExpression) != nil else { return nil }
            let destination = String(lines[0].dropFirst("The authenticity of host '".count).dropLast("' can't be established.".count))
            guard Self.printable(destination) else { return nil }
            let fields = lines[1].split(separator:" ")
            self = .trust(destination,fields[0] + " " + fields[4].trimmingCharacters(in:CharacterSet(charactersIn:".")))
        } else if text.hasPrefix("Enter passphrase for key '"), text.hasSuffix("':") {
            let path = String(text.dropFirst("Enter passphrase for key '".count).dropLast(2))
            let name = (path as NSString).lastPathComponent
            guard Self.printable(name) else { return nil }
            self = .passphrase(name)
        } else if text.hasSuffix("'s password:") {
            let account = String(text.dropLast("'s password:".count))
            guard Self.printable(account), account.contains("@") else { return nil }
            self = .password(account)
        } else { return nil }
    }

    private static func printable(_ value: String) -> Bool {
        (1...512).contains(value.utf8.count) && value.utf8.allSatisfy { (32...126).contains($0) }
    }
}

#if !ASKPASS_TEST
let env = ProcessInfo.processInfo.environment
let parent = getppid()
var path = [CChar](repeating:0,count:4096)
var st = stat()
guard parent > 1, proc_pidpath(parent,&path,UInt32(path.count)) > 0, String(cString:path) == "/usr/bin/ssh",
      CommandLine.arguments.count == 2, env["SSH_ASKPASS_REQUIRE"] == "force",
      env["SSH_ASKPASS_PROMPT"] != "none",
      let dir = env["NEKYIA_LOGIN_DIR"], dir.range(of:#"^/private/tmp/nky-[A-Za-z0-9]{12}\z"#,options:.regularExpression) != nil,
      lstat(dir,&st) == 0, st.st_uid == geteuid(), st.st_mode & S_IFMT == S_IFDIR, st.st_mode & 0o077 == 0,
      let host = env["NEKYIA_LOGIN_HOST"], host.range(of:#"^[a-zA-Z0-9_.@-]{1,254}\z"#,options:.regularExpression) != nil,
      access(dir + "/ask",F_OK) == 0 else { exit(1) }

func L(_ ru: String, _ en: String) -> String { env["NEKYIA_LOGIN_LANG"] == "ru" ? ru : en }

func reject(_ reason: String) -> Never {
    // Empty directory names convey cancellation only. A second password
    // attempt cannot reopen the prompt after the user has dismissed it.
    rename(dir + "/ask",dir + "/" + reason)
    exit(1)
}

guard let prompt = Prompt(CommandLine.arguments[1]) else { reject("unsupported") }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let alert = NSAlert()
let field = NSSecureTextField(frame:NSRect(x:0,y:0,width:340,height:26))
let trust: Bool
switch prompt {
case let .trust(destination,fingerprint):
    trust = true
    alert.alertStyle = .warning
    alert.messageText = L("Доверять ключу SSH для ","Trust the SSH key for ") + host + "?"
    alert.informativeText = destination + "\n\n" + fingerprint + "\n\n" +
        L("Сверь отпечаток с администратором. Если он совпадает, OpenSSH запомнит ключ хоста.",
          "Verify the fingerprint with the administrator. If it matches, OpenSSH will remember the host key.")
    // Return must never silently grant trust.
    alert.addButton(withTitle:L("Отмена","Cancel"))
    alert.addButton(withTitle:L("Доверять ключу","Trust Key")).keyEquivalent = ""
case let .password(account):
    trust = false
    alert.messageText = L("Пароль SSH","SSH Password") + " · " + host
    alert.informativeText = account
case let .passphrase(key):
    trust = false
    alert.messageText = L("Пароль ключа SSH","SSH Key Passphrase") + " · " + host
    alert.informativeText = key
}
if !trust {
    field.usesSingleLineMode = true
    field.setAccessibilityLabel(alert.messageText)
    alert.accessoryView = field
    alert.addButton(withTitle:L("Войти","Sign In"))
    alert.addButton(withTitle:L("Отмена","Cancel")).keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = field
}
let deadline = DispatchTime.now() + 120
let timer = Timer(timeInterval:0.25,repeats:true) { _ in
    MainActor.assumeIsolated {
        if getppid() != parent || access(dir + "/ask",F_OK) != 0 { exit(1) }
        if DispatchTime.now() >= deadline { reject("timeout") }
    }
}
RunLoop.main.add(timer,forMode:.modalPanel)
app.activate()
let choice = alert.runModal()
timer.invalidate()
guard getppid() == parent, access(dir + "/ask",F_OK) == 0 else { exit(1) }
guard choice == (trust ? .alertSecondButtonReturn : .alertFirstButtonReturn) else { reject("cancel") }
var answer = Data((trust ? "yes" : field.stringValue).utf8)
field.stringValue = ""
guard !answer.isEmpty, answer.count < 1023, !answer.contains(0), !answer.contains(10), !answer.contains(13) else { reject("cancel") }
answer.append(10)
do { try FileHandle.standardOutput.write(contentsOf:answer) } catch { exit(1) }
answer.resetBytes(in:answer.indices)
#endif
