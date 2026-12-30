import AppKit

extension Workspace {
    // Validate both ends before changing either desk. A second pin can already
    // point at the same live PTY; moving into that desk simply removes one pin.
    mutating func transferPin(_ id:UUID, from source:UUID, to target:UUID) -> Bool {
        guard source != target, desks.contains(where:{$0.id == source && $0.pins.contains(id)}),
              let other = desks.first(where:{$0.id == target}), owner(id) != nil else {return false}
        var next = self
        if !other.pins.contains(id) {
            guard other.pins.count < Board.capacity else {return false}
            if target == desk.id {next.pin(id)}
            else if !next.toggleDeskPin(id,on:target) {return false}
        }
        if source == desk.id {next.unpin(id)}
        else if !next.toggleDeskPin(id,on:source) {return false}
        guard next.valid else {return false}
        self = next
        return true
    }
}

extension CanvasLab {
    func deskSnapshot(_ desk:NamedDesk) -> CanvasDocument {
        if desk.id == host.workspace.desk.id {return document}
        var doc = readDesk(desk)
        let known = Set(desk.pins).union(doc.tools.keys)
        let workers = doc.space.members.filter { !known.contains($0) && host.workspace.session($0) == nil }
        doc.space.syncGrid(pins:desk.pins + doc.tools.keys,workers:workers.map{($0,nil)})
        return doc
    }

    @discardableResult func transfer(_ id:UUID, from source:UUID, to target:UUID) -> Bool {
        let desks = host.workspace.desks
        guard source != target, let a = desks.first(where:{$0.id == source}),
              let b = desks.first(where:{$0.id == target}) else { return false }
        var from = deskSnapshot(a), to = deskSnapshot(b)
        guard from.space.owner(id) != nil else {return false}
        var workspace = host.workspace
        var choices = host.deskWorkers
        if let tool = from.tools.removeValue(forKey:id) {
            guard to.tools.count < 48, !to.tools.values.contains(tool) else {return false}
            to.tools[id] = tool
        } else if workspace.session(id) != nil {
            guard workspace.transferPin(id,from:source,to:target) else {return false}
        } else {
            guard let project = workerIDs.first(where:{$0.id == id})?.project ??
                host.feeds.first(where:{$0.value.jobs.contains(where:{$0.workerID == id})})?.key else {return false}
            choices.set(false,worker:id,project:project,desk:source)
            choices.set(true,worker:id,project:project,desk:target)
        }
        from.space.remove(id)
        if to.space.owner(id) == nil { to.space.syncGrid(pins:to.space.members+[id],workers:[]) }
        guard from.valid,to.valid else {return false}
        willShow()
        host.workspace = workspace
        host.deskWorkers = choices
        host.saveWorkerChoices()
        for (key,doc) in [(key(source),from),(key(target),to)] {
            documents[key] = doc
            if !host.testing {doc.write(key)}
        }
        deskKey = ""
        host.show(.personal,animate:false)
        return true
    }

    func moveMenu(_ id:UUID) -> NSMenu {
        let result = NSMenu()
        let current = host.workspace.desk.id
        for desk in host.workspace.orderedDesks where desk.id != current {
            result.addItem(Item(desk.displayName) { [weak self] in
                guard let self else {return}
                if !transfer(id,from:current,to:desk.id) {host.info(L("Окно осталось на месте. Проверь, есть ли место на столе и не открыт ли там этот инструмент.", "The pane stayed in place. Check for free space or an existing copy of this tool on the other desk."))}
            })
        }
        return result
    }
}
