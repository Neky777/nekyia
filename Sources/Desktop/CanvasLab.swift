import AppKit
import QuartzCore
import LabTerm

// In the standalone lab the canvas is the personal desk. Projects still use
// Stage. SessionView instances move between the two parents; a change of view
// never creates another PTY, reader or input channel.
final class CanvasLab: Surface {
    unowned let host: Host
    let bar = CanvasBar()
    let overlay = CanvasOverlay()
    private lazy var blankDesk: Surface = {
        let view = Surface()
        FlowInk.empty(view,host:host,overview:false,mark:nil)
        return view
    }()
    let testProject:UUID
    let testLeader:UUID
    let fixture = CanvasWorkerFixture()
    var space:CanvasSpace
    var enabled = true
    var documents = [String:CanvasDocument]()
    var deskKey = ""
    var history = CanvasHistory()
    var objects = [UUID:CanvasObject]()
    var panels = [UUID:NSView]()
    var toolFrames = [UUID:DeskToolFrame]()
    var pendingSave:DispatchWorkItem?
    var backCamera:CanvasCamera?
    var showLinks = false
    var guides:[CanvasGuide] = []
    var changesBlocked = false
    var firstFocus:UUID?
    var pinToReveal = [UUID:UUID]()
    var dropped:(UUID,CGPoint)?
    var editingTool:UUID?
    private struct ToolInput {
        let id:UUID
        let area:Browser.InputArea?
        weak var responder:NSView?
    }
    private var lastToolInput:ToolInput?
    private var lastToolDesk = ""
    var loadedWorkers = [UUID:CanvasTile]()
    var restoring = false
    var lastLayout:CanvasDocument?
    private var cards = [UUID:CanvasTileView]()
    private var switching = false
    private var installed = false
    private var updating = false
    private var lastSplitTitles:Bool?
    private var link:CADisplayLink?
    private var flight:(start:CFTimeInterval,from:CanvasCamera,to:CanvasCamera)?
    var drag:CanvasDrag?
    var pendingTouch:(id:UUID, tile:UUID, event:NSEvent)?
    weak var selecting:InputTerminal?
    var pinch:CanvasZoom?
    var gridID:UUID?
    var expandedPane:UUID?
    lazy var switcher = DeskSwitcher(self)
    var navigation = DeskNavigation()
    var spread = GroupSpread()
    private var transition:GroupTransition?
    private var transitionFrame:CGRect?
    var holdingSpace = false
    var focused:UUID?
    var onDesk:Bool { enabled && host.location == .personal }
    var editing:Bool { host.window.firstResponder is InputTerminal }
    var middle:CGPoint { CGPoint(x:bounds.midX,y:bounds.midY) }
    var workerIDs:[(id:UUID,project:UUID)] { host.root.workers.liveIDs }
    var activePane:UUID? { (host.window.firstResponder as? InputTerminal)?.pane?.id }
    var activeID:UUID? {
        if !onDesk { return activePane ?? host.current.focus }
        guard space.selection.count == 1 else { return nil }
        return space.selected.first?.board.focus
    }

    init(host:Host) {
        self.host = host
        testProject = host.workspace.projects.first?.id ?? UUID()
        testLeader = host.workspace.projects.first?.sessions.first?.id ?? UUID()
        space = CanvasSpace(pins:host.workspace.pins)
        super.init()
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white:deskMode ? 0 : 0.035,alpha:1).cgColor
        if deskMode && !isCanvasLab { Quartet.framePanel(self) }
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Мой стол", "My Desk"))
        allowedTouchTypes.insert(.indirect)
    }
    required init?(coder:NSCoder) { fatalError() }
    override var acceptsFirstResponder:Bool { true }
    override var mouseDownCanMoveWindow:Bool { false }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }

    func install() {
        if isCanvasLab && CommandLine.arguments.dropFirst().first != "--check-canvas" {
            host.options.automaticWorkers = UserDefaults.standard.object(forKey:WorkspacePreferences.workerKey) as? Bool ?? true
        }
        if !host.testing,let data = UserDefaults.standard.data(forKey:Host.workerChoiceKey),
           let saved = try? JSONDecoder().decode(CanvasWorkers.self,from:data) { host.deskWorkers = saved }
        bar.install(self)
        host.root.add(self,bar)
        if deskMode {host.root.addSubview(host.root.focusLight,positioned:.above,relativeTo:bar)}
        addSubview(overlay)
        if isCanvasLab { installMenu() }
        position(over:host.root.stage.frame,bar:host.root.bar.frame)
        installed = true
        prepare()
        if !isCanvasLab { host.show(host.location,animate:false) }
        else { didShow() }
    }
    func refreshGridAppearance() {
        if deskMode {Quartet.framePanel(self)}
        bar.needsLayout = true
        for card in cards.values { card.refreshGridAppearance() }
    }
    func position(over rect:CGRect,bar barFrame:CGRect) {
        bar.frame = barFrame
        guard frame != rect else { return }
        if transition != nil { halt() }
        frame = rect
        overlay.frame = bounds
        if installed && !switching { displaySpace() }
    }
    func title(_ id:UUID) -> String {
        if let object = objects[id] {
            let name = object.path.map { ($0 as NSString).lastPathComponent } ?? object.kind.title
            return (host.workspace.project(object.project)?.title ?? "") + "   /   " + name + (isEdited(id) ? "  •" : "")
        }
        guard let p = host.workspace.owner(id), let session = host.workspace.session(id)
        else {
            for feed in host.feeds.values {
                if let name = feed.jobs.first(where: { $0.workerID == id })?.title { return name }
            }
            return L("Исполнитель · zsh", "Worker · zsh")
        }
        let agent = session.kind == .zsh ? session.title : session.kind.title
        return p.title + "   /   " + agent
    }
    private func toolInput(_ responder:NSResponder? = nil, tool id:UUID? = nil) -> ToolInput? {
        guard let id = id ?? editingTool, let panel = panels[id], objects[id] != nil,
              let view = (responder ?? host.window.firstResponder) as? NSView else { return nil }
        if let browser = panel as? Browser {
            guard browser.window === host.window, let area = browser.inputArea else { return nil }
            return ToolInput(id:id, area:area, responder:view)
        }
        guard view === panel || view.isDescendant(of:panel) else { return nil }
        return ToolInput(id:id, area:nil, responder:view)
    }
    private func rememberToolInput() {
        if let input = toolInput() {
            lastToolInput = input
            lastToolDesk = deskKey
        } else { clearToolInput() }
    }
    private func clearToolInput() {
        lastToolInput = nil
        lastToolDesk = ""
    }
    @discardableResult
    private func restoreToolInput(_ saved:ToolInput, in panel:NSView) -> Bool {
        guard panel.superview != nil, panel.window === host.window, !panel.isHiddenOrHasHiddenAncestor else { return false }
        if let browser = panel as? Browser {
            guard let area = saved.area else { return false }
            return browser.restoreInput(area)
        }
        if let view = saved.responder, view.window === host.window, view === panel || view.isDescendant(of:panel),
           host.window.makeFirstResponder(view) { return true }
        return false
    }
    @discardableResult
    private func restoreRememberedToolInput() -> Bool {
        guard let saved = lastToolInput, lastToolDesk == deskKey, saved.id == editingTool,
              objects[saved.id] != nil, space.owner(saved.id) != nil,
              let panel = panels[saved.id] else { clearToolInput(); return false }
        if restoreToolInput(saved, in:panel) { return true }
        clearToolInput()
        return false
    }
    func willShow() {
        if switching {return}
        switching = true
        switcher.dismiss()
        expandedPane = nil
        checkpoint()
        halt()
        cancelInput()
        if onDesk {
            rememberToolInput()
            if let id = activePane { focused = id }
            _ = host.window.makeFirstResponder(nil)
            for id in objects.keys { (toolFrames[id] ?? panels[id])?.removeFromSuperview() }
            for id in space.members {
                if let view = host.root.stage.container(id), view.superview !== host.root.stage {
                    host.root.stage.addSubview(view)
                }
            }
        }
    }
    func didShow() {
        switching = false
        isHidden = !onDesk
        bar.isHidden = !onDesk && !isCanvasLab
        host.root.bar.isHidden = !bar.isHidden
        if onDesk {
            host.root.stage.isHidden = true
            host.root.empty.isHidden = true
            sync()
            let newPin = pinToReveal.removeValue(forKey:host.workspace.desk.id)
            if let id = firstFocus ?? newPin,space.owner(id) != nil {
                focus(id)
                reveal(id)
            } else if !restoreRememberedToolInput() {
                if let id = focused, space.owner(id) != nil { focus(id,select:false) }
                else { _ = host.window.makeFirstResponder(self) }
            }
        } else {
            host.root.stage.needsLayout = true
            host.root.stage.layoutSubtreeIfNeeded()
            refreshBar()
        }
        firstFocus = nil
#if PRISM_OPTICS
        if isBarLab {host.root.scheduleBar()}
#endif
    }
    func sync() {
        guard installed, onDesk, !switching else { return }
        let workers = workerIDs.map { (id:$0.id,leader:host.canvasLeader($0.project)) }
        let earlier = Set(space.members)
        let pins = host.workspace.pins + objects.keys.sorted { $0.uuidString < $1.uuidString }
        let current = Set(pins + workers.map(\.id))
        if current != earlier {
            if deskMode && !current.subtracting(earlier).isEmpty {expandedPane = nil}
            halt()
            cancelInput()
            reconcileWorkers(workers)
            if deskMode {
                space.syncGrid(pins:pins,workers:workers)
            } else {space.sync(pins:pins,workers:workers)}
            if let editingTool, !current.contains(editingTool) { self.editingTool = nil }
            if let id = focused, !current.contains(id) { focused = nil }
            // New pins can land outside the current viewport. Preserve existing
            // world positions and keyboard focus, and only widen the view if needed.
            let visible = bounds.insetBy(dx:8,dy:30)
            let outside = space.tiles.contains { tile in
                tile.board.order.contains { !earlier.contains($0) } &&
                !visible.contains(space.frame(tile,in:bounds.size))
            }
            if !deskMode && (earlier.isEmpty || (outside && isCanvasLab)) {
                space.camera = space.fitted(in:bounds.size,limit:earlier.isEmpty ? 0.70 : space.camera.scale)
            }
        }
        if let (id,at) = dropped, let tile = space.owner(id) {
            dropped = nil
            space.edit(tile.id) { t in t.rect.origin = CGPoint(x:at.x-t.rect.width/2,y:at.y-18) }
        }
        displaySpace()
    }
    func refreshBar() {
        bar.update(self)
        if onDesk && deskMode {host.root.refreshFocusLight()}
    }
    func settleGrid(from old:CanvasTile) {
        guard deskMode, let tile = presentation.tiles.first, tile.id == old.id,
              let card = cards[tile.id] else {return}
        card.settle(tile.board, from:Dictionary(uniqueKeysWithValues:old.cells),lab:self)
    }

    func displaySpace() {
        guard installed, !updating, !switching, onDesk else { return }
        updating = true
        defer { updating = false }
        if deskMode {
            space.consolidate()
            gridID = space.tiles.first?.id
            if let expandedPane,space.owner(expandedPane) == nil || space.members.count < 2 {self.expandedPane = nil}
        } else if let id = gridID, space.selection != [id] || (space.tile(id)?.board.order.count ?? 0) < 2 {
            gridID = nil
            halt()
        }
        let oldFocus = editingTool == nil ? activePane : nil
        let oldTool = toolInput()
        let ids = Set(space.tiles.map(\.id))
        let projected = gridID == nil ? nil : presentation.tiles.first
        var visible = space.tiles.map { original -> CanvasTileView in
            let tile = original.id == gridID ? (projected ?? original) : original
            let card = cards[tile.id] ?? CanvasTileView()
            if card.superview == nil { addSubview(card) }
            cards[tile.id] = card
            let target = gridID == tile.id ? bounds : space.frame(tile,in:bounds.size)
            let frame = transition?.id == tile.id ? transitionFrame ?? target : target
            card.place(tile,at:frame,lab:self)
            card.isHidden = gridID != nil && gridID != tile.id
            return card
        }
        for key in Array(cards.keys) where !ids.contains(key) {
            cards.removeValue(forKey:key)?.removeFromSuperview()
        }
        if let transition, let card = cards[transition.id] {
            visible.removeAll { $0 === card }
            visible.append(card)
        }
        var layers:[NSView] = visible + [overlay]
        if deskMode && visible.isEmpty {
            let scale = min(1, max(0.1, min(bounds.width/420, bounds.height/180)))
            blankDesk.frame = CGRect(x:bounds.midX-210*scale,y:bounds.midY-90*scale,width:420*scale,height:180*scale)
            blankDesk.bounds = CGRect(x:0,y:0,width:420,height:180)
            layers.append(blankDesk)
        }
        if switcher.superview === self {layers.append(switcher)}
        if subviews != layers { subviews = layers }
        if host.options.paneTitles == .split {
            let split = expandedPane == nil && space.members.count > 1
            if lastSplitTitles != split {
                lastSplitTitles = split
                host.updatePaneTitles()
            }
        } else { lastSplitTitles = nil }
        if let oldFocus, space.owner(oldFocus) != nil, let pane = host.root.stage.terminal(oldFocus),
           pane.term.window === host.window, host.window.firstResponder !== pane.term {
            _ = host.window.makeFirstResponder(pane.term)
        }
        if let oldTool, oldTool.id == editingTool, host.window.firstResponder !== oldTool.responder,
           let panel = panels[oldTool.id] {
            _ = restoreToolInput(oldTool, in:panel)
        }
#if PRISM_OPTICS
        if isBarLab {host.root.scheduleBar()}
#endif
        overlay.update(self)
        overlay.empty = !deskMode && visible.isEmpty
        overlay.needsDisplay = true
        refreshBar()
        if drag == nil && pinch == nil && flight == nil && transition == nil { scheduleSave() }
    }
    func focus(_ id:UUID,select:Bool = true) {
        guard let tile = space.owner(id) else { return }
        if let expandedPane, expandedPane != id { self.expandedPane = nil; displaySpace() }
        if objects[id] != nil { selectTool(id); return }
        guard let pane = host.root.stage.terminal(id) else { return }
        if let gridID, gridID != tile.id { leaveGrid(animated:false) }
        editingTool = nil
        focused = id
        if select { space.selection = [tile.id]; if gridID == nil { space.raiseSelection() } }
        space.edit(tile.id) { $0.board.select(id) }
        if !pane.term.isHidden && host.window.firstResponder !== pane.term { _ = host.window.makeFirstResponder(pane.term) }
        displaySpace()
    }
    func endEditing() { editingTool = nil; _ = host.window.makeFirstResponder(self) }
    func togglePin(_ id:UUID) {
        if objects[id] != nil {return}
        if let item = workerIDs.first(where: { $0.id == id }) {
            host.toggleWorkerPin(id,project:item.project)
            return
        }
        guard host.workspace.owner(id) != nil else { return }
        if host.workspace.pins.contains(id) { host.workspace.unpin(id) }
        else {
            guard host.workspace.pins.count < Board.capacity else { host.info(L("На столе уже 20 терминалов.", "This desk already has 20 terminals.")); return }
            host.workspace.pin(id)
        }
        host.show(host.location,animate:false)
    }
    func group() {
        guard !deskMode, onDesk, space.canGroup else { return }
        let pane = editingTool ?? activePane ?? focused
        let before = space
        space.group(focus:pane)
        history.record(before,space)
        displaySpace()
        if let pane, let owner = space.owner(pane), space.selection.contains(owner.id) { focus(pane,select:false) }
        else { endEditing() }
    }
    func ungroup() {
        guard !deskMode, onDesk, space.canUngroup else { return }
        let before = space
        space.ungroup()
        history.record(before,space)
        displaySpace()
        endEditing()
    }
    func extract(_ id:UUID) {
        guard let tile = space.owner(id) else { return }
        let before = space
        space.pullOut(id,at:CGPoint(x:tile.rect.maxX+326,y:tile.rect.minY+24))
        history.record(before,space)
        displaySpace()
        focus(id)
        fit()
    }
    func halt() {
        link?.invalidate()
        link = nil
        flight = nil
        transition = nil
        transitionFrame = nil
    }
    func animateGroup(_ id:UUID,from:CGRect,to:CGRect) {
        halt()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && from != to {
            transition = GroupTransition(id:id,from:from,to:to)
            transitionFrame = from
            startAnimation()
        }
        displaySpace()
    }
    func finishGroupAnimation() {
        guard transition != nil else {return}
        halt()
        displaySpace()
    }
    func stop() {
        switcher.dismiss()
        halt()
        cancelInput()
        checkpoint()
        toolFrames.removeAll()
        panels.removeAll()
        fixture.stop(host,project:testProject)
    }
    func fit() {
        if deskMode {toggleSwitcher();return}
        if !onDesk { host.show(.personal,animate:false) }
        leaveGrid(animated:false)
        backCamera = nil
        fly(space.fitted(in:bounds.size))
    }
    func frameSelection() {
        if deskMode {if let id = activeID {togglePane(id)}; return}
        guard onDesk, !space.selection.isEmpty else { return }
        if gridID != nil { leaveGrid(); return }
        if space.selection.count == 1, let tile = space.selected.first, tile.board.order.count > 1 {
            enterGrid(tile.id)
            return
        }
        let target = space.fitted(in:bounds.size,only:space.selection,limit:1.6)
        if let previous = backCamera, (flight?.to ?? space.camera) == target {
            backCamera = nil
            fly(previous)
        } else {
            backCamera = space.camera
            fly(target)
        }
    }
    func step(inward:Bool) {
        guard onDesk else { return }
        if gridID != nil {
            if !inward { leaveGrid() }
            return
        }
        let base = flight?.to ?? space.camera
        let level = inward ? floor(base.scale*10+0.01)+1 : ceil(base.scale*10-0.01)-1
        let anchor = space.selected.count == 1 ? base.point(space.selected[0].rect.centerPoint,in:bounds.size) : middle
        let next = base.zoom(to:max(0.1,level/10),around:bounds.contains(anchor) ? anchor : middle,in:bounds.size)
        if inward,space.selection.count == 1,let id = space.selection.first,
           space.shouldOpen(id,scale:next.scale,in:bounds.size) {
            enterGrid(id)
        } else { fly(next) }
    }
    func fly(_ target:CanvasCamera) {
        halt()
        cancelInput()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || space.camera == target {
            space.camera = target
            displaySpace()
            return
        }
        flight = (CACurrentMediaTime(),space.camera,target)
        startAnimation()
    }
    private func startAnimation() {
        let display = displayLink(target:self,selector:#selector(tick))
        display.add(to:.main,forMode:.common)
        link = display
    }
    @objc private func tick() {
        if let transition {
            let t = (CACurrentMediaTime()-transition.started)/0.19
            transitionFrame = transition.frame(at:t)
            if t >= 1 { halt() }
            displaySpace()
            return
        }
        guard let move = flight else { halt(); return }
        let t = min(1,max(0,(CACurrentMediaTime()-move.start)/0.22))
        space.camera = move.from.towards(move.to,1-pow(1-t,3))
        if t >= 1 { halt() }
        displaySpace()
    }
}

extension CGRect {
    var centerPoint:CGPoint { CGPoint(x:midX,y:midY) }
}
