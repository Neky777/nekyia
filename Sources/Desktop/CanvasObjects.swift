import AppKit

extension CanvasLab {
    var activeEditor:PrismEditorPanel? {
        guard onDesk, let id = editingTool ?? activeID else {return nil}
        return panels[id] as? PrismEditorPanel
    }
    var focusedBrowser:Browser? {
        guard onDesk else {return nil}
        if let id = editingTool,let web = panels[id] as? Browser {return web}
        return objects.keys.compactMap { panels[$0] as? Browser }.first(where:\.focused)
    }
    var toolOwnsKeyboard:Bool {
        guard let responder = host.window.firstResponder else {return false}
        if responder is InputTerminal || responder === self {return false}
        return editingTool != nil || responder is NSTextView
    }
    private func projectForPane(_ id:UUID) -> UUID? {
        objects[id]?.project ?? host.workspace.owner(id)?.id ?? workerIDs.first(where:{$0.id == id})?.project
    }
    var focusedProjectID:UUID? {
        guard onDesk, let id = activePane ?? editingTool ?? focused ?? activeID,
              space.owner(id) != nil else {return nil}
        return projectForPane(id)
    }
    var projectID:UUID? {
        if let id = editingTool ?? activePane ?? activeID, let project = projectForPane(id) {return project}
        if case .project(let id) = host.location {return id}
        return host.current.focus.flatMap(host.workspace.owner)?.id ?? host.workspace.projects.first?.id
    }
    func isEdited(_ id:UUID) -> Bool { (panels[id] as? PrismEditorPanel)?.isDirty == true }
    func allowClosingTools(project:UUID? = nil,currentDesk:Bool = false) -> Bool {
        for (id,view) in panels {
            guard let editor = view as? PrismEditorPanel,editor.isDirty else {continue}
            if currentDesk && objects[id] == nil {continue}
            if let project,objects[id]?.project != project && !documents.values.contains(where:{$0.tools[id]?.project == project}) {continue}
            if !editor.allowClose() {return false}
        }
        return true
    }
    func panel(_ id:UUID) -> NSView? {
        guard let object = objects[id],let project = host.workspace.project(object.project) else {return nil}
        if let panel = panels[id] { return panel }
        guard object.valid,object.kind == .web || project.hasProjectTools else {return nil}
        let result:NSView
        switch object.kind {
        case .files:
            let tree = PrismFilesPanel(project:project)
            tree.onOpen = { [weak self] file in self?.openObject(.editor,project:project.id,path:file) }
            result = tree
        case .editor:
            guard let path = object.path else {return nil}
            let editor = PrismEditorPanel(project:project,path:path)
            editor.onDirty = { [weak self] in self?.displaySpace() }
            result = editor
        case .git:
            let view = PrismGitPanel(project:project)
            view.onOpen = { [weak self] file in self?.openObject(.editor,project:project.id,path:file) }
            result = view
        case .web:
            let web = Browser(host:host)
            web.canvasProjectID = project.id
            web.canvasClose = { [weak self] in self?.closeObject(id) }
            web.canvasRoute = { [weak self,weak web] url in
                guard let self, let web else {return}
                self.routeLocal(url,to:web)
            }
            result = web
        }
        panels[id] = result
        return result
    }
    func routeLocal(_ url:URL,to web:Browser) {
        guard let project = web.canvasProjectID.flatMap(host.workspace.project),WebAddress.local(url) else {return}
        if let remote = project.remote {
            host.browse(url,via:remote,destination:web)
        } else {web.visit(url)}
    }
    func openBrowser(for id:UUID? = nil, address:Bool = false) -> Browser? {
        guard let project = id ?? projectID,let object = openObject(.web,project:project),
              let web = panel(object) as? Browser else {return nil}
        if address {web.focusAddress()}
        return web
    }
    @discardableResult
    func openObject(_ kind:CanvasObject.Kind,project:UUID,path:String? = nil) -> UUID? {
        let item = CanvasObject(kind:kind,project:project,path:path)
        guard let p = host.workspace.project(project),item.valid else {return nil}
        guard kind == .web || p.hasProjectTools else {
            host.info(L("Файлы и Git доступны на Mac и на привязанной станции Server AI.", "Files and Git are available on this Mac and paired Server AI stations."))
            return nil
        }
        if !onDesk {setMode(true)}
        if let id = objects.first(where:{$0.value == item})?.key {
            selectTool(id)
            reveal(id)
            return id
        }
        guard objects.count < 48 else {host.info(L("На столе уже 48 панелей.", "This desk already has 48 panes."));return nil}
        if deskMode {
            let id = UUID()
            objects[id] = item
            expandedPane = nil
            sync()
            selectTool(id)
            return id
        }
        let id = UUID(),size = kind.size
        let primary = space.selected.last ?? space.tiles.last
        let center = space.camera.center
        var r = CGRect(x:primary.map { $0.rect.maxX + 52 } ?? center.x-size.width/2,
                       y:primary?.rect.minY ?? center.y-size.height/2,width:size.width,height:size.height)
        while let other = space.tiles.first(where:{$0.rect.insetBy(dx:-26,dy:-44).intersects(r)}) {
            r.origin.y = other.rect.maxY + 72
        }
        objects[id] = item
        let tile = CanvasTile(r,ids:[id])
        space.tiles.append(tile)
        selectTool(id)
        if !bounds.insetBy(dx:6,dy:30).contains(space.frame(tile,in:bounds.size)) {
            backCamera = space.camera
            var target:Set<UUID> = [tile.id]
            if let primary {target.insert(primary.id)}
            let both = space.fitted(in:bounds.size,only:target,limit:1)
            fly(both.scale >= 0.55 ? both : space.fitted(in:bounds.size,only:[tile.id]))
        }
        return id
    }
    func selectTool(_ id:UUID) {
        guard objects[id] != nil,let tile = space.owner(id) else {return}
        if let expandedPane, expandedPane != id { self.expandedPane = nil }
        if let gridID, gridID != tile.id {leaveGrid(animated:false)}
        if editingTool != id || activePane != nil { _ = host.window.makeFirstResponder(self) }
        editingTool = id
        space.selection = [tile.id]
        if gridID == nil {space.raiseSelection()}
        space.edit(tile.id) { $0.board.select(id) }
        displaySpace()
    }
    func tool(at point:CGPoint,in tile:CanvasTile) -> UUID? {
        let view = presentation
        let p = view.camera.world(point,in:bounds.size)
        guard let hit = tile.cells.first(where:{$0.1.contains(p)}),objects[hit.0] != nil else {return nil}
        let relative = CGPoint(x:p.x-tile.rect.minX,y:p.y-tile.rect.minY)
        guard !tile.board.dividers(tile.rect.size).contains(where:{$0.1.contains(relative)}) else {return nil}
        let r = view.frame(tile,in:bounds.size)
        guard gridID != nil || r.insetBy(dx:6,dy:6).contains(point) else {return nil}
        return hit.0
    }
    func closeObject(_ id:UUID) {
        guard objects[id] != nil else {return}
        if let editor = panels[id] as? PrismEditorPanel {
            let allowed = editor.allowClose(afterRemoteSave:{ [weak self, weak editor] in
                guard let self, let editor, self.panels[id] === editor, !editor.isDirty else { return }
                self.closeObject(id)
            })
            if !allowed { return }
        }
        if editingTool == id {endEditing()}
        toolFrames.removeValue(forKey:id)?.removeFromSuperview()
        panels.removeValue(forKey:id)?.removeFromSuperview()
        objects[id] = nil
        space.remove(id)
        host.pruneTunnels()
        displaySpace()
    }
    func chooseObject(in id:UUID) {
        let menu = objectMenu(for:id)
        menu.popUp(positioning:nil,at:host.window.mouseLocationOutsideOfEventStream,in:nil)
    }
    func objectMenu(for id:UUID) -> NSMenu {
        let menu = NSMenu()
        guard let project = host.workspace.project(id) else {return menu}
        if project.hasProjectTools {
            menu.addItem(Item(L("Файлы и редактор", "Files and Editor"),icon:"folder") { [weak self] in self?.openObject(.files,project:id) })
            menu.addItem(Item("Git Diff",icon:"prism.git") { [weak self] in self?.openObject(.git,project:id) })
        }
        menu.addItem(Item(L("Браузер", "Browser"),icon:"safari") { [weak self] in _ = self?.openBrowser(for:id,address:true) })
        return menu
    }
    func addMenu() -> NSMenu {
        let menu = NSMenu()
        if let p = projectID.flatMap(host.workspace.project) {
            menu.addItem(.sectionHeader(title:p.title))
            let tools = objectMenu(for:p.id)
            for item in tools.items {tools.removeItem(item); menu.addItem(item)}
            if p.station == nil && !host.examples {
                let add = Item(L("Новый терминал или агент", "New Terminal or Agent"),icon:"terminal") {}
                add.submenu = host.addWindowMenu()
                menu.addItem(add)
            }
            menu.addItem(.separator())
        }
        let all = Item(L("Другой проект", "Another Project"),icon:"rectangle.stack") {}
        let projects = NSMenu()
        for p in host.navigationProjects {
            let item = Item(p.title) {}
            item.submenu = objectMenu(for:p.id)
            projects.addItem(item)
        }
        all.submenu = projects
        menu.addItem(all)
        let pin = Item(L("Выбрать терминалы для стола", "Choose Terminals for This Desk"),icon:"pin") {}
        pin.submenu = pinMenu()
        menu.addItem(pin)
        menu.addItem(Item(L("Открыть папку…", "Open Folder…"),icon:"folder.badge.plus") { [weak self] in self?.host.openFolder() })
        return menu
    }
}

extension Host {
    var activeWeb:Browser? {
        if let lab = window?.canvas,lab.onDesk {return lab.focusedBrowser}
        return browser
    }
}
