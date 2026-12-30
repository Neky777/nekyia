import AppKit
import WorkspaceKit

// The hover indicator must never intercept the press on the divider beneath it.
private final class DividerLine: Surface {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class Stage: Surface {
    weak var host: Host?
    var board = Board()
    private var liveKey:String?
    private var arrangements:[String:Board] = [:]
    private var combined:Board?
    var hasWorkers:Bool { liveKey != nil }
    private var committed:Board { combined ?? host?.current ?? board }
    func container(_ id:UUID) -> NSView? {
        if let normal = host?.windows[id] { return normal }
        return host?.root.workers.container(id)
    }
    func terminal(_ id:UUID) -> SessionView? { host?.windows[id] ?? host?.root.workers.liveTerminal(id) }
    func resetLiveLayout() {
        guard let key = liveKey else {return}
        arrangements[key] = nil
        if host?.testing == false {UserDefaults.standard.removeObject(forKey:key)}
        combined = nil
    }
    private func commitLive(_ next:Board) {
        guard let key = liveKey, next.validGrid, next.zoom == nil else {return}
        arrangements[key] = next
        combined = next
        if host?.testing == false, let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data,forKey:key)
        }
    }
    func syncLive(_ host:Host, workers:[UUID], zoom:UUID?) {
        let base = host.current
        let scope:String
        switch host.location {
        case .personal:scope = "desk." + host.workspace.desk.id.uuidString
        case .project(let id):scope = "project." + id.uuidString
        case .overview:scope = "overview"
        }
        let key = "Prism.teamGrid." + scope
        var next = base
        if !workers.isEmpty {
            let ids = base.displayed + workers
            var saved = arrangements[key]
            if saved == nil, !host.testing, let data = UserDefaults.standard.data(forKey:key) {
                saved = try? JSONDecoder().decode(Board.self,from:data)
            }
            if let saved, saved.validGrid, saved.zoom == nil, saved.hidden.isEmpty, Set(ids) == Set(saved.order) {
                next = saved
            } else { next = Board(displayed:base,workers:workers) }
            if let zoom { next.expand(zoom) }
        }
        let newKey = workers.isEmpty ? nil : key
        if drag != nil && newKey == liveKey && committed == next {return}
        let topologyChanged = newKey != liveKey || Set(board.displayed) != Set(next.displayed)
        if topologyChanged {
            host.window.prismInput.cancel()
        }
        clearDrag()
        liveKey = newKey
        combined = newKey == nil ? nil : next
        board = next
        if topologyChanged && host.options.paneTitles == .split { host.updatePaneTitles() }
        for id in base.displayed where !(host.windows[id]?.superview is GraphLeadContainer) { host.windows[id]?.isHidden = !next.displayed.contains(id) }
        needsLayout = true
    }
    private let landing = DividerLine()
    private let cut = DividerLine()
    var landingFrame: CGRect? { landing.superview == nil ? nil : landing.frame }

    func clearLanding() {
        landing.removeFromSuperview()
        cut.removeFromSuperview()
    }
    // Use the final footprint, including space reclaimed from the original
    // slot. No PTY is resized until the user actually drops the pane.
    func previewLanding(_ from: UUID, _ to: UUID, zone: DropZone) {
        var next = board
        next.place(from,at:zone,of:to)
        guard let frame = frames(for:next).first(where:{ $0.0 == from })?.1 else {
            clearLanding()
            return
        }
        if landing.superview == nil {
            landing.layer?.backgroundColor = NSColor(white:1,alpha:0.105).cgColor
            addSubview(landing,positioned:.above,relativeTo:nil)
        }
        landing.frame = frame
        guard zone != .center else { cut.removeFromSuperview(); return }
        if cut.superview == nil {
            cut.layer?.backgroundColor = NSColor(white:1,alpha:0.72).cgColor
            addSubview(cut,positioned:.above,relativeTo:nil)
        }
        let offset = Geometry.gutter/2
        if zone.across {
            let x = zone.before ? frame.maxX+offset : frame.minX-offset
            cut.frame = CGRect(x:x-1,y:frame.minY,width:2,height:frame.height)
        } else {
            let y = zone.before ? frame.maxY+offset : frame.minY-offset
            cut.frame = CGRect(x:frame.minX,y:y-1,width:frame.width,height:2)
        }
    }

    func placeLive(_ from:UUID,_ to:UUID,zone:DropZone) {
        guard hasWorkers, board.zoom == nil, board.displayed.contains(from),board.displayed.contains(to) else {return}
        let old = board.frames(bounds.size)
        board.place(from,at:zone,of:to)
        commitLive(board)
        needsLayout = true
        layoutSubtreeIfNeeded()
        settlePanes(from:Dictionary(uniqueKeysWithValues:old))
        if let term = terminal(from)?.term {window?.makeFirstResponder(term)}
    }
    func settlePanes(from old:[UUID:CGRect]) {
        guard !stacked else {return}
        PrismMotion.rearrange(in:self,board:board,previous:old,pane:container)
    }
    private struct Drag {
        let original: Board
        let handle: Geometry.Divider
        let anchor: CGFloat
        var joint: Board.Joint?
        var origin: CGPoint?
        var edge: Board.Edge?
        var lastPoint: CGPoint?
    }
    private var drag: Drag?
    private let line = DividerLine(1.5)
    var isResizing: Bool { drag != nil }
    private var tracking: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func layout() {
        super.layout()
        guard host != nil, host?.window?.canvas?.onDesk != true, bounds.width > 0, bounds.height > 0 else { return }
        for (id, frame) in frames {
            guard let pane = container(id), !(pane.superview is GraphLeadContainer), pane.frame != frame else { continue }
            pane.frame = frame
        }
        if isPrism { needsDisplay = true }
        host?.root.updateShadows()
        host?.root.refreshFocusLight()
        window?.invalidateCursorRects(for: self)
    }
    // Temporary reflow for a narrow strip beside the browser. Returning to
    // full width restores the original cuts without persisting a layout edit.
    private func needsStack(_ grid: Board) -> Bool {
        grid.zoom == nil && grid.visible.count > 1 &&
        bounds.height / CGFloat(grid.visible.count) >= Geometry.minHeight &&
        grid.frames(bounds.size).contains { $0.1.width < 148 }
    }
    private var stacked: Bool { needsStack(board) }
    private var frames: [(UUID, CGRect)] { frames(for:board) }
    private func frames(for grid: Board) -> [(UUID, CGRect)] {
        guard needsStack(grid) else { return grid.frames(bounds.size) }
        let stack = Geometry(x:[0,1], y:[Geometry.evenCuts(grid.visible.count)])
        return Array(zip(grid.visible, stack.frames(size:bounds.size)))
    }
    private var splits: [(Geometry.Divider,CGRect)] { stacked ? [] : board.dividers(bounds.size) }
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        guard isPrism else { return }
        let pixel = 1/max(1,window?.backingScaleFactor ?? 1)
        NSColor(white:0.23,alpha:1).setFill()
        if !isCanvasLab && !stacked {
            PrismChrome.drawGrid(splits,in:bounds)
            return
        }
        if stacked {
            for (_,rect) in frames.dropFirst() {
                CGRect(x:4,y:floor(rect.minY-4),width:max(1,bounds.width-8),height:pixel).fill()
            }
        }
        for (edge,r) in splits {
            switch edge {
            case .column: CGRect(x:floor(r.midX),y:r.minY+4,width:pixel,height:max(1,r.height-8)).fill()
            case .row: CGRect(x:r.minX+4,y:floor(r.midY),width:max(1,r.width-8),height:pixel).fill()
            }
        }
    }
    override func resetCursorRects() {
        for (edge,r) in splits {
            switch edge {
            case .column: addCursorRect(r, cursor: .resizeLeftRight)
            case .row: addCursorRect(r, cursor: .resizeUpDown)
            }
        }
        if isPrism && !isCanvasLab {
            for joint in Board.joints(splits) { addCursorRect(joint.hitBox,cursor:.openHand) }
        }
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        super.updateTrackingAreas()
        tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited,.inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    private func highlight(_ split: (Geometry.Divider, CGRect)?) {
        guard let (edge,rect) = split else { line.removeFromSuperview(); return }
        if line.superview == nil { addSubview(line) }
        line.layer?.backgroundColor = host?.paint.accent.withAlphaComponent(drag == nil ? 0.48 : 0.9).cgColor
        switch edge {
        case .column: line.frame = rect.insetBy(dx: 2.5, dy: max(4,rect.height/2 - 38))
        case .row: line.frame = rect.insetBy(dx: max(4,rect.width/2 - 38), dy: 2.5)
        }
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        highlight(splits.first { $0.1.contains(p) })
    }
    override func mouseExited(with event: NSEvent) { highlight(nil) }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isPrism, !isCanvasLab, let joint = Board.joints(splits).first(where:{$0.hitBox.contains(p)}),
           let first = joint.handles.first {
            if event.clickCount == 2 {host?.arrange();return}
            drag = Drag(original:committed, handle:first, anchor:0, joint:joint, origin:p)
            highlight(nil)
            return
        }
        guard let hit = splits.first(where: { $0.1.contains(p) }) else { return }
        if event.clickCount == 2 { host?.arrange(); return }
        let offset: CGFloat
        switch hit.0 {
        case .column: offset = p.x - hit.1.midX
        case .row: offset = p.y - hit.1.midY
        }
        drag = Drag(original: committed, handle: hit.0, anchor: offset)
        highlight(hit)
    }

    // Always resize the board as it was on mouse-down. A snapped divider no
    // longer exists in the preview, but can still be dragged back into place.
    private func preview(_ event: NSEvent) {
        guard let drag else { return }
        var point = convert(event.locationInWindow, from: nil)
        if let joint = drag.joint, let origin = drag.origin {
            var next = drag.original
            next.resizeJoint(joint,delta:CGPoint(x:point.x-origin.x,y:point.y-origin.y),size:bounds.size)
            self.drag?.lastPoint = point
            if next != board {board = next;needsLayout = true}
            return
        }
        switch drag.handle {
        case .column: point.x -= drag.anchor
        case .row: point.y -= drag.anchor
        }
        guard point != drag.lastPoint else { return }
        self.drag?.lastPoint = point
        var next = drag.original
        let edge = next.resize(drag.handle, point: point, size: bounds.size, retaining: drag.edge)
        self.drag?.edge = edge
        guard next != board else { return }
        let transition = edge != drag.edge
        let old = transition ? board.frames(bounds.size) : []
        board = next
        needsLayout = true
        if transition {
            layoutSubtreeIfNeeded()
            for (id, frame) in old {
                guard let pane = container(id), pane.frame.minX != frame.minX else { continue }
                glide(pane, by: CGPoint(x: frame.midX-pane.frame.midX, y: frame.midY-pane.frame.midY))
            }
        }
        if let edge, case let .row(c, _) = drag.handle {
            let width = bounds.width + Geometry.gutter
            let rect = CGRect(x: board.geometry.x[c] * width, y: edge == .top ? 0 : bounds.height - 8,
                              width: (board.geometry.x[c+1] - board.geometry.x[c]) * width - Geometry.gutter, height: 8)
            highlight((drag.handle, rect))
        } else {
            highlight(splits.first { $0.0 == drag.handle })
        }
    }
    override func mouseDragged(with event: NSEvent) { preview(event) }
    func clearDrag() {
        if drag != nil { board = committed; needsLayout = true }
        drag = nil
        highlight(nil)
    }
    override func mouseUp(with event: NSEvent) {
        defer { clearDrag() }
        guard let host, let drag, drag.lastPoint != nil, committed == drag.original else { return }
        preview(event)
        guard board != drag.original else { return }
        if hasWorkers { commitLive(board); return }
        guard board.valid else {return}
        host.workspace.edit(host.location) { $0 = board }
        host.save()
    }
}
