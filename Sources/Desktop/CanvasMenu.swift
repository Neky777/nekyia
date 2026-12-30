import AppKit

extension CanvasLab {
    func show(_ location:Location) {
        if host.location != location { host.show(location,animate:false) }
    }
    func preferences() {
        host.preferences()
    }
    func projectsMenu() -> NSMenu {
        if !isCanvasLab {return host.deskMenu()}
        let menu = NSMenu()
        menu.addItem(Item(L("Мой стол", "My Desk"),icon:"rectangle.3.group",selected:onDesk) { [weak self] in self?.show(.personal) })
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title:L("Проекты", "Projects")))
        for project in host.workspace.projects {
            menu.addItem(Item(project.title,selected:host.location == .project(project.id)) { [weak self] in
                self?.show(.project(project.id))
            })
        }
        return menu
    }
    func pinMenu() -> NSMenu {
        let menu = NSMenu()
        for project in host.workspace.projects {
            menu.addItem(.sectionHeader(title:project.title))
            for session in project.sessions {
                let id = session.id
                menu.addItem(Item(session.title,selected:host.workspace.pins.contains(id)) { [weak self] in
                    guard let self else { return }
                    self.togglePin(id)
                    if !isCanvasLab && self.onDesk && self.space.owner(id) != nil {
                        self.focus(id); self.reveal(id)
                    }
                })
            }
            for row in host.feeds[project.id]?.jobs ?? [] {
                guard let id = row.workerID else { continue }
                let pinned = host.onDesk(id,project:project.id)
                menu.addItem(Item(row.title ?? L("Исполнитель", "Worker"),selected:pinned) { [weak self] in
                    self?.host.toggleWorkerPin(id,project:project.id)
                })
            }
        }
        return menu
    }
    func terminalMenu(_ id:UUID) -> NSMenu {
        let menu = NSMenu()
        if let object = objects[id] {
            menu.addItem(.sectionHeader(title:title(id)))
            addSpatialActions(menu,id:id)
            if object.kind == .editor {menu.addItem(Item(L("Сохранить", "Save"),icon:"pencil") { [weak self] in (self?.panels[id] as? PrismEditorPanel)?.saveDocument() })}
            menu.addItem(Item(L("Закрыть панель", "Close Pane"),icon:"xmark") { [weak self] in self?.closeObject(id) })
            return menu
        }
        if !isCanvasLab && onDesk {addSpatialActions(menu,id:id)}
        if !isCanvasLab,let worker = workerIDs.first(where:{$0.id == id}) {
            menu.addItem(Item(L("Открыть проект", "Open Project")) { [weak self] in self?.show(.project(worker.project)) })
            menu.addItem(Item(L("Команда…", "Team…"),icon:"person.3") { [weak self] in self?.host.teamSettings(worker.project) })
        }
        if let view = host.windows[id], !view.available {
            menu.addItem(Item(L("Запустить zsh снова", "Restart zsh"),icon:"arrow.clockwise") { [weak view] in view?.start(explicit:true) })
        }
        if isCanvasLab, onDesk, let part = space.owner(id) {
            menu.addItem(Item(L("Приблизить", "Zoom In"),icon:"magnifyingglass") { [weak self] in self?.frameSelection() })
            if space.canGroup { menu.addItem(Item(L("Сгруппировать", "Group")) { [weak self] in self?.group() }) }
            if part.board.order.count > 1 {
                menu.addItem(Item(L("Разгруппировать", "Ungroup")) { [weak self] in self?.ungroup() })
                menu.addItem(Item(L("Вынести «\(title(id))» из группы", "Remove “\(title(id))” from Group")) { [weak self] in self?.extract(id) })
            }
            if let project = host.workspace.owner(id)?.id {
                menu.addItem(Item(L("Открыть проект", "Open Project")) { [weak self] in self?.show(.project(project)) })
            }
            menu.addItem(.separator())
        }
        let pin = workerIDs.first { $0.id == id }.map { host.onDesk(id,project:$0.project) }
            ?? host.workspace.pins.contains(id)
        menu.addItem(Item(pin ? L("Убрать со стола", "Remove from Desk") : L("На мой стол", "Add to My Desk"),icon:"pin") { [weak self] in self?.togglePin(id) })
        return menu
    }
    func workerMenu() -> NSMenu {
        if !isCanvasLab {return teamActions()}
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title:"NEKYIA  /  zsh 1"))
        menu.addItem(Item(L("Запустить тестового исполнителя", "Start Test Worker"),icon:"play") { [weak self] in
            guard let self else { return }
            do { try self.fixture.spawn(self) } catch { self.host.info(error.localizedDescription) }
        })
        menu.addItem(Item(L("Открыть проект NEKYIA", "Open NEKYIA Project")) { [weak self] in
            guard let self else { return }
            self.show(.project(self.testProject))
        })
        for row in host.feeds[testProject]?.jobs ?? [] {
            guard let id = row.workerID else { continue }
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title:row.title ?? L("Исполнитель", "Worker")))
            let pinned = host.onDesk(id,project:testProject)
            menu.addItem(Item(pinned ? L("Убрать со стола", "Remove from Desk") : L("На мой стол", "Add to My Desk"),icon:"pin") { [weak self] in
                guard let self else { return }
                self.host.toggleWorkerPin(id,project:self.testProject)
            })
            menu.addItem(Item(L("Завершить тестовый сеанс", "End Test Session"),icon:"stop.fill") { [weak self] in
                guard let self else { return }
                do { try self.host.stopWorker(row,in:self.testProject) } catch { self.host.info(error.localizedDescription) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(Item(L("Настройки исполнителей…", "Worker Settings…"),icon:"gearshape") { [weak self] in self?.host.preferences(section:.agents) })
        return menu
    }
    func installMenu() {
        let top = NSMenu()
        func section(_ name:String) -> NSMenu {
            let menu = NSMenu(title:name)
            top.addItem(withTitle:name,action:nil,keyEquivalent:"").submenu = menu
            return menu
        }
        let app = section("NEKYIA Canvas 2")
        app.addItem(Item(L("Настройки…", "Settings…"),key:",") { [weak self] in self?.preferences() })
        app.addItem(withTitle:L("Скрыть Canvas", "Hide Canvas"),action:#selector(NSApp.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:L("Завершить тестовые сеансы и выйти", "End Test Sessions and Quit"),action:#selector(NSApp.terminate(_:)),keyEquivalent:"q")
        let edit = section(L("Правка", "Edit"))
        for (name,action,key) in [(L("Копировать", "Copy"),"copy:","c"),(L("Вставить", "Paste"),"paste:","v"),(L("Выделить всё", "Select All"),"selectAll:","a")] {
            edit.addItem(withTitle:name,action:Selector(action),keyEquivalent:key)
        }
        let view = section(L("Мой стол", "My Desk"))
        view.addItem(Item(L("Показать стол", "Show Desk"),key:"2") { [weak self] in self?.show(.personal) })
        view.addItem(Item(L("Закрепить или убрать со стола", "Toggle Pin to Desk"),key:"d") { [weak self] in
            if let id = self?.activeID { self?.togglePin(id) }
        })
        view.addItem(.separator())
        view.addItem(Item(L("Сгруппировать", "Group"),key:"g") { [weak self] in self?.group() })
        let split = Item(L("Разгруппировать", "Ungroup"),key:"G") { [weak self] in self?.ungroup() }
        split.keyEquivalentModifierMask = [.command,.shift]
        view.addItem(split)
        view.addItem(.separator())
        view.addItem(Item(L("Вместить всё", "Fit All"),key:"0") { [weak self] in self?.fit() })
        view.addItem(Item(L("Вместить выделенное", "Fit Selection"),key:"\r") { [weak self] in self?.frameSelection() })
        view.addItem(Item(L("Приблизить", "Zoom In"),key:"=") { [weak self] in self?.step(inward:true) })
        view.addItem(Item(L("Отдалить", "Zoom Out"),key:"-") { [weak self] in self?.step(inward:false) })
        let window = section(L("Окно", "Window"))
        window.addItem(withTitle:L("Свернуть", "Minimize"),action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        window.addItem(withTitle:L("Закрыть", "Close"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        NSApp.windowsMenu = window
        NSApp.mainMenu = top
    }
}
