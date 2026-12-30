import AppKit
import LabTerm
import WebKit

// Opt-in disposable lab. An explicit ssh_config must define nky-lab.
// No production account, workspace store, provider CLI or Git credentials.
extension Host {
    func remoteChecks() {
        guard testing, CommandLine.arguments.count == 3, CommandLine.arguments[2].hasPrefix("/") else { exit(2) }
        Task { @MainActor in
            do {
                try await exerciseRemote()
                shutdown()
                try? FileManager.default.removeItem(at:exampleRoot)
                print("SSH desktop checks OK")
                exit(0)
            } catch {
                fputs("SSH check error \(error)\n",stderr)
                shutdown()
                exit(1)
            }
        }
    }
    private func exerciseRemote() async throws {
        let (target,path) = try await Task.detached {
            let home = try LinuxFolders.list(host:"nky-lab",path:nil)
            guard home.path == "/home/test", home.names.contains("test-work") else { throw SSHIssue("home listing") }
            let folder = try LinuxFolders.list(host:"nky-lab",path:home.path + "/test-work")
            guard folder.path == "/home/test/test-work" else { throw SSHIssue("folder listing") }
            return try RemoteSSH.probe(host:"nky-lab",path:folder.path)
        }.value
        print("Linux probe OK",target.architecture)
        let session = Session("Shell")
        let project = Project(URL(fileURLWithPath:path,isDirectory:true),color:2,sessions:[session],remote:target)
        let id = session.id
        switchSpace()
        _ = workspace.include(project)
        show(.project(project.id))
        func wait(_ label:String, until ready:() -> Bool) async throws {
            for _ in 0..<200 {
                if ready() { return }
                if windows[id]?.failed == true && !label.contains("worker") { throw SSHIssue("Session failure at " + label) }
                try await Task.sleep(for:.milliseconds(60))
            }
            throw SSHIssue("Timed out at " + label)
        }
        func screen() -> String { windows[id]?.checkRows.joined() ?? "" }
        try await wait("shell") { (windows[id]?.shellPid ?? 0) > 1 }
        let pid = windows[id]!.shellPid
        windows[id]?.term.send(txt:"printf 'PID=%s\\n' $$\r")
        try await wait("input") { screen().contains("PID=\(pid)") }
        windows[id]?.term.send(txt:"echo STILL_")
        try await wait("draft") { screen().contains("STILL_") }
        discard([id],terminate:false)
        try await Task.sleep(for:.milliseconds(450))
        show(.project(project.id))
        try await wait("restore") { windows[id]?.shellPid == pid && screen().contains("STILL_") && screen().contains("PID=\(pid)") }
        guard windows[id]?.reconnected == true else { throw SSHIssue("not restored") }
        windows[id]?.term.send(txt:"HERE\r")
        try await wait("continue") { screen().components(separatedBy:"STILL_HERE").count > 2 }
        print("Restored Linux PTY, PID, snapshot, pending input OK")
        let folder = exampleRoot
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let original = try Data(contentsOf:Bundle.main.url(forResource:"Syzygy",withExtension:"png")!)
        guard let term = windows[id]?.term else { throw SSHIssue("no terminal") }
        func feedFixture(_ text:String) {
#if ICHOR
            if let native = term.native {
                _ = native.feed(Data(text.utf8))
                return
            }
#endif
            term.feed(text:text)
        }
        func click(_ line: String, at x: CGFloat) throws {
            feedFixture("\u{1b}[?1049h\u{1b}[2J\u{1b}[H\u{1b}[?1000h" + line)
            defer { feedFixture("\u{1b}[?1000l\u{1b}[?1049l") }
            let point = term.convert(NSPoint(x:x,y:term.bounds.maxY - term.motionCellHeight*0.5),to:nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:0,clickCount:1,pressure:1), let link = term.activeLink(event),
                    windows[id]?.handlesClick(link.link) == true else { throw SSHIssue("remote link hit") }
                if type == .leftMouseDown { term.mouseDown(with:event) } else { term.mouseUp(with:event) }
            }
        }
        try click("\u{1b}]8;;sandbox:/mnt/data/check.png\u{7}Screenshot\u{1b}]8;;\u{7}",at:16)
        try await wait("image label") { (try? Data(contentsOf:folder.appendingPathComponent("check.png"))) == original }
        // ICHOR resolves OSC 8 links and web addresses. The implicit
        // sandbox: detector belongs to SwiftTerm. Exercise both on one PTY.
#if ICHOR
        let restoreIchor = usesIchor
        setIchor(false)
#endif
        try click("(sandbox:/mnt/data/check.png)",at:126)
        try await wait("image path") { (try? Data(contentsOf:folder.appendingPathComponent("check (1).png"))) == original }
#if ICHOR
        if restoreIchor { setIchor(true) }
#endif
        let file = folder.appendingPathComponent("Тест ' 1.txt")
        try Data("ATTACH_OK\n".utf8).write(to:file)
        windows[id]?.term.send(txt:"cat ")
        try windows[id]?.attach([file])
        try FileManager.default.removeItem(at:file)
        try await wait("upload") { screen().contains(".txt") }
        windows[id]?.term.send(txt:"\r")
        try await wait("contents") { screen().contains("ATTACH_OK") }
        print("Remote file round trip and image download without overwrites OK")
        try click("http://localhost:4173/?demo=1#test",at:54)
        try await wait("tunnel") { browser?.web.url != nil && browser?.web.isLoading == false }
        guard let page = browser, let text = try await page.web.evaluateJavaScript("document.body.innerText") as? String,
              text.contains("loopback guest"),page.web.url?.query == "demo=1" else { throw SSHIssue("tunnel") }
        closeBrowser(page)
        guard tunnels.isEmpty else { throw SSHIssue("tunnel cleanup") }
        print("Remote localhost in WebKit OK")
        try await Task.detached { try RemoteSSH(target).stop(id) }.value
        print("Stop confirmed")
        if ProcessInfo.processInfo.environment["NEKYIA_SSH_FIXTURES"] == "1" {
            let pack = SkillBundle(repo:"fixture/linux",revision:String(repeating:"a",count:40),name:"test-" + id.uuidString.lowercased(),files:[("SKILL.md",Data("fixture".utf8))])
            try await Task.detached { try pack.install(project,dest:".agents") }.value
            print("Remote skill install OK")
            try await configureTeam(project.id,choice:.new(.pi),profiles:[.codex],isolated:false)
            guard let leader = workspace.project(project.id)?.team?.leader else { throw SSHIssue("team leader") }
            try await wait("live worker") {
                guard let job = self.feeds[project.id]?.jobs.first, job.live,
                      let worker = self.root.workers.terminal(job.id) else { return false }
                return worker.shellPid > 1 && worker.checkShows("FIXTURE_LINUX_TERMINAL")
            }
            guard let feed = feeds[project.id],let job = feed.jobs.first, root.workers.contains(job.id) else { throw SSHIssue("worker pane") }
            let pid = root.workers.terminal(job.id)?.shellPid
            feed.setHidden(true,job:job.id)
            guard !root.workers.contains(job.id) else { throw SSHIssue("worker hide") }
            feed.setHidden(false,job:job.id)
            try await wait("reconnect worker") { self.root.workers.terminal(job.id)?.shellPid == pid }
            try await wait("worker report") { feed.jobs.first?.report == "FIXTURE_LINUX_OK" }
            guard feed.jobs.first?.usage?.cached == 10,root.workers.contains(job.id) else { throw SSHIssue("report") }
            try await Task.detached { try RemoteSSH(target).stop(leader) }.value
            print("Linux Pi lead, Codex worker fixtures, live reports, hide/restore and counters OK")
        }
    }
}

// Opt-in check for an actual SSH account. Uses a fresh directory, a new
// shell-only UUID and no agent profiles. Never opens a saved workspace.
extension Host {
    func linuxShellCheck() {
        guard testing, CommandLine.arguments.count == 2,
              let host = ProcessInfo.processInfo.environment["NEKYIA_TEST_SSH"],
              RemoteTarget.accepts(host) else { exit(2) }
        Task { @MainActor in
            let tag = ".nekyia-check-" + UUID().uuidString.lowercased()
            let shell = Session("Shell")
            var remote:RemoteTarget?
            var success = false
            let make = "umask 077; cd \"$HOME\" && mkdir \(tag) && cd \(tag) && printf 'NKY %s\\n' \"$PWD\""
            let clean = "cd \"$HOME\" && rmdir \(tag) && echo NKY OK"
            var created = false
            do {
                let dir = try await Task.detached { try OpenSSH.run(host,make) }.value
                guard dir.hasSuffix("/" + tag) else { throw SSHIssue("format") }
                created = true
                let (target,root) = try await Task.detached { try RemoteSSH.probe(host:host,path:dir) }.value
                guard target.valid, root.hasSuffix("/" + tag) else { throw SSHIssue("probe") }
                remote = target
                print("Shell-only probe",target.architecture)
                let project = Project(URL(fileURLWithPath:root,isDirectory:true),color:0,sessions:[shell],remote:target)
                switchSpace()
                _ = workspace.include(project)
                let id = shell.id
                @MainActor func wait(_ label:String, _ ready:@MainActor () -> Bool) async throws {
                    for _ in 0..<250 {
                        if ready() { return }
                        if windows[id]?.failed == true { break }
                        try await Task.sleep(for:.milliseconds(80))
                    }
                    throw SSHIssue("Failed " + label)
                }
                @MainActor func text() -> String { windows[id]?.checkRows.joined() ?? "" }
                show(.project(project.id))
                try await wait("open") { (windows[id]?.shellPid ?? 0) > 1 }
                let pid = windows[id]!.shellPid
                windows[id]?.term.send(txt:" unset HISTFILE; printf 'NEKYIA_PID=%s\\n' $$\r")
                try await wait("PID") { text().contains("NEKYIA_PID=\(pid)") }
                windows[id]?.term.send(txt:"echo NEKYIA_DRAFT_")
                try await wait("draft") { text().contains("NEKYIA_DRAFT_") }
                discard([id],terminate:false)
                try await Task.sleep(for:.seconds(2))
                show(.project(project.id))
                try await wait("reattach") {
                    windows[id]?.reconnected == true && windows[id]?.shellPid == pid &&
                        text().contains("NEKYIA_PID=\(pid)") && text().contains("NEKYIA_DRAFT_")
                }
                windows[id]?.term.send(txt:"OK\r")
                try await wait("continued input") { text().components(separatedBy:"NEKYIA_DRAFT_OK").count >= 3 }
                print("SSH reattached with the same PID, screen and draft. No agent launched.")
                if let port = Int(ProcessInfo.processInfo.environment["NEKYIA_TEST_PORT"] ?? ""),
                   (1024...65535).contains(port) {
                    browse(URL(string:"http://127.0.0.1:\(port)/?test=1")!,via:target)
                    try await wait("WebKit") { browser?.web.title == "NEKYIA loopback" && browser?.web.isLoading == false }
                    guard let page = browser else { throw SSHIssue("browser") }
                    closeBrowser(page)
                    guard tunnels.isEmpty else { throw SSHIssue("tunnel cleanup") }
                    print("WebKit over loopback tunnel OK")
                }
                success = true
            } catch {
                fputs("SSH shell check: \(error.localizedDescription)\n",stderr)
            }
            if let remote {
                do { try await Task.detached { try RemoteSSH(remote).stop(shell.id) }.value }
                catch { success = false; fputs("Shell stop failed\n",stderr) }
            }
            shutdown()
            if created {
                let removed = try? await Task.detached { try OpenSSH.run(host,clean) }.value
                if removed != "OK" { success = false; fputs("Temporary directory cleanup failed\n",stderr) }
            }
            if success { print("Shell stopped and test directory removed") }
            exit(success ? 0 : 1)
        }
    }
}
