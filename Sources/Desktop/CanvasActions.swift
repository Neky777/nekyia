import AppKit

extension CanvasLab {
    func addSpatialActions(_ menu:NSMenu,id:UUID) {
        guard let tile = space.owner(id) else {return}
        menu.addItem(.separator())
        if tile.board.order.count > 1 {
            menu.addItem(Item(expandedPane == id ? L("Вернуть сетку", "Restore Grid") : L("Развернуть окно", "Expand Pane"),icon:"arrow.up.left.and.arrow.down.right") { [weak self] in
                self?.togglePane(id)
            })
        }
        if host.workspace.desks.count > 1 {
            let move = Item(L("Переместить на стол", "Move to Desk")) {}
            move.submenu = moveMenu(id)
            menu.addItem(move)
        }
        if let owner = host.workspace.owner(id) {
            let other = Item(L("Открыть рядом", "Open Alongside")) {}
            other.submenu = objectMenu(for:owner.id)
            menu.addItem(other)
        }
        menu.addItem(.separator())
    }
    func teamActions() -> NSMenu {
        let menu = NSMenu()
        if let id = projectID,let owner = host.workspace.project(id),!host.examples {
            menu.addItem(Item(L("Команда · ", "Team · ") + owner.title,icon:"person.3") { [weak host] in host?.teamSettings(id) })
        }
        var ids = Set(host.workspace.pins.compactMap { host.workspace.owner($0)?.id })
        ids.formUnion(workerIDs.map(\.project))
        if let projectID { ids.insert(projectID) }
        for project in host.navigationProjects where ids.contains(project.id) {
            guard let leader = host.canvasLeader(project.id) else {continue}
            let roster = host.feeds[project.id]?.jobs ?? []
            menu.addItem(.sectionHeader(title:project.title))
            menu.addItem(Item(L("Оркестратор", "Orchestrator"),icon:"crown") { [weak self] in
                guard let self else { return }
                if space.owner(leader) != nil { focus(leader);reveal(leader) }
                else {host.show(.project(project.id),focus:leader)}
            })
            for job in roster {
                guard let id = job.workerID else { continue }
                let active = space.owner(id) != nil
                let name = job.title ?? job.profile.title
                let row = Item(name,icon:active ? "terminal" : "eye.slash") {}
                let actions = NSMenu()
                if active {
                    actions.addItem(Item(L("Перейти к окну", "Go to Pane")) { [weak self] in
                        self?.focus(id);self?.reveal(id)
                    })
                }
                actions.addItem(Item(L("Открыть в проекте", "Open in Project")) { [weak self] in self?.host.show(.project(project.id))
                    self?.host.feeds[project.id]?.setHidden(false,job:job.id)
                    if let self,let term = host.root.workers.liveTerminal(id)?.term { _ = host.window.makeFirstResponder(term) }
                })
                actions.addItem(Item(active ? L("Убрать со стола", "Remove from Desk") : L("На мой стол", "Add to My Desk"),icon:"pin") { [weak self] in
                    guard let self else {return}
                    if !active && host.onDesk(id,project:project.id) {
                        host.feeds[project.id]?.setHidden(false,job:job.id)
                    } else { host.toggleWorkerPin(id,project:project.id) }
                    if !active {focus(id);reveal(id)}
                })
                actions.addItem(.separator())
                actions.addItem(Item(L("Завершить исполнителя…", "Stop Worker…"),icon:"stop.fill") { [weak host] in
                    guard let host,host.confirm(L("Завершить «\(name)»?", "Stop “\(name)”?"), L("Текущая задача остановится. Место в команде освободится.", "The current task will stop and a team slot will become available."), L("Завершить", "Stop")) else {return}
                    do {try host.stopWorker(job,in:project.id)} catch {host.info(error.localizedDescription)}
                })
                row.submenu = actions
                menu.addItem(row)
            }
            if !host.examples && project.id != projectID {
                menu.addItem(Item(L("Настроить команду…", "Set Up Team…"),icon:"person.3") { [weak host] in host?.teamSettings(project.id) })
            }
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title:L("Удерживай ⌥ для связей", "Hold ⌥ to show connections")))
        menu.addItem(Item(L("Персонализация…", "Personalization…"),icon:"gearshape") { [weak self] in self?.host.preferences(section:.appearance) })
        return menu
    }
}

extension Host {
    func studioMenu(_ menu:NSMenu) {
        menu.addItem(Item(L("Все столы", "All Desks"),icon:"square.grid.2x2") { [weak self] in self?.window.canvas?.toggleSwitcher() })
        menu.addItem(Item(L("Новый стол…", "New Desk…"),icon:"plus") { [weak self] in self?.editDesk(copy:false) })
        menu.addItem(Item(L("Переименовать стол…", "Rename Desk…")) { [weak self] in self?.editDesk(copy:nil) })
        for step in [-1,1] {
            let item = Item(step < 0 ? L("Предыдущий стол", "Previous Desk") : L("Следующий стол", "Next Desk"), key:step < 0 ? "\u{f702}" : "\u{f703}") { [weak self] in
                guard let lab = self?.window.canvas, lab.onDesk, let desk = lab.adjacent(step) else {return}
                lab.goToDesk(desk.id)
            }
            item.keyEquivalentModifierMask = [.command,.option]
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (kind,icon) in [(CanvasObject.Kind.files,"folder"),(.git,"prism.git"),(.web,"safari")] {
            menu.addItem(Item(kind.title,icon:icon) { [weak self] in
                guard let self,let canvas = window.canvas,let id = canvas.projectID else {return}
                canvas.openObject(kind,project:id)
            })
        }
        menu.addItem(Item(L("Сохранить файл", "Save File"),key:"s") { [weak self] in self?.window.canvas?.activeEditor?.saveDocument() })
        menu.addItem(.separator())
        for forward in [false,true] {
            let item = Item(forward ? L("Повторить раскладку", "Redo Layout Change") : L("Отменить раскладку", "Undo Layout Change"),key:forward ? "Z" : "z") { [weak self] in
                guard let self,let lab = window.canvas, NSApp.keyWindow === window,lab.onDesk,!lab.toolOwnsKeyboard else {
                    NSApp.sendAction(Selector(forward ? "redo:" : "undo:"),to:nil,from:nil)
                    return
                }
                lab.undoLayout(forward:forward)
            }
            item.keyEquivalentModifierMask = forward ? [.command,.shift] : [.command]
            menu.addItem(item)
        }
    }
}
