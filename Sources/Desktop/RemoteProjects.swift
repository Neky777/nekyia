import AppKit

extension Host {
    func connectLinux() {
        addServer(from:window)
    }
    func probeLinux(_ alias: String, path: String, paired: Bool = false) {
        guard window.attachedSheet == nil else { return }
        let progress = NSAlert()
        progress.messageText = L("Подключение к \(alias)…", "Connecting to \(alias)…")
        progress.informativeText = L("Проверяю SSH, папку проекта и доступные агенты.", "Checking SSH, the project folder, and available agents.")
        progress.addButton(withTitle:L("Отмена", "Cancel"))
        let spinner = NSProgressIndicator(frame:CGRect(x:0,y:0,width:290,height:12))
        spinner.style = .bar
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        progress.accessoryView = spinner
        var cancelled = false
        progress.beginSheetModal(for:window) { result in cancelled = result == .alertFirstButtonReturn }
        Task {
            let result = await Task.detached { () -> Result<(RemoteTarget,String),Error> in
                Result { () -> (RemoteTarget,String) in
                    if paired { try StationLink.verifyHost(alias) }
                    let found = try RemoteSSH.probe(host:alias,path:path)
                    guard !paired || found.1 == path else {throw SSHIssue()}
                    return found
                }
            }.value
            guard !cancelled, window.attachedSheet === progress.window else { return }
            window.endSheet(progress.window,returnCode:.continue)
            do {
                let (target,dir) = try result.get()
                openLinuxProject(target, dir:dir, paired:paired)
            } catch { info(error.localizedDescription) }
        }
    }
    func openLinuxProject(_ target:RemoteTarget, dir:String, paired:Bool = false, firstAgent:AgentKind? = nil) {
        guard target.valid, !target.isStation, firstAgent.map(target.agents.contains) ?? true else { return }
        let alias = target.host
        if examples { switchSpace() }
        let existing = workspace.projects.first { $0.station == nil && $0.remote?.host == alias && $0.path == dir }
        var kind = firstAgent ?? .zsh
        if existing == nil && firstAgent == nil {
            let choose = NSAlert()
            choose.messageText = L("Открыть на \(alias)", "Open on \(alias)")
            let intro = paired ? L("Этот проект откроется отдельно в той же папке. Терминал Server AI останется подключён.\n", "This opens a separate project in the same folder. The existing Server AI terminal stays connected.\n") : ""
            choose.informativeText = intro + dir + "\n" + L("Доступ агентов", "Agent access") + " · " + AgentAccess.current.title
            let list = NSPopUpButton(frame:CGRect(x:0,y:0,width:280,height:28))
            list.addItems(withTitles:target.agents.map { $0 == .zsh ? L("Оболочка сервера", "Server shell") : $0.title })
            let preferred = options.firstAgent.flatMap { target.agents.firstIndex(of:$0) }
            list.selectItem(at:preferred ?? target.agents.firstIndex(of:favorite) ?? 0)
            choose.accessoryView = list
            choose.addButton(withTitle:L("Открыть", "Open"))
            choose.addButton(withTitle:L("Отмена", "Cancel"))
            guard choose.runModal() == .alertFirstButtonReturn, target.agents.indices.contains(list.indexOfSelectedItem) else { return }
            kind = target.agents[list.indexOfSelectedItem]
        }
        let first = Session(kind == .zsh ? "Shell" : kind.title,agent:kind)
        let project = Project(URL(fileURLWithPath:dir,isDirectory:true),color:workspace.projects.count % 6,
                              sessions:[first],remote:target)
        let key = workspace.include(project)
        feeds[key] = nil
        show(.project(key))
        for sid in current.displayed {
            if let pane = windows[sid], pane.started && !pane.opening && !pane.available { pane.start(attachOnly:true) }
        }
    }
    func endSessions(_ ids: [UUID], keep: Bool = false, then finish: @escaping () -> Void) {
        let remote = allProjects.compactMap { p -> (RemoteTarget,[UUID])? in
            guard let target = p.remote, !target.isStation else { return nil }
            let list = p.board.order.filter(ids.contains)
            return list.isEmpty ? nil : (target,list)
        }
        guard !remote.isEmpty else { if keep || discard(ids) { finish() }; return }
        guard changingRoles.isEmpty, !ids.contains(where: { windows[$0]?.opening == true }) else {
            info(L("Дождись завершения подключения.", "Wait for the connection to finish."))
            return
        }
        changingRoles = Set(ids)
        Task {
            defer { changingRoles.removeAll() }
            do {
                try await Task.detached {
                    for (target,list) in remote {
                        let ssh = try RemoteSSH(target)
                        for id in list { try ssh.stop(id) }
                    }
                }.value
                changingRoles.removeAll()
                if keep || discard(ids) { finish() }
            } catch { info(L("Сервер не подтвердил остановку. Окна сохранены. \(error.localizedDescription)", "The server didn't confirm the stop. Windows were kept. \(error.localizedDescription)")) }
        }
    }
}
