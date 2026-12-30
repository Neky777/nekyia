import AppKit
import LabTerm

extension Host {
    func info(_ title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.runModal()
    }
    func confirm(_ title: String, _ explanation: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = explanation
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        let confirm = alert.addButton(withTitle: action)
        if usesPrismSettings { confirm.hasDestructiveAction = true }
        return alert.runModal() == .alertSecondButtonReturn
    }
    @objc func chooseDeskTerminals(_ sender:NSButton) {
        guard let lab = window.canvas, lab.onDesk else {show(.overview);return}
        let menu = lab.pinMenu()
        if menu.items.contains(where: { $0.isEnabled && !$0.isSeparatorItem && !$0.isSectionHeader }) {
            menu.popUp(positioning:nil,at:CGPoint(x:0,y:sender.bounds.maxY),in:sender)
        } else { openFolder() }
    }
    @objc func newProject() { presentProject() }
    func presentProject(_ folder: URL? = nil) {
        guard sheet == nil, window.attachedSheet == nil else { return }
        let form = ProjectSheet(self, existing: folder, parent: projectParent)
        sheet = form
        window.beginSheet(form) { [weak self] response in
            self?.sheet = nil
            if response == .continue { self?.openFolder() }
        }
    }
    @objc func openFolder() {
        if isFlowPreview { presentProject(URL(fileURLWithPath:"/Developer/Orbit")); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.prompt = L("Открыть", "Open")
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let folder = panel.url else { return }
            let url = folder.resolvingSymlinksInPath().standardizedFileURL
            if self.hasFolder(url) { self.include(url) }
            else { self.presentProject(url) }
        }
    }
    func include(_ url: URL, kind: AgentKind = .zsh, repo: ProjectRepo? = nil) {
        if examples { switchSpace() }
        let folder = url.resolvingSymlinksInPath().standardizedFileURL
        if let p = workspace.projects.first(where: { $0.remote == nil && $0.path == folder.path }) { show(.project(p.id)); return }
        let first = Session(kind.title, agent: kind)
        var project = Project(folder, color: workspace.projects.count % 6, sessions: [first])
        project.repo = repo
        if !examples && !testing && !isStudioCheck, project.remote == nil {
            ArtProjectArchive.recover(&project)
        }
        let id = workspace.include(project)
        if kind != .zsh { favorite = kind }
        show(.project(id))
    }
    var commandProject:Project? {
        if let lab = window?.canvas,lab.onDesk,let selected = lab.projectID {return workspace.project(selected)}
        return current.focus.flatMap(workspace.owner)
    }
    func newTerminal(_ kind: AgentKind = .zsh) {
        if let owner = commandProject, owner.station != nil {
            teamSettings(owner.id)
            return
        }
        if case .project(let id) = location {
            if let key = workspace.addTerminal(id, kind: kind) { show(location, focus: key) }
            else { info(L("В проекте уже 20 окон.", "This project already has 20 panes.")); return }
        } else if location == .personal, let p = commandProject {
            guard workspace.pins.count < Board.capacity, let key = workspace.addTerminal(p.id, kind: kind) else {
                info(L("Достигнут лимит в 20 окон.", "A maximum of 20 panes is allowed.")); return
            }
            workspace.pin(key)
            show(location, focus: key)
        } else { openFolder(); return }
        if kind != .zsh { favorite = kind }
    }
    func addWindowMenu() -> NSMenu {
        let menu = NSMenu()
        if let project = commandProject, project.station != nil {
            menu.addItem(Item(L("Оркестратор и исполнители…", "Orchestrator and Workers…"),icon:"person.3") { [weak self] in self?.teamSettings(project.id) })
            return menu
        }
        menu.autoenablesItems = false
        let project = commandProject
        let server = project?.remote != nil
        let missing = NSMenu()
        missing.autoenablesItems = false
        menu.addItem(.sectionHeader(title:project?.title ?? L("Новый агент", "New Agent")))
        for kind in AgentKind.allCases where !server || kind.supportsRemote {
            let enabled = isFlowPreview || (project?.has(kind,on:runtime) ?? runtime.has(kind))
            let shell = kind == .zsh
            let title = shell && server ? L("Оболочка сервера", "Server Shell") : kind.title
            let access = shell && server ? L("Терминал Linux без агента", "Linux terminal without an agent") : kind.detail
            let item = Item(title,icon:kind.symbol) { [weak self] in
                if !isFlowPreview { self?.newTerminal(kind) }
            }
            item.isEnabled = enabled
            item.toolTip = enabled ? access : L("Не найден в PATH", "Not in PATH")
            if enabled {
                if shell && menu.items.count > 1 {menu.addItem(.separator())}
                if !shell {item.subtitle = access}
                menu.addItem(item)
            } else {missing.addItem(item)}
        }
        if !missing.items.isEmpty {
            menu.addItem(.separator())
            let unavailable = Item(server ? L("Не найдены на сервере", "Unavailable on Server") : L("Не найдены на Mac", "Unavailable on This Mac")) {}
            unavailable.submenu = missing
            menu.addItem(unavailable)
        }
        return menu
    }
    func chooseAgent() {
        if location == .overview || commandProject == nil { newProject(); return }
        let menu = addWindowMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: max(0,root.bounds.width - menu.size.width - 16), y: 46), in: root)
    }

    private func retryGitHub(_ project: Project) {
        guard let repo = project.repo, connecting.insert(project.id).inserted else { return }
        let job = ProjectCreation(runtime: runtime)
        Task { @MainActor in
            let result = await Task.detached { job.setup(folder: project.url, repo: repo) }.value
            connecting.remove(project.id)
            if let repo = result.repo { updateRepo(repo, id: project.id) }
            if let issue = result.issue { info(issue) }
            else { info(L("Приватный репозиторий подключён к \(project.title).", "Private repository connected to \(project.title).")) }
        }
    }
    private func rename(_ id: UUID) {
        guard let s = workspace.session(id) else { return }
        if usesPrismSettings {
            let edit = FlowPrompt(L("Название терминала", "Terminal name"),value:s.displayName,action:L("Сохранить", "Save"),placeholder:L("Название", "Name"))
            edit.present(in:window) { [weak self] title in
                guard let self, self.workspace.session(id) != nil else {return}
                self.workspace.rename(id,title)
                self.show(self.location,animate:false)
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = L("Название окна", "Window name")
        let input = NSTextField(frame: NSRect(x: 0,y: 0,width: 278,height: 26))
        input.stringValue = s.title
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.addButton(withTitle: L("Сохранить", "Save"))
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            workspace.rename(id,input.stringValue)
            show(location, animate: false)
        }
    }
    func projectSortMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title:L("Сортировка проектов", "Sort Projects")))
        for order in ProjectSort.allCases {
            menu.addItem(Item(order.title, selected:(workspace.projectSort ?? .recent) == order) { [weak self] in
                self?.sortProjects(order)
            })
        }
        return menu
    }

    func sortProjects(_ order: ProjectSort) {
        workspace.projectSort = order
        refreshProjectList()
    }
    func toggleProjectPin(_ id: UUID) {
        workspace.toggleProjectPin(id)
        refreshProjectList()
    }
    private func refreshProjectList() {
        // Reordering is purely navigational. Don't disturb terminal focus or change grid sizes.
        root.sidebar.load(self, fromTop:true)
        if location == .overview {
            root.overview.load(self)
            root.overview.scroll.contentView.scroll(to:.zero)
        }
        save()
    }

    func projectMenu(_ id: UUID) -> NSMenu {
        let menu = NSMenu()
        guard let p = workspace.project(id) else { return menu }
        menu.addItem(Item(L("Открыть проект", "Open Project"), icon: isPrism ? "chevron.right" : "folder") { [weak self] in self?.show(.project(id)) })
        if isPrism {
            let pinned = p.pinnedAt != nil
            menu.addItem(Item(pinned ? L("Открепить проект", "Unpin Project") : L("Закрепить проект", "Pin Project"), icon: pinned ? "pin.slash" : "pin") { [weak self] in
                self?.toggleProjectPin(id)
            })
        }
        if isPrism && !isCanvasLab {
            if let lab = window.canvas {
                let tools = Item(L("Открыть на столе", "Open on Desk"),icon:"rectangle.3.group") {}
                tools.submenu = lab.objectMenu(for:id)
                menu.addItem(tools)
            }
        }
        if isPrism && !isCanvasLab {
            menu.addItem(Item(L("Рой…","Swarm…"),icon:"sparkles") { [weak self] in
                self?.openSwarm(id)
            })
            menu.addItem(Item(L("Знания проекта…","Project Knowledge…"),icon:"doc.text") { [weak self] in
                guard let self, let project = workspace.project(id), window.attachedSheet == nil else {return}
                window.beginSheet(ProjectNotesPanel(target:ProjectChannel(project,host:self),paint:paint))
            })
        }
        if usesPrismSettings {menu.addItem(.separator())}
        if p.remote != nil, isPrism {
            menu.addItem(Item(L("Переподключить терминалы", "Reconnect Terminals"),icon:"arrow.clockwise") { [weak self] in self?.reconnectRemote(id) })
        }
        if let station = p.station {
            menu.addItem(Item(L("Открыть как SSH-проект…","Open as SSH Project…"),icon:"terminal") { [weak self] in
                guard let self, let current = workspace.project(id), current.validStation,
                      current.station == station else { return }
                probeLinux(station.target, path:station.path, paired:true)
            })
            menu.addItem(Item(L("Команда…", "Team…"),icon:"person.3") { [weak self] in self?.teamSettings(id) })
            menu.addItem(.separator())
            menu.addItem(Item(L("Убрать из NEKYIA…", "Remove from NEKYIA…"),icon:"minus.circle") { [weak self] in
                guard let self, self.confirm(L("Убрать «\(p.title)»?", "Remove “\(p.title)”?"), L("Оркестратор продолжит работать на сервере.", "The orchestrator will keep running on the server."), L("Убрать", "Remove")) else { return }
                self.discard(p.board.order,terminate:false)
                self.workspace.exclude(id)
                self.show(.overview)
            })
            return menu
        } else if let target = p.remote {
            menu.addItem(Item(L("Проверить SSH и список агентов", "Check SSH and Available Agents"),icon:"server.rack") { [weak self] in
                self?.probeLinux(target.host,path:p.path)
            })
        } else {
            menu.addItem(Item(L("Открыть в Finder", "Show in Finder"), icon: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([p.url])
            })
        }
        if !examples {
            menu.addItem(Item(L("Команда…", "Team…"), icon: "person.3") { [weak self] in self?.teamSettings(id) })
            if usesPrismSettings {menu.addItem(.separator())}
            menu.addItem(Item(L("Навык из GitHub…", "Skill from GitHub…"),icon:"square.and.arrow.down") { [weak self] in self?.skillPanel(id) })
            if let repo = p.repo {
                if let url = repo.webURL {
                    menu.addItem(Item(L("Открыть на GitHub", "Open on GitHub"), icon: "arrow.up.right.square") { NSWorkspace.shared.open(url) })
                }
                switch repo {
                case .connected: break
                case .pending, .unlinked:
                    menu.addItem(Item(L("Повторить подключение GitHub", "Retry GitHub Connection"), icon: "arrow.clockwise") { [weak self] in self?.retryGitHub(p) })
                }
            }
            if connecting.contains(id) { return menu }
            menu.addItem(.separator())
            menu.addItem(Item(L("Убрать из списка…", "Remove from List…"), icon: "minus.circle") { [weak self] in
                guard let self, self.confirm(L("Убрать «\(p.title)»?", "Remove “\(p.title)”?"),
                    L("Терминалы этого проекта завершатся. Папка и файлы останутся на месте.", "The project’s terminals will stop. Its folder and files will stay in place."), L("Убрать", "Remove")) else { return }
                guard self.window.canvas?.allowClosingTools(project:id) != false else {return}
                let archive = !self.examples && !self.testing && !isStudioCheck
                self.endSessions(p.sessions.map(\.id)) {
                    self.browsers[.project(id)] = nil
                    self.pruneTunnels()
                    if self.examples { self.switchSpace() }
                    if archive, let current = self.workspace.project(id), current.remote == nil {
                        ArtProjectArchive.remember(current)
                    }
                    self.workspace.exclude(id)
                    self.show(.overview)
                }
            })
        }
        return menu
    }
    func sessionMenu(_ id: UUID) -> NSMenu {
        if isCanvasLab,let canvas = window.canvas { return canvas.terminalMenu(id) }
        let menu = NSMenu()
        let remote = workspace.owner(id)?.remote
#if ICHOR
        let worker = root.workers.liveTerminal(id)
        if let mirror = (windows[id] ?? worker)?.mirror, !mirror.failed {
            let title = mirror.active ? L("Переключить на SwiftTerm", "Switch to SwiftTerm") :
                                         L("Переключить на ICHOR", "Switch to ICHOR")
            menu.addItem(Item(title, icon:"terminal") { [weak mirror] in mirror?.toggle() })
        }
        if worker != nil { return menu }
#endif
        if let pane = windows[id],!pane.started,workspace.session(id)?.history != nil {
            menu.addItem(Item(L("Продолжить беседу", "Resume Conversation"),icon:"play") { [weak pane] in pane?.resumeImported() })
        }
        if let pane = windows[id], pane.started, !pane.available && !pane.opening {
            if pane.needsCodexRestartChoice {
                menu.addItem(Item(L("Начать новую беседу Codex", "Start New Codex Conversation"), icon: "plus") { [weak pane] in pane?.start(explicit:true) })
                menu.addItem(Item(L("Выбрать беседу Codex…", "Choose Codex Conversation…"), icon: "clock") { [weak pane] in pane?.start(picker: true) })
            } else {
                menu.addItem(Item(pane.reconnectsToRemote ? L("Подключить снова", "Reconnect") : L("Запустить снова", "Restart"), icon: "arrow.clockwise") { [weak pane] in pane?.restartFromArrow() })
                if pane.reconnectsToRemote, remote?.isStation == false {
                    menu.addItem(Item(L("Запустить, если сессия завершена", "Start If Session Ended"), icon: "play") { [weak pane] in
                        pane?.start(explicit:true)
                    })
                }
                if pane.kind == .codex && workspace.session(id)?.history == nil && remote?.isStation != true {
                    menu.addItem(Item(L("Выбрать беседу Codex…", "Choose Codex Conversation…"), icon: "clock") { [weak pane] in pane?.start(picker: true) })
                }
            }
            menu.addItem(.separator())
        }
        if let pane = windows[id], pane.available {
            menu.addItem(Item(L("Прикрепить файлы…", "Attach Files…"), icon:"paperclip") { [weak pane] in pane?.chooseFiles() })
        }
        if let pane = windows[id], pane.available, remote != nil {
            menu.addItem(Item(L("Отключиться и оставить в работе", "Disconnect and Keep Running"),icon:"bolt.slash") { [weak pane] in pane?.disconnect() })
        }
        if menu.items.last?.isSeparatorItem == false {menu.addItem(.separator())}
        if !examples, let owner = workspace.owner(id) {
            let canLead = workspace.session(id)?.kind.canLead == true && owner.leaderID != id
            menu.addItem(Item(canLead ? L("Назначить оркестратором…", "Set as Orchestrator…") : L("Команда…", "Team…"), icon: "person.3") { [weak self] in
                self?.teamSettings(owner.id, prefer: canLead ? id : nil)
            })
        }
        let pinned = workspace.pins.contains(id)
        menu.addItem(Item(pinned ? L("Убрать со стола «\(workspace.desk.displayName)»", "Remove from “\(workspace.desk.displayName)”") : L("На стол «\(workspace.desk.displayName)»", "Add to “\(workspace.desk.displayName)”"), icon: pinned ? "pin.slash" : "pin") { [weak self] in self?.togglePin(id) })
        if isPrism, let others = workspace.savedDesks, !others.isEmpty {
            let item = NSMenuItem(title:L("Другие столы", "Other Desks"),action:nil,keyEquivalent:"")
            let list = NSMenu()
            for desk in others {
                let option = Item(desk.displayName) { [weak self] in
                    guard let self else {return}
                    if workspace.toggleDeskPin(id,on:desk.id) {save()} else {info(L("На этом столе уже 20 окон.", "This desk already has 20 panes."))}
                }
                option.state = desk.pins.contains(id) ? .on : .off
                list.addItem(option)
            }
            item.submenu = list
            menu.addItem(item)
        }
        menu.addItem(Item(L("Переименовать…", "Rename…"), icon: "pencil") { [weak self] in self?.rename(id) })
        if usesDashboard, let s = workspace.session(id), s.suggestedName != nil {
            menu.addItem(Item(L("Вернуть исходное название","Restore Original Name")) { [weak self] in
                guard let self, self.workspace.session(id)?.suggestedName == s.suggestedName else {return}
                self.workspace.restoreName(id)
                self.refreshName(id)
                self.save()
            })
        }
        if window.canvas?.onDesk == true {
            if let lab = window.canvas { lab.addSpatialActions(menu,id:id) }
        } else if current.hidden.contains(id) {
            menu.addItem(Item(L("Показать", "Show"), icon: "eye") { [weak self] in self?.modify { $0.select(id) } })
        } else if current.visible.count > 1 {
            if isPrism, current.visible.contains(id) {
                let zoomed = current.zoom == id
                menu.addItem(Item(zoomed ? L("Вернуть раскладку", "Restore Layout") : L("Развернуть окно", "Expand Pane"),
                                  icon:zoomed ? "arrow.down.forward.and.arrow.up.backward" : "arrow.up.left.and.arrow.down.right") { [weak self] in
                    self?.modify { $0.expand(id) }
                })
            }
            menu.addItem(Item(L("Скрыть", "Hide"), icon: "eye.slash") { [weak self] in self?.modify { $0.hide(id) } })
        }
        if let owner = workspace.owner(id) {
            if location == .personal {
                menu.addItem(Item(L("Перейти в \(owner.title)", "Go to \(owner.title)"), icon: isPrism ? "chevron.right" : "folder") { [weak self] in self?.show(.project(owner.id),focus: id) })
            }
        }
        let canStop = remote?.isStation != true && (windows[id]?.available == true || remote != nil || SessionSocket(id:id).exists)
        let canClose = (workspace.owner(id)?.sessions.count ?? 0) > 1
        if (canStop || canClose) && menu.items.last?.isSeparatorItem == false {menu.addItem(.separator())}
        if canStop {
            menu.addItem(Item(L("Завершить процесс…", "Stop Process…"), icon: "stop.circle") { [weak self] in
                guard let self, self.confirm(L("Завершить процесс?", "Stop process?"),
                    L("Текущая задача остановится. Окно останется в раскладке.", "The current task will stop. The pane will stay in the layout."), L("Завершить", "Stop")) else { return }
                if remote != nil {
                    self.endSessions([id],keep:true) {
                        if let pane = self.windows[id] { pane.disconnect() }
                    }
                } else { do { try SessionSocket(id: id).stop() } catch { self.info(error.localizedDescription) } }
            })
        }
        if let owner = workspace.owner(id),canClose {
            menu.addItem(Item(L("Закрыть терминал…", "Close Terminal…"), icon: "xmark") { [weak self] in
                guard let self, self.confirm(owner.team?.leader == id ? L("Отключить команду и закрыть оркестратора?", "Disable the team and close the orchestrator?") : L("Закрыть терминал?", "Close terminal?"),
                    L("Процесс завершится. Окно исчезнет из проекта и с твоего стола.", "The process will stop and the pane will be removed from the project and your desk."), L("Закрыть", "Close")) else { return }
                self.endSessions([id]) {
                    if self.examples { self.switchSpace() }
                    self.workspace.removeTerminal(id)
                    self.show(self.location)
                }
            })
        }
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at:menu.items.count-1) }
        return menu
    }
    func hiddenMenu() -> NSMenu {
        let menu = NSMenu()
        for id in current.hidden {
            if let session = workspace.session(id) {
                let prefix = location == .personal ? (workspace.owner(id)?.title ?? "") + " / " : ""
                menu.addItem(Item(prefix + session.displayName, icon: "eye") { [weak self] in self?.modify { $0.select(id) } })
            }
        }
        return menu
    }
    func preferences() {
        preferences(section:usesPrismSettings && settingsPanel?.isVisible != true ? .general : nil)
    }
    func preferences(section:SettingsSection?) {
        if settingsPanel == nil {
            settingsPanel = SettingsPanel(host:self,section:section ?? (usesPrismSettings ? .general : .appearance))
        } else if let section, settingsPanel?.attachedSheet == nil {
            settingsPanel?.select(section)
        }
        settingsPanel?.present()
    }
    @objc private func toggleCompletionSound(_ sender:NSMenuItem) {
        options.completionSound.toggle()
        saveOptions()
    }
    func menu() {
        let top = NSMenu()
        func group(_ name: String) -> NSMenu {
            let menu = NSMenu(title: name)
            top.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = group("NEKYIA")
        app.addItem(Item(L("О программе NEKYIA", "About NEKYIA")) {
            var options: [NSApplication.AboutPanelOptionKey:Any] = [.applicationName:productName, .applicationVersion:releaseName]
            if let compiler = Bundle.main.object(forInfoDictionaryKey:"NEKYIAIchorCompiler") as? String,
               let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String {
                options[.version] = "\(build) · ICHOR · \(compiler)"
            }
            if let icon = NSImage(named:"Desktop") { options[.applicationIcon] = icon }
            NSApp.orderFrontStandardAboutPanel(options:options)
        })
        if usesDashboard && !testing {
            app.addItem(Item(L("Установить обновление…","Install Update…")) { [weak self] in self?.chooseUpdate() })
            app.addItem(Item(L("Экспорт диагностики…","Export Diagnostics…")) { [weak self] in self?.exportReport() })
            app.addItem(Item(L("Оставить отзыв…", "Send Feedback…")) {
                let prompt = NSAlert()
                prompt.messageText = L("Открыть форму на GitHub?", "Open feedback on GitHub?")
                prompt.informativeText = L(
                    "Отчёты и предложения видны всем. Укажи версию NEKYIA \(releaseName). Удали ключи, личные данные, пути и содержимое терминала. Приложение ничего не отправит автоматически.",
                    "Issues and suggestions are public. Include NEKYIA \(releaseName). Leave out keys, personal data, paths and terminal contents. Nothing is sent automatically.")
                prompt.addButton(withTitle: L("Открыть GitHub", "Open GitHub"))
                prompt.addButton(withTitle: L("Отмена", "Cancel"))
                guard prompt.runModal() == .alertFirstButtonReturn,
                      let url = URL(string: "https://github.com/Neky777/nekyia-feedback/issues/new/choose") else { return }
                NSWorkspace.shared.open(url)
            })
        }
        app.addItem(.separator())
        app.addItem(Item(L("Настройки…", "Settings…"), key: ",") { [weak self] in self?.preferences() })
        if usesDashboard && !testing {
            app.addItem(Item(L("Управление CLI-агентами…", "Manage CLI Agents…")) { [weak self] in
                guard let self else { return }
                if self.agentManager == nil { self.agentManager = PrismWelcome(mode: .manage) }
                self.agentManager?.present()
            })
        }
        app.addItem(.separator())
        app.addItem(withTitle: L("Скрыть NEKYIA", "Hide NEKYIA"), action: #selector(NSApp.hide(_:)), keyEquivalent: "h")
        app.addItem(Item(L("Завершить все сессии и выйти…", "End All Sessions and Quit…")) { [weak self] in self?.stopAllAndQuit() })
        app.addItem(withTitle: L("Выйти и оставить сессии в работе", "Quit and Keep Sessions Running"), action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        let file = group(L("Файл", "File"))
        file.addItem(Item(L("Новый проект…", "New Project…"), key: "n") { [weak self] in self?.newProject() })
        file.addItem(Item(L("Открыть папку…", "Open Folder…"), key: "o") { [weak self] in self?.openFolder() })
        file.addItem(Item(L("Перенести историю NEKYIA 1…", "Import NEKYIA 1 History…"),icon:"clock.arrow.circlepath") { [weak self] in self?.importHistory() })
        file.addItem(Item("NEKYIA Mobile…",icon:SettingsSection.remote.icon) { [weak self] in self?.showMobile() })
        file.addItem(Item(L("Подключить Linux…", "Connect to Linux…"),icon:"server.rack") { [weak self] in self?.connectLinux() })
        if isPrism && StationLink.installed {
            file.addItem(Item(L("Оркестратор Server AI…", "Server AI Orchestrator…"),icon:"crown") { [weak self] in self?.openStation() })
        }
        file.addItem(Item(L("Добавить навык…", "Add Skill…"),icon:"square.and.arrow.down") { [weak self] in self?.skillPanel() })
        let attachment = Item(L("Прикрепить файлы…", "Attach Files…"),key:"O") { [weak self] in
            (self?.window.firstResponder as? InputTerminal)?.pane?.chooseFiles()
        }
        attachment.keyEquivalentModifierMask = [.command,.shift]
        file.addItem(attachment)
        let agent = Item(L("Новый агент…", "New Agent…"), key: "T") { [weak self] in self?.chooseAgent() }
        agent.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(agent)
        file.addItem(Item(L("Новый терминал или вкладка браузера", "New Terminal or Browser Tab"), key: "t") { [weak self] in
            if let page = self?.activeWeb, page.shown && page.focused { page.newTab() }
            else { self?.newTerminal() }
        })
        file.addItem(Item(L("Закрыть вкладку или окно", "Close Tab or Window"), key: "w") { [weak self] in
            if let page = self?.activeWeb, page.shown && page.focused, NSApp.keyWindow === self?.window { page.closeTab() }
            else if let lab = self?.window.canvas,lab.onDesk,NSApp.keyWindow === self?.window,let id = lab.activeID,lab.objects[id] != nil { lab.closeObject(id) }
            else { NSApp.keyWindow?.performClose(nil) }
        })
        let edit = group(L("Правка", "Edit"))
        for (title, action, key) in [(L("Копировать", "Copy"),"copy:","c"),(L("Вставить", "Paste"),"paste:","v"),(L("Выделить всё", "Select All"),"selectAll:","a")] {
#if ICHOR
            if action == "selectAll:" {
                edit.addItem(Item(title, key:key) {
                    let target = NSApp.keyWindow?.firstResponder as? InputTerminal
                    if let mirror = target?.ichor, mirror.visible { mirror.surface.selectAll(nil) }
                    else { NSApp.sendAction(Selector(action), to:nil, from:nil) }
                })
                continue
            }
#endif
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        let find = #selector(TerminalView.performFindPanelAction(_:))
        edit.addItem(withTitle: L("Найти…", "Find…"), action: find, keyEquivalent: "f").tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        edit.addItem(withTitle: L("Найти следующее", "Find Next"), action: find, keyEquivalent: "g").tag = Int(NSFindPanelAction.next.rawValue)
        let previous = edit.addItem(withTitle: L("Найти предыдущее", "Find Previous"), action: find, keyEquivalent: "G")
        previous.tag = Int(NSFindPanelAction.previous.rawValue)
        previous.keyEquivalentModifierMask = [.command, .shift]
        let view = group(L("Вид", "View"))
        view.addItem(Item(L("Обзор", "Overview"), key: "1") { [weak self] in self?.show(.overview) })
        view.addItem(Item(L("Мой стол", "My Desk"), key: "2") { [weak self] in self?.show(.personal) })
        if isPrism { view.addItem(Item(L("Рабочие столы…", "Desks…")) { [weak self] in self?.presentDesks() }) }
        if isPrism && !isCanvasLab {
            let graph = Item(L("Граф проекта","Project Graph"),key:"g") { [weak self] in
                guard let self, NSApp.keyWindow === window else {return}
                root.toggleGraph(self)
            }
            graph.keyEquivalentModifierMask = [.command,.option]
            view.addItem(graph)
        }
        let web = Item(L("Браузер", "Browser"),key:"b") { [weak self] in self?.toggleBrowser() }
        web.keyEquivalentModifierMask = [.command,.option]
        view.addItem(web)
        view.addItem(Item(L("Ввести адрес", "Open Location"),key:"l") { [weak self] in self?.editAddress() })
        view.addItem(Item(L("Обновить страницу", "Reload Page"),key:"r") { [weak self] in
            if let page = self?.activeWeb, page.shown { page.reload() }
        })
        view.addItem(Item(L("Статистика…", "Usage…"),icon:"chart.bar") { [weak self] in self?.usagePanel() })
        let sound = NSMenuItem(title:isPrism ? L("Звук ответа оркестратора", "Sound on Orchestrator Reply") : L("Звук при завершении задания", "Sound on Task Completion"),action:#selector(toggleCompletionSound(_:)),keyEquivalent:"")
        sound.target = self
        sound.state = options.completionSound ? .on : .off
        soundMenuItem = sound
        view.addItem(sound)
        if isPrism {
            let ink = NSMenuItem(title:L("Цвета NEKYIA для агентов", "NEKYIA Agent Colors"),
                                 action:#selector(toggleAgentInk(_:)),keyEquivalent:"")
            ink.target = self
            inkMenu = ink
            ink.state = agentInk ? .on : .off
            view.addItem(ink)
            if usesDashboard {
                view.addItem(Item(L("Следующая активная сессия", "Next Active Session"),key:"j") { [weak self] in
                    self?.nextActivity()
                })
            }
            view.addItem(Item(L("Поиск по проектам и терминалам…", "Search Projects and Terminals…"), icon:"magnifyingglass", key:"k") { [weak self] in
                self?.openSearch()
            })
        }
        let projects = NSMenu()
        view.addItem(withTitle: L("Проекты", "Projects"), action: nil, keyEquivalent: "").submenu = projects
        for i in 0..<7 {
            projects.addItem(Item(L("Проект \(i+1)", "Project \(i+1)"), key: "\(i+3)") { [weak self] in
                guard let self else { return }
                let list = self.navigationProjects
                if list.indices.contains(i) { self.show(.project(list[i].id)) }
            })
        }
        view.addItem(.separator())
        view.addItem(Item(L("Боковая панель", "Sidebar"), key: "b") { [weak self] in self?.toggleSidebar() })
        view.addItem(Item(L("Все столы или расставить окна", "Show All Desks or Arrange Panes"), key:"0") { [weak self] in
            if let lab = self?.window.canvas,lab.onDesk {lab.fit()} else {self?.arrange()}
        })
        view.addItem(Item(L("Развернуть или вернуть", "Expand or Restore Pane"), key: "\r") { [weak self] in
            if let lab = self?.window.canvas,lab.onDesk {lab.frameSelection(); return}
            if let self, self.root.workers.zoomFocused(self) { return }
            if let self, let id = self.current.focus { self.modify { $0.expand(id) } }
        })
        view.addItem(Item(L("Закрепить или открепить", "Pin or Unpin"), key: "d") { [weak self] in
            if let lab = self?.window.canvas,lab.onDesk,let id = lab.activeID {lab.togglePin(id);return}
            if let self, let id = (self.window.firstResponder as? InputTerminal)?.pane?.id {
                if self.windows[id] != nil {self.togglePin(id)}
                else if let worker = self.root.workers.liveIDs.first(where:{$0.id == id}) {self.toggleWorkerPin(id,project:worker.project)}
            }
        })
        view.addItem(Item(L("К концу", "Scroll to Bottom"), key: "\u{f701}") { [weak self] in
            (self?.window.firstResponder as? InputTerminal)?.followTerminalOutput()
        })
        view.addItem(.separator())
        view.addItem(Item(L("Переключить проекты и примеры", "Switch Between Projects and Examples")) { [weak self] in self?.switchSpace() })
        // AppKit looks up these commands even when a child panel owns input.
        // Scope them to the workspace. Close and Search handle child windows themselves.
        var workspaceMenus = [file, view, projects]
        if isPrism {
            let desks = group(L("Столы", "Desks"))
            studioMenu(desks)
            workspaceMenus.append(desks)
        }
        for menu in workspaceMenus {
            for case let item as Item in menu.items where !item.keyEquivalent.isEmpty && !["w","k"].contains(item.keyEquivalent) {
                let requiresTerminal = item === attachment
                item.canPerform = { [weak self] in
                    guard let self, let window, window.isKeyWindow, window.attachedSheet == nil,
                          quickOpen == nil else { return false }
                    if !requiresTerminal { return true }
                    guard let terminal = window.firstResponder as? InputTerminal else { return false }
                    return terminal.window === window && !terminal.isHiddenOrHasHiddenAncestor && terminal.pane?.available == true
                }
            }
        }
        let win = group(L("Окно", "Window"))
        win.addItem(withTitle: L("Свернуть", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = win
        NSApp.mainMenu = top
    }
}
