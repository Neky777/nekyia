import AppKit
import LabTerm
import WorkspaceKit

struct CanvasDrag {
    enum Kind {
        case pan, marquee(Bool), move, resize(UUID,CanvasEdges), split(UUID,Geometry.Divider), joint(UUID,Board.Joint), pane(UUID,UUID)
    }
    let kind:Kind
    let down:CGPoint
    let start:CanvasSpace
}

extension CanvasLab {
    func cancelInput() {
        pendingTouch = nil
        if let term = selecting {
            selecting = nil
            if let up = NSEvent.mouseEvent(with:.leftMouseUp,location:host.window.mouseLocationOutsideOfEventStream,
                    modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:host.window.windowNumber,
                    context:nil,eventNumber:0,clickCount:1,pressure:0) { term.mouseUp(with:up) }
        }
        drag = nil
        pinch = nil
        spread = GroupSpread()
        holdingSpace = false
        overlay.box = nil
        guides = []
    }
    func shortcut(_ event:NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command,.option,.control,.shift])
        if !isCanvasLab && !onDesk { return false }
        if onDesk && deskMode {
            if flags == [.command] && event.keyCode == 29 {toggleSwitcher();return true}
            if switcher.showing {return switcher.key(event)}
            if flags == [.command,.option], [123,124].contains(event.keyCode) {
                if let next = adjacent(event.keyCode == 123 ? -1 : 1) {goToDesk(next.id)}
                return true
            }
            if [5,24,27,69,78].contains(event.keyCode) {return false}
        }
        if onDesk && !isCanvasLab {
            if !deskMode && flags == [.command,.option] && event.keyCode == 123 { returnToPrevious(); return true }
            if flags == [.command] && event.keyCode == 1,let editor = activeEditor { editor.saveDocument(); return true }
            if flags == [.command] && event.keyCode == 3,let web = focusedBrowser { web.findInPage(); return true }
            if toolOwnsKeyboard && ![24,27,29].contains(event.keyCode) &&
                !(event.keyCode == 36 && space.canUngroup) { return false }
        }
        guard flags == [.command] || flags == [.command,.shift] else { return false }
        switch event.keyCode {
        case 6 where onDesk: undoLayout(forward:flags.contains(.shift))
        case 43 where isCanvasLab: preferences()
        case 19: show(.personal)
        case 2:
            if let id = activeID { togglePin(id) }
        case 27 where onDesk,78 where onDesk: step(inward:false)
        case 24 where onDesk,69 where onDesk: step(inward:true)
        case 29 where onDesk: fit()
        case 36 where onDesk: frameSelection()
        case 5 where onDesk: flags.contains(.shift) ? ungroup() : group()
        case 0 where onDesk && !editing && gridID == nil:
            space.selection = Set(space.tiles.map(\.id))
            displaySpace()
        default: return false
        }
        return true
    }
    func route(_ event:NSEvent) -> Bool {
        if event.type == .keyDown && shortcut(event) { return true }
        guard onDesk else { return false }
        if deskMode {
            if navigate(event) {return true}
            if switcher.showing {return false}
            switch event.type {
            case .magnify,.smartMagnify,.scrollWheel,.otherMouseDown,.otherMouseDragged,.otherMouseUp: return false
            case .gesture: return false
            default:break
            }
        }
        if event.type == .flagsChanged {
            showRelations(event.modifierFlags.intersection([.command,.shift,.option,.control]) == [.option])
            return false
        }
        switch event.type {
        case .gesture:
            trackSpread(event)
            return false
        case .keyDown:
            if toolOwnsKeyboard && drag == nil {return false}
            if event.keyCode == 53 {
                if let drag {
                    space = drag.start
                    cancelInput()
                    displaySpace()
                    return true
                }
                if !deskMode && !editing && gridID != nil { leaveGrid(); return true }
                if !editing && backCamera != nil {returnToPrevious();return true}
                if !deskMode && !editing { space.selection = []; displaySpace(); return true }
            }
            if !editing && !event.modifierFlags.contains(.command) {
                if !deskMode && event.keyCode == 49 && gridID == nil { holdingSpace = true; return true }
                if event.keyCode == 36, let id = space.selected.last?.board.focus { focus(id); return true }
            }
            return false
        case .keyUp:
            if event.keyCode == 49 && holdingSpace { holdingSpace = false; return true }
            return false
        case .endGesture:
            if pinch != nil { endZoom(); return true }
            return false
        case .magnify,.smartMagnify,.scrollWheel,.leftMouseDown,.leftMouseUp,.leftMouseDragged,
             .otherMouseDown,.otherMouseDragged,.otherMouseUp,.mouseMoved,.rightMouseDown: break
        default: return false
        }
        // Apply the same trackpad threshold here and in tiled terminals.
        if event.type == .leftMouseUp || event.type == .leftMouseDragged {
            if let pending = pendingTouch {
                let contacts = host.window.prismInput.contacts
                if event.type == .leftMouseDragged, host.options.threeFingerMove,
                   !contacts.hasThree(event), contacts.awaitingDrag(from:pending.event,to:event) { return true }
                pendingTouch = nil
                guard let tile = space.tile(pending.tile), let term = host.root.stage.terminal(pending.id)?.term else { return true }
                if event.type == .leftMouseDragged && (host.options.threeFingerMove && host.window.prismInput.contacts.hasThree(event)) {
                    let kind:CanvasDrag.Kind = tile.board.order.count == 1 ? .move : .pane(tile.id,pending.id)
                    drag = CanvasDrag(kind:kind,down:convert(pending.event.locationInWindow,from:nil),start:space)
                } else {
                    selecting = term
                    term.mouseDown(with:pending.event)
                }
            }
            if let term = selecting {
                if event.type == .leftMouseUp { selecting = nil; term.mouseUp(with:event) }
                else { term.mouseDragged(with:event) }
                return true
            }
        }
        let p = convert(event.locationInWindow,from:nil)
        guard drag != nil || pinch != nil || bounds.contains(p) else { return false }
        if event.type == .leftMouseDown,let tag = overlay.badge(at:p) {
            focus(tag);reveal(tag,force:true);return true
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            endZoom()
            finishGroupAnimation()
        }
        if event.type == .scrollWheel, pinch != nil,
           !event.modifierFlags.contains(.command), event.phase.contains(.ended) { endZoom() }
        let item = presentation.hit(p,in:bounds.size)
        if drag == nil,let tile = item,let id = tool(at:p,in:tile) {
            if event.type == .scrollWheel && !event.modifierFlags.contains(.option) && !event.modifierFlags.contains(.command) { return false }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                let menu = event.type == .rightMouseDown && event.modifierFlags.contains(.option)
                let triple = host.options.threeFingerMove && host.window.prismInput.contacts.hasThree(event)
                let handle = deskMode && event.type == .leftMouseDown && event.modifierFlags.contains(.shift) &&
                    tile.cells.contains { $0.0 == id && p.y < $0.1.minY+32 }
                if !holdingSpace && !menu && !triple && !handle {
                    // Leave standard Shift-click text selection to the editor.
                    selectTool(id)
                    return false
                }
            }
        }
        switch event.type {
        case .magnify:
            magnify(event.magnification,at:p)
            if event.phase.contains(.cancelled) || event.phase.contains(.ended) {
                endZoom(cancelled:event.phase.contains(.cancelled))
            }
            return true
        case .smartMagnify:
            if let item { space.selection = [item.id]; frameSelection() } else { fit() }
            return true
        case .scrollWheel:
            if pinch != nil && !event.modifierFlags.contains(.command) { endZoom() }
            guard drag == nil else { return true }
            let units:CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
            let dx = units*event.scrollingDeltaX, dy = units*event.scrollingDeltaY
            if event.modifierFlags.contains(.command) {
                if event.momentumPhase.isEmpty {
                    magnify(0.003*dy,at:p)
                    if event.phase.isEmpty || event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                        endZoom(cancelled:event.phase.contains(.cancelled))
                    }
                }
            } else {
                if gridID != nil {return false}
                if !holdingSpace && !event.modifierFlags.contains(.option), let item,
                   let id = activePane, item.board.order.contains(id), let pane = host.root.stage.terminal(id),
                   pane.term.bounds.contains(pane.term.convert(event.locationInWindow,from:nil)) { return false }
                halt()
                space.camera = space.camera.translated(by:CGPoint(x:dx,y:dy))
                displaySpace()
            }
            return true
        case .mouseMoved:
            guard let item else { NSCursor.arrow.set(); return false }
            if deskMode && expandedPane == nil {
                let cuts = item.board.dividers(bounds.size)
                if Board.joints(cuts).contains(where:{$0.hitBox.contains(p)}) {NSCursor.openHand.set();return true}
                if let (axis,_) = cuts.first(where:{$0.1.contains(p)}) {
                    switch axis {
                    case .column: NSCursor.resizeLeftRight.set()
                    case .row: NSCursor.resizeUpDown.set()
                    }
                    return true
                }
            }
            if gridID != nil {return false}
            let r = space.frame(item,in:bounds.size)
            let edge = edges(at:p,rect:r)
            if edge.contains(.left) || edge.contains(.right) { NSCursor.resizeLeftRight.set(); return true }
            if edge.contains(.top) || edge.contains(.bottom) { NSCursor.resizeUpDown.set(); return true }
            if p.y < r.minY { NSCursor.openHand.set(); return true }
            return false
        case .leftMouseDown,.otherMouseDown,.rightMouseDown:
            halt()
            return press(event,p,item)
        case .leftMouseDragged,.otherMouseDragged:
            guard let drag else { return false }
            updateDrag(drag,to:p,snap:!event.modifierFlags.contains(.option),commit:false)
            return true
        case .leftMouseUp,.otherMouseUp:
            guard let drag else { return false }
            updateDrag(drag,to:p,snap:!event.modifierFlags.contains(.option),commit:true)
            self.drag = nil
            guides = []
            history.record(drag.start,space)
            overlay.box = nil
            NSCursor.arrow.set()
            if deskMode,case let .pane(_,source) = drag.kind {focus(source)}
            else {displaySpace()}
            return true
        default: return false
        }
    }
    private func edges(at p:CGPoint,rect:CGRect) -> CanvasEdges {
        var result:CanvasEdges = []
        guard p.y >= rect.minY-5 else { return [] }
        if abs(p.x-rect.minX) <= 6 { result.insert(.left) }
        if abs(p.x-rect.maxX) <= 6 { result.insert(.right) }
        if abs(p.y-rect.minY) <= 5 { result.insert(.top) }
        if abs(p.y-rect.maxY) <= 6 { result.insert(.bottom) }
        return result
    }
    private func press(_ event:NSEvent,_ p:CGPoint,_ tile:CanvasTile?) -> Bool {
        func start(_ kind:CanvasDrag.Kind) -> Bool {
            drag = CanvasDrag(kind:kind,down:p,start:space)
            displaySpace()
            return true
        }
        let shift = event.modifierFlags.contains(.shift)
        if event.type == .otherMouseDown || holdingSpace { return gridID == nil && start(.pan) }
        guard let tile else {
            if deskMode && event.type != .rightMouseDown {return false}
            if event.type == .rightMouseDown { NSMenu.popUpContextMenu(pinMenu(),with:event,for:self); return true }
            endEditing()
            if !shift { space.selection.removeAll() }
            return start(.marquee(shift))
        }
        let view = presentation
        let rect = view.frame(tile,in:bounds.size)
        let header = p.y < rect.minY-5
        let world = view.camera.world(p,in:bounds.size)
        let pane = tile.cells.first { $0.1.contains(world) }?.0
        let id = pane ?? tile.board.focus ?? tile.board.order[0]
        if event.type == .rightMouseDown || (header && p.x >= rect.maxX-28) {
            if !space.selection.contains(tile.id) { space.selection = [tile.id] }
            displaySpace()
            let menu = !isCanvasLab && host.workspace.owner(id) != nil ? host.sessionMenu(id) : terminalMenu(id)
            NSMenu.popUpContextMenu(menu,with:event,for:self)
            return true
        }
        if (shift && header) || (header && event.modifierFlags.contains(.command)) {
            if space.selection.contains(tile.id) { space.selection.remove(tile.id) }
            else { space.selection.insert(tile.id) }
            endEditing()
            displaySpace()
            return true
        }
        if !space.selection.contains(tile.id) { space.selection = [tile.id] }
        if gridID == nil {space.raiseSelection()}
        let edge:CanvasEdges = gridID == nil ? edges(at:p,rect:rect) : []
        if !edge.isEmpty { return start(.resize(tile.id,edge)) }
        if header {
            endEditing()
            if event.clickCount >= 2 { space.selection = [tile.id]; frameSelection(); return true }
            return start(.move)
        }
        let relative = CGPoint(x:world.x-tile.rect.minX,y:world.y-tile.rect.minY)
        let cuts = tile.board.dividers(tile.rect.size)
        if deskMode,let joint = Board.joints(cuts).first(where:{$0.hitBox.contains(relative)}) {
            NSCursor.closedHand.set()
            return start(.joint(tile.id,joint))
        }
        if let cut = cuts.first(where:{ $0.1.contains(relative) }) {
            return start(.split(tile.id,cut.0))
        }
        if shift || (host.options.threeFingerMove && host.window.prismInput.contacts.hasThree(event)) {
            if tile.board.order.count > 1, let pane { return start(.pane(tile.id,pane)) }
            return start(.move)
        }
        // Buttons and scroll bars keep their standard AppKit tracking loop.
        var hit = host.root.hitTest(event.locationInWindow)
        while let view = hit {
            if view is NSButton || view is NSScroller { return false }
            if view is SessionView { break }
            hit = view.superview
        }
        focus(id)
        guard let term = host.root.stage.terminal(id)?.term,
              term.bounds.contains(term.convert(event.locationInWindow,from:nil)) else { return true }
        if event.type == .leftMouseDown, event.clickCount <= 1,
           event.subtype == .touch || host.window.prismInput.contacts.count > 0,
           event.modifierFlags.intersection([.command,.option,.shift,.control]).isEmpty,
           (!term.reportsMouse || host.options.threeFingerMove) {
            pendingTouch = (id,tile.id,event)
            return true
        }
        return false
    }
    private func updateDrag(_ drag:CanvasDrag,to p:CGPoint,snap:Bool,commit:Bool) {
        let diff = CGPoint(x:p.x-drag.down.x,y:p.y-drag.down.y)
        if hypot(diff.x,diff.y) < 2 && commit { space = drag.start; return }
        let view = deskMode ? gridView(drag.start) : drag.start.presenting(gridID,in:bounds.size)
        let zoom = view.camera.scale
        let delta = CGPoint(x:diff.x/zoom,y:diff.y/zoom)
        let world = view.camera.world(p,in:bounds.size)
        space = drag.start
        switch drag.kind {
        case .pan: space.camera = space.camera.translated(by:diff)
        case .marquee(let append):
            let box = CGRect(x:drag.down.x,y:drag.down.y,width:diff.x,height:diff.y).standardized
            overlay.box = box
            let ids = space.marquee(box,in:bounds.size)
            space.selection = append ? space.selection.union(ids) : ids
        case .move:
            if deskMode {return}
            space.moveSelected(delta,snap:snap)
            guides = snap && !commit ? space.alignmentGuides() : []
        case .resize(let key,let edge):
            guard let tile = space.tile(key) else { return }
            let next = edge.resize(tile.rect,delta:delta,minimum:tile.minimum)
            if commit { space.edit(key) { $0.rect = next } }
            else { overlay.box = CGRect(origin:space.camera.point(next.origin,in:bounds.size),
                                         size:CGSize(width:next.width*zoom,height:next.height*zoom)) }
        case .joint(let key,let joint):
            guard let rect = view.tile(key)?.rect else {return}
            space.edit(key) { $0.board.resizeJoint(joint,delta:delta,size:rect.size) }
        case .split(let key,let handle):
            guard let rect = view.tile(key)?.rect else {return}
            space.edit(key) { tile in
                let pt = CGPoint(x:world.x-rect.minX,y:world.y-rect.minY)
                tile.board.resize(handle,point:pt,size:rect.size)
            }
        case .pane(let key,let id):
            guard let tile = view.tile(key) else { return }
            if let target = tile.cells.first(where:{ $0.1.contains(world) }) {
                if let zone = DropZone.at(world,in:target.1),target.0 != id {
                    var board = tile.board
                    board.place(id,at:zone,of:target.0)
                    if commit { space.edit(key) { $0.board = board } }
                    else if let cell = board.frames(tile.rect.size).first(where: { $0.0 == id })?.1 {
                        let r = cell.offsetBy(dx:tile.rect.minX,dy:tile.rect.minY)
                        overlay.box = CGRect(origin:view.camera.point(r.origin,in:bounds.size),
                                             size:CGSize(width:r.width*zoom,height:r.height*zoom))
                    }
                } else { overlay.box = nil }
            } else if gridID == nil && !tile.rect.contains(world) {
                if commit { space.pullOut(id,at:world) }
                else { overlay.box = CGRect(x:p.x-90,y:p.y-15,width:180,height:105) }
            }
        }
        displaySpace()
        if commit, deskMode, case .pane = drag.kind, let old = view.tiles.first {
            settleGrid(from:old)
        }
    }
}
