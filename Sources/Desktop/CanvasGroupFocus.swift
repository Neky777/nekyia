import AppKit

extension CanvasSpace {
    // The canvas owns the group's identity, layout and world rectangle. Only
    // the projection changes. Native views and divider hit tests use one size.
    func presenting(_ group: UUID?, in size: CGSize) -> CanvasSpace {
        guard let group, var tile = tile(group), tile.board.order.count > 1 else { return self }
        tile.rect = CGRect(origin: .zero, size: size)
        var view = CanvasSpace()
        view.tiles = [tile]
        view.selection = [group]
        view.camera = CanvasCamera(center: tile.rect.centerPoint, scale: 1)
        return view
    }

    func group(at point: CGPoint, in size: CGSize) -> UUID? {
        guard let tile = hit(point, in: size), tile.board.order.count > 1 else { return nil }
        return tile.id
    }

    func shouldOpen(_ id: UUID, scale: CGFloat, in size: CGSize) -> Bool {
        guard let tile = tile(id), tile.board.order.count > 1, size.width > 0, size.height > 0 else { return false }
        let fit = min(size.width / tile.rect.width, size.height / tile.rect.height)
        return scale >= min(1.25, fit * 0.92)
    }
}

struct CanvasZoom {
    let camera: CanvasCamera
    let selection: Set<UUID>
    let grid: UUID?
    let target: UUID?
    var amount: CGFloat = 0
    var switched = false
}

struct GroupTransition {
    let id: UUID
    let from: CGRect
    let to: CGRect
    let started = CACurrentMediaTime()

    func frame(at fraction: CGFloat) -> CGRect {
        let t = 1 - pow(1 - min(1, max(0, fraction)), 3)
        return CGRect(x: from.minX + (to.minX - from.minX) * t,
                      y: from.minY + (to.minY - from.minY) * t,
                      width: from.width + (to.width - from.width) * t,
                      height: from.height + (to.height - from.height) * t)
    }
}

extension CanvasLab {
    var presentation: CanvasSpace {
        guard deskMode else {return space.presenting(gridID,in:bounds.size)}
        return gridView(space)
    }
    func gridView(_ source:CanvasSpace) -> CanvasSpace {
        var result = source
        result.camera = CanvasCamera(center:middle,scale:1)
        if !result.tiles.isEmpty {
            result.tiles[0].rect = bounds
            if let expandedPane,result.members.contains(expandedPane) {
                result.tiles[0].board = Board([expandedPane])
            }
        }
        return result
    }

    func enterGrid(_ id: UUID, returningTo camera: CanvasCamera? = nil) {
        guard onDesk, gridID == nil, drag == nil, let tile = space.tile(id),
              tile.board.order.count > 1, !bounds.isEmpty else { return }
        let from = space.frame(tile, in: bounds.size)
        if let camera { space.camera = camera }
        gridID = id
        space.selection = [id]
        animateGroup(id, from: from, to: bounds)
        // Keep the existing editor or terminal responder when it belongs to
        // this group. A hidden terminal must never keep receiving keystrokes.
        let current = activePane ?? editingTool
        if current.map({tile.board.order.contains($0)}) != true, let next = tile.board.focus {
            endEditing()
            focus(next, select: false)
        }
    }

    func leaveGrid(animated: Bool = true) {
        guard let id = gridID else { return }
        gridID = nil
        if animated, let tile = space.tile(id) {
            animateGroup(id, from: bounds, to: space.frame(tile, in: bounds.size))
        } else {
            halt()
            displaySpace()
        }
    }

    func magnify(_ delta: CGFloat, at p: CGPoint) {
        guard delta.isFinite, drag == nil, onDesk, !spread.tracking else { return }
        if pinch == nil {
            halt()
            pinch = CanvasZoom(camera: space.camera, selection: space.selection, grid: gridID,
                               target: gridID ?? space.group(at: p, in: bounds.size))
        }
        guard var zoom = pinch, !zoom.switched else { return }
        zoom.amount += delta
        pinch = zoom
        // Lock the target for the whole pinch. Its tail must not bounce
        // between the canvas and the grid when the last finger lifts.
        if gridID != nil {
            if zoom.amount <= -0.065 {
                pinch?.switched = true
                leaveGrid()
            }
            return
        }
        let next = space.camera.zoom(to: space.camera.scale * exp(1.6 * delta), around: p, in: bounds.size)
        if let id = zoom.target, zoom.amount >= 0.035, space.shouldOpen(id, scale: next.scale, in: bounds.size) {
            pinch?.switched = true
            enterGrid(id, returningTo: zoom.camera)
        } else {
            space.camera = next
            displaySpace()
        }
    }

    func endZoom(cancelled: Bool = false) {
        guard let zoom = pinch else { return }
        pinch = nil
        if cancelled {
            halt()
            space.camera = zoom.camera
            space.selection = zoom.selection
            gridID = zoom.grid
            displaySpace()
        }
        scheduleSave()
    }
}

// Only an uninterrupted expansion with five moving contacts qualifies.
// Wait for release so a gesture claimed by the system can still cancel.
struct GroupSpread {
    private var initial: [NSObject: CGPoint] = [:]
    private var group: UUID?
    private var armed = false
    private var blocked = false
    var tracking: Bool { group != nil || blocked }

    mutating func update(_ points: [NSObject: CGPoint], over candidate: UUID?, cancelled: Bool) -> UUID? {
        if cancelled || points.count > 5 { blocked = true }
        if points.isEmpty {
            let result = armed && !blocked ? group : nil
            self = GroupSpread()
            return result
        }
        guard !blocked, points.count == 5 else { return nil }
        if group == nil {
            guard let candidate else { blocked = true; return nil }
            initial = points
            group = candidate
            return nil
        }
        guard points.keys == initial.keys else { blocked = true; return nil }
        func center(_ map: [NSObject: CGPoint]) -> CGPoint {
            map.values.reduce(.zero) { CGPoint(x: $0.x + $1.x / 5, y: $0.y + $1.y / 5) }
        }
        let a = center(initial), b = center(points)
        guard hypot(a.x - b.x, a.y - b.y) < 0.14 else { blocked = true; return nil }
        var growth: CGFloat = 0
        var moving = 0
        for (id, start) in initial {
            guard let end = points[id] else { return nil }
            let distance = hypot(end.x - b.x, end.y - b.y) - hypot(start.x - a.x, start.y - a.y)
            growth += distance
            if distance > 0.035 { moving += 1 }
        }
        armed = moving >= 4 && growth > 0.32
        return nil
    }
}

extension CanvasLab {
    func trackSpread(_ event: NSEvent) {
        guard host.options.spreadToUngroup, drag == nil, pendingTouch == nil, selecting == nil else {
            spread = GroupSpread()
            return
        }
        let touches = event.allTouches().filter { $0.type == .indirect }
        guard !touches.isEmpty else { return }
        var points = [NSObject: CGPoint]()
        for touch in touches where !touch.isResting && touch.phase.isSubset(of: .touching) {
            guard let key = touch.identity as? NSObject else { spread = GroupSpread(); return }
            points[key] = touch.normalizedPosition
        }
        guard points.count >= 5 || spread.tracking else { return }
        let point = convert(host.window.mouseLocationOutsideOfEventStream, from: nil)
        let target = bounds.contains(point) ? gridID ?? space.group(at: point, in: bounds.size) : nil
        let cancelled = touches.contains { $0.phase == .cancelled }
        if let id = spread.update(points, over: target, cancelled: cancelled),
           (space.tile(id)?.board.order.count ?? 0) > 1 {
            space.selection = [id]
            ungroup()
        }
    }
}
