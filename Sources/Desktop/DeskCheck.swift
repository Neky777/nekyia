import AppKit
import LabTerm

extension Host {
    func exerciseDesks(_ lab:CanvasLab) async throws {
        guard testing && examples && isStudioCheck else {throw ProjectCreation.Issue("test identity")}
        func check(_ value:Bool,_ name:String) throws {
            if !value { throw ProjectCreation.Issue(name) }
        }
        func until(_ name:String,_ condition:()->Bool) async throws {
            for _ in 0..<120 {
                root.layoutSubtreeIfNeeded()
                if condition() {return}
                try await Task.sleep(for:.milliseconds(80))
            }
            throw ProjectCreation.Issue(name)
        }
        func mouse(_ type:NSEvent.EventType,_ point:CGPoint,_ flags:NSEvent.ModifierFlags = []) throws {
            guard let e = NSEvent.mouseEvent(with:type,location:lab.convert(point,to:nil),modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                eventNumber:0,clickCount:1,pressure:1) else { throw ProjectCreation.Issue("mouse") }
            window.sendEvent(e)
        }
        let ids = workspace.pins
        let pid = windows.mapValues(\.shellPid)
        let projects = workspace.projects.map(\.board)
        let main = workspace.desk.id
        let project = lab.testProject
        try check(lab.gridID != nil && lab.presentation.tiles.first?.rect == lab.bounds,"full size")
        guard let second = windows[ids[1]] else {throw ProjectCreation.Issue("missing terminal")}
        lab.focus(ids[1])
        second.term.send(txt:"print -- prism41")
        func draft() -> Bool {second.checkShows("prism41")}
        try await until("unsent input"){draft()}
        let deskFocus = window.firstResponder
        let deskFrames = lab.presentation.cellFrames(in:lab.bounds.size)
        let viewport = second.term.frame
        try check(!root.focusLight.isHidden && root.focusLight.hitTest(.zero) == nil,"passive focus marker")
        try check(!second.captionVisible && viewport.minY < 26,"compact terminal")
        guard let trail = lab.bar.subviews.compactMap({ $0 as? PrismTrail }).first,
              !trail.actions.isHidden else {
            throw ProjectCreation.Issue("missing pane actions")
        }
        let actions = trail.actions
        let actionPoint = actions.convert(actions.bounds.centerPoint,to:root.superview)
        try captureDesk("quiet-desk")
        try check(root.hitTest(actionPoint) === actions,"pane actions hit target")
        if let close = window.standardWindowButton(.closeButton) {
            let y = close.convert(close.bounds,to:root).midY
            print("Window controls center",y,"toolbar",lab.bar.bounds.midY)
        }
        if let frame = root.superview {
            try check(frame.hitTest(actions.convert(actions.bounds.centerPoint,to:frame.superview)) === actions,"toolbar accepts clicks")
        }
        // Background fixtures cannot receive modifier flags. Exercise the same
        // presentation path without activating another window in that case.
        if window.isKeyWindow {
            window.commandFlags([.command])
            try await until("temporary titles") {second.captionVisible}
        } else {
            window.setTitles(true)
            root.layoutSubtreeIfNeeded()
        }
        try check(second.captionVisible && second.term.frame == viewport && draft(),"titles preserve viewport")
        window.endCommand()
        root.layoutSubtreeIfNeeded()
        try check(!second.captionVisible && second.term.frame == viewport,"dismiss titles without resize")
        print("Command overlay and draft OK")
        for _ in 0..<2 {toggleSidebar(); toggleSidebar()}
        try check(window.firstResponder === deskFocus && lab.activePane == ids[1] && draft() &&
                  lab.presentation.cellFrames(in:lab.bounds.size) == deskFrames &&
                  pid == windows.mapValues(\.shellPid), "desk focus and draft after rapid sidebar changes")
        try check((root.navigation.layer?.animation(forKey:PrismMotion.shiftKey) != nil) == PrismMotion.enabled,
                  "sidebar honors reduced motion")
        let rects = lab.presentation.cellFrames(in:lab.bounds.size)
        let start = rects[ids[1]]!.centerPoint, end = rects[ids[2]]!.centerPoint
        try mouse(.leftMouseDown,start,[.shift])
        try mouse(.leftMouseDragged,end,[.shift])
        try mouse(.leftMouseUp,end,[.shift])
        try check(lab.presentation.cellFrames(in:lab.bounds.size)[ids[1]] == rects[ids[2]],"center swap")
        let shift = second.layer?.animation(forKey:PrismMotion.shiftKey)
        let joints = second.superview?.layer?.sublayers?.contains { $0.name == PrismMotion.jointName } == true
        try check((shift != nil) == PrismMotion.enabled && !joints &&
                  PrismChrome.crossings(lab.presentation.tiles[0].board.dividers(lab.bounds.size)).isEmpty,
                  "pane swap and unmarked T-junction")
        // A queued frame can start late under build load. Wait for Core Animation
        // to retire the actual shift instead of inferring it from wall time.
        CATransaction.flush()
        try await until("grid animations released") {
            second.layer?.animation(forKey:PrismMotion.shiftKey) == nil &&
            second.superview?.layer?.sublayers?.contains { $0.name == PrismMotion.jointName } != true
        }
        print("Prism 53 motion",PrismMotion.enabled ? "on" : "off","focus, draft, joints and pane swap OK")
        lab.undoLayout()
        try check(lab.presentation.cellFrames(in:lab.bounds.size) == rects,"undo swap")
        window.prismInput.contacts.update(2,at:ProcessInfo.processInfo.systemUptime)
        try mouse(.leftMouseDown,start)
        try mouse(.leftMouseDragged,CGPoint(x:start.x+1,y:start.y))
        window.prismInput.contacts.update(3,at:ProcessInfo.processInfo.systemUptime)
        try mouse(.leftMouseDragged,end)
        try mouse(.leftMouseUp,end)
        window.prismInput.contacts.update(0,at:ProcessInfo.processInfo.systemUptime)
        try check(lab.presentation.cellFrames(in:lab.bounds.size)[ids[1]] == rects[ids[2]] &&
                  pid == windows.mapValues(\.shellPid) && draft(),"late third finger moves a pane with its draft")
        lab.undoLayout()
        try check(lab.presentation.cellFrames(in:lab.bounds.size) == rects,"undo three-finger swap")
        let cuts = lab.presentation.tiles[0].board.dividers(lab.bounds.size)
        guard let joint = Board.joints(cuts).first else {throw ProjectCreation.Issue("missing joint")}
        let to = CGPoint(x:joint.center.x-48,y:joint.center.y+37)
        try mouse(.leftMouseDown,joint.center)
        try mouse(.leftMouseDragged,to)
        try mouse(.leftMouseUp,to)
        let changed = lab.presentation.cellFrames(in:lab.bounds.size)
        try check(changed[ids[0]]!.width == rects[ids[0]]!.width-48 &&
                  changed[ids[1]]!.height == rects[ids[1]]!.height+37,"joint two-axis resize")
        lab.undoLayout()
        try check(lab.presentation.cellFrames(in:lab.bounds.size) == rects && draft(),"undo joint")
        print("Prism 51 joint, two-axis drag, undo and draft OK")
        let seam = cuts[0].1.centerPoint
        let moved = CGPoint(x:seam.x+43,y:seam.y)
        try mouse(.leftMouseDown,seam)
        try mouse(.leftMouseDragged,moved)
        try mouse(.leftMouseUp,moved)
        try check(lab.presentation.cellFrames(in:lab.bounds.size) != rects,"resize")
        lab.togglePane(ids[1])
        try check(lab.presentation.members == [ids[1]] && !second.isHidden,"expand")
        lab.togglePane(ids[1])
        try check(lab.presentation.members.count == 3,"collapse")
        try check(workspace.newDesk("Web",copy:false),"named desk")
        let web = workspace.desk.id
        show(.personal,animate:false)
        try check(lab.space.tiles.isEmpty && lab.adjacent(-1)?.id == main,"empty desk")
        guard let link = lab.subviews.flatMap({$0.subviews}).compactMap({$0 as? NSButton})
            .first(where:{$0.title == L("Перейти в обзор", "Go to Overview")}) else {throw ProjectCreation.Issue("empty desk link")}
        let hit = link.convert(CGPoint(x:link.bounds.midX,y:link.bounds.midY),to:lab.superview)
        try check(lab.hitTest(hit) === link && link.target === self,"empty desk navigation")
        try capture("empty-desk")
        editDesk(copy:nil)
        try await Task.sleep(for:.milliseconds(370))
        guard let rename = window.attachedSheet as? FlowPrompt else {throw ProjectCreation.Issue("rename desk")}
        guard let other = workspace.savedDesks?.first else {throw ProjectCreation.Issue("missing original desk")}
        rename.input.stringValue = other.name
        rename.controlTextDidChange(Notification(name:NSText.didChangeNotification))
        try check(!rename.submit.isEnabled,"duplicate desk disabled")
        rename.cancelOperation(nil)
        try await Task.sleep(for:.milliseconds(370))
        try check(workspace.desk.id == web && workspace.desk.name == "Web","cancel keeps desk")
        try check(lab.transfer(ids[2],from:main,to:web),"move terminal")
        try check(lab.presentation.members == [ids[2]] && lab.presentation.tiles[0].rect == lab.bounds,"single pane grid")
        lab.toggleSwitcher()
        try await Task.sleep(for:.milliseconds(200))
        try capture("02-desks")
        // Exercise real down/drag/up across the two visible previews.
        let left = CGPoint(x:lab.bounds.width*0.25,y:lab.bounds.midY)
        let right = CGPoint(x:lab.bounds.width*0.75,y:lab.bounds.midY)
        try mouse(.leftMouseDown,right)
        try mouse(.leftMouseDragged,left)
        try mouse(.leftMouseUp,left)
        try check(workspace.pins.isEmpty,"overview drag did not move pane")
        try check(lab.switcher.showing,"overview closed during drag")
        try check(lab.transfer(ids[2],from:main,to:web),"restore transferred terminal")
        lab.switcher.track(0.46)
        lab.switcher.settle(-1)
        try await until("swipe"){self.workspace.desk.id == main && !lab.switcher.showing}
        try check(lab.space.members.count == 2 && lab.adjacent(1)?.id == web,"switch order")
        try check(lab.transfer(ids[2],from:web,to:main),"return terminal")
        try check(workspace.projects.map(\.board) == projects && draft() && windows.mapValues(\.shellPid) == pid,"isolation")
        print("Grid, swap, divider, expand, named desks, overview, swipe, PTY transfer and draft OK")
        lab.focus(ids[1])
        try lab.fixture.spawn(lab)
        try await until("worker attach"){lab.workerIDs.count == 1 && self.root.workers.liveTerminal(lab.workerIDs[0].id)?.available == true}
        let worker = lab.workerIDs[0].id
        try check(lab.space.tiles.count == 1 && lab.space.members.contains(worker) && window.firstResponder === second.term && draft(),"worker took focus")
        try check((root.workers.actions(for:worker)?.numberOfItems ?? 0) > 0,"worker actions")
        try captureDesk("03-worker")
        let original = lab.space.tiles[0]
        var four = Board(ids + [worker])
        four.select(ids[1])
        lab.space.edit(original.id) { $0.board = four }
        lab.displaySpace()
        root.layoutSubtreeIfNeeded()
        let marks = PrismChrome.crossings(lab.presentation.tiles[0].board.dividers(lab.bounds.size))
        try check(marks.count == 1 && marks[0].hitBox.contains(PrismChrome.star(at:marks[0].center).bounds),
                  "one four-way resize handle")
        try captureDesk("quartet-grid")
        lab.space.edit(original.id) { $0.board = original.board }
        lab.displaySpace()
        try check(draft() && window.firstResponder === second.term, "grid preserves draft and focus")
        setAutomaticWorkers(false)
        try check(lab.space.owner(worker) == nil,"manual workers")
        toggleWorkerPin(worker,project:project)
        try await until("worker pin"){lab.space.members.contains(worker)}
        for job in feeds[project]?.jobs ?? [] where job.live { try stopWorker(job,in:project) }
        try await until("worker cleanup"){lab.workerIDs.isEmpty}
        try await exerciseObjects(lab,project:project)
        try check(draft() && windows.mapValues(\.shellPid) == pid,"tools changed terminal")
        print("Prism 41 isolated sessions OK")
    }
}
