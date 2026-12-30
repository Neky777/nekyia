import AppKit

extension CanvasLab {
    func key(_ id:UUID) -> String {
        if !deskMode { return legacyKey(id) }
        return "DeskGrid.v2." + (host.examples ? "samples." : "projects.") + id.uuidString
    }
    func legacyKey(_ id:UUID) -> String {
        "Canvas.v1." + (host.examples ? "samples." : "projects.") + id.uuidString
    }
    var document:CanvasDocument {
        var doc = CanvasDocument(space)
        doc.tools = objects
        doc.enabled = enabled
        doc.gridID = deskMode ? nil : gridID
        return doc
    }
    func scheduleSave() {
        guard !isCanvasLab,!deskKey.isEmpty,!restoring else {return}
        pendingSave?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.checkpoint() }
        pendingSave = task
        DispatchQueue.main.asyncAfter(deadline:.now()+0.28,execute:task)
    }
    func checkpoint() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !isCanvasLab,!deskKey.isEmpty else {return}
        let doc = document
        guard lastLayout != doc,doc.valid else {return}
        lastLayout = doc
        documents[deskKey] = doc
        if !host.testing {doc.write(deskKey)}
    }
    func prepare() {
        let next = key(host.workspace.desk.id)
        if deskKey != next {
            deskKey = next
            let loaded = deskMode ? readDesk(host.workspace.desk) : (documents[next] ?? (host.testing ? nil : CanvasDocument.read(next)))
            if let value = loaded {
                enabled = value.enabled
                space = value.space
                objects = value.tools
            } else if isCanvasLab {
                space = CanvasSpace(pins:host.workspace.pins)
                space.camera = space.fitted(in:bounds.size,limit:0.7)
                if let id = host.current.focus,let t = space.owner(id) {space.selection = [t.id]}
            } else {
                enabled = true
                objects = [:]
                space = CanvasDocument.migrate(host.workspace.desk,viewport:bounds.size).space
            }
            gridID = loaded?.gridID
            lastLayout = deskMode ? nil : loaded
            history = CanvasHistory()
            backCamera = nil
            editingTool = nil
            focused = space.selected.first?.board.focus ?? host.current.focus
            loadedWorkers.removeAll()
            for tile in space.tiles {
                for id in tile.board.order where host.workspace.session(id) == nil && objects[id] == nil {
                    loadedWorkers[id] = tile
                }
            }
        }
        for (id,obj) in objects where host.workspace.project(obj.project) == nil || host.workspace.session(id) != nil {
            objects[id] = nil
            panels[id]?.removeFromSuperview()
            panels[id] = nil
        }
    }
    func copyDesk(to id:UUID) {
        checkpoint()
        var copy = document
        // Each desk gets its own native panel instances. Session IDs stay unchanged.
        let map = Dictionary(uniqueKeysWithValues:objects.keys.map {($0,UUID())})
        copy.tools = Dictionary(uniqueKeysWithValues:objects.map { (map[$0.key]!,$0.value) })
        for i in copy.space.tiles.indices {
            copy.space.tiles[i].board.remapTools(map)
        }
        documents[key(id)] = copy
        if !host.testing { copy.write(key(id)) }
    }
    func forget(_ id:UUID) {
        let old = key(id)
        if old == deskKey { deskKey = "" }
        for tool in documents[old]?.tools.keys.map({$0}) ?? [] { panels[tool] = nil }
        documents[old] = nil
        if !host.testing {
            UserDefaults.standard.removeObject(forKey:old)
            UserDefaults.standard.removeObject(forKey:old+".verified")
        }
        host.pruneTunnels()
    }
    func reconcileWorkers(_ items:[(id:UUID,leader:UUID?)]) {
        // Feed discovery can finish after the window is shown. Restore a worker
        // only by the original session identity, never by slot or model.
        for item in items {
            guard let tile = loadedWorkers.removeValue(forKey:item.id),space.owner(item.id) == nil else {continue}
            if tile.board.order.count == 1,space.tile(tile.id) == nil {space.tiles.append(tile)}
            else if let base = space.tile(tile.id),Set(base.board.order).isSubset(of:Set(tile.board.order)) {
                var restored = tile.board
                for id in restored.order where id != item.id && !base.board.order.contains(id) { restored.remove(id) }
                space.edit(tile.id) { $0.board = restored }
            }
        }
    }
    func setMode(_ canvas:Bool) {
        guard !isCanvasLab else {return}
        if host.location != .personal { host.show(.personal,animate:false) }
        guard !deskMode, enabled != canvas else {return}
        willShow()
        enabled = canvas
        checkpoint()
        host.show(.personal,animate:false)
    }
    func undoLayout(forward:Bool = false) {
        guard onDesk,drag == nil else {return}
        halt()
        guard history.restore(&space,forward:forward) else {return}
        displaySpace()
    }
    func renameGroup(_ id:UUID) {
        guard let tile = space.tile(id),tile.board.order.count > 1 else {return}
        let field = NSTextField(frame:CGRect(x:0,y:0,width:270,height:26))
        field.stringValue = tile.name ?? ""
        field.placeholderString = L("Название группы", "Group name")
        let alert = NSAlert()
        alert.messageText = L("Название группы", "Group name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle:L("Сохранить", "Save"))
        alert.addButton(withTitle:L("Отмена", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else {return}
        let value = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let before = space
        space.edit(id) { $0.name = value.isEmpty ? nil : String(value.prefix(64)) }
        history.record(before,space)
        displaySpace()
    }
    func reveal(_ id:UUID,force:Bool = false) {
        guard onDesk,let tile = space.owner(id) else {return}
        if deskMode || gridID == tile.id {return}
        leaveGrid(animated:false)
        let r = space.frame(tile,in:bounds.size)
        if !force && bounds.insetBy(dx:4,dy:25).contains(r) {return}
        backCamera = space.camera
        var target = space.camera
        target.center = tile.rect.centerPoint
        if r.width > bounds.width-24 || r.height > bounds.height-64 {
            target = space.fitted(in:bounds.size,only:[tile.id],limit:space.camera.scale)
        }
        fly(target)
    }
    func drop(_ id:UUID,at point:CGPoint?,finish:Bool) {
        guard onDesk else {return}
        overlay.box = nil
        guard let point, bounds.contains(point) else {return}
        if deskMode {dropInGrid(id,at:point,finish:finish);return}
        if gridID != nil {leaveGrid(animated:false)}
        let world = space.camera.world(point,in:bounds.size)
        if !finish {
            let size = space.owner(id)?.rect.size ?? CGSize(width:660,height:412)
            let scale = space.camera.scale
            overlay.box = CGRect(x:point.x-size.width*scale/2,y:point.y-18*scale,
                                 width:size.width*scale,height:size.height*scale)
            return
        }
        if let tile = space.owner(id) {
            let before = space
            if tile.board.order.count > 1 {space.pullOut(id,at:world)}
            else {space.edit(tile.id) { t in t.rect.origin = CGPoint(x:world.x-t.rect.width/2,y:world.y-18) }}
            history.record(before,space)
            focus(id)
        } else if !host.workspace.pins.contains(id) {
            dropped = (id,world)
            togglePin(id)
            dropped = nil
            if space.owner(id) != nil {focus(id)}
        }
    }
}
