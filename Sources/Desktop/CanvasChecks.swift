import AppKit
import LabTerm

extension Host {
    func checkCanvas(_ lab:CanvasLab) {
        Task { @MainActor in
            var result:Int32 = 0
            do { try await exerciseCanvas(lab); print("Canvas checks OK") }
            catch { fputs("Canvas check failed: \(error)\n",stderr); result = 1 }
            let ids = Array(windows.keys)
            shutdown()
            try? await Task.sleep(for:.milliseconds(450))
            if ids.contains(where:{SessionSocket(id:$0).exists}) {
                fputs("Unclosed fixture session\n",stderr)
                result = 1
            }
            try? FileManager.default.removeItem(at:exampleRoot)
            exit(result)
        }
    }
    private func exerciseCanvas(_ lab:CanvasLab) async throws {
        func expect(_ condition:Bool,_ label:String) throws {
            guard condition else { throw ProjectCreation.Issue(label) }
        }
        func wait(_ ms:Int = 200) async throws {
            try await Task.sleep(for:.milliseconds(ms))
            root.layoutSubtreeIfNeeded()
        }
        func until(_ label:String, _ check:()->Bool) async throws {
            for _ in 0..<90 {
                if check() { return }
                try await wait(70)
            }
            throw ProjectCreation.Issue(label)
        }
        func mouse(_ type:NSEvent.EventType,_ p:CGPoint,_ flags:NSEvent.ModifierFlags = []) throws {
            guard let e = NSEvent.mouseEvent(with:type,location:lab.convert(p,to:nil),modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                context:nil,eventNumber:0,clickCount:1,pressure:1) else {throw ProjectCreation.Issue("mouse")}
            window.sendEvent(e)
        }
        func drag(_ from:CGPoint,_ to:CGPoint,_ flags:NSEvent.ModifierFlags = []) throws {
            try mouse(.leftMouseDown,from,flags)
            try mouse(.leftMouseDragged,to,flags)
            try mouse(.leftMouseUp,to,flags)
        }
        func key(_ code:UInt16,_ char:String,_ flags:NSEvent.ModifierFlags = [.command]) throws {
            guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                characters:char,charactersIgnoringModifiers:char,isARepeat:false,keyCode:code)
            else { throw ProjectCreation.Issue("key") }
            if flags.isEmpty { window.sendEvent(event) } else { NSApp.sendEvent(event) }
        }
        try await wait(650)
        let ids = workspace.pins
        let boards = workspace.projects.map(\.board)
        let pids = windows.mapValues(\.shellPid)
        let frames = windows.mapValues { $0.term.frame }
        try expect(isCanvasLab && testing && examples && workspace.valid && lab.onDesk,"isolated workspace")
        try expect(ids.count == 3 && Set(lab.space.members) == Set(ids) && windows.count == 3,"only pinned terminals started")
        try expect(Set(pids.values).count == 3 && !pids.values.contains(0) &&
                   windows.values.allSatisfy { $0.available && $0.term.isUsingMetalRenderer },"three Metal PTYs")
        try expect(lab.space.camera.scale == 0.7,"70 percent")
        try captureDesk("desk")
        guard let first = windows[ids[0]],let second = windows[ids[1]] else { throw ProjectCreation.Issue("sessions") }
        let size = lab.bounds.size
        func frame(_ id:UUID) -> CGRect { lab.space.frame(lab.space.owner(id)!,in:size) }
        let secondPoint = lab.convert(second.term.bounds.centerPoint,from:second.term)
        try expect(frame(ids[1]).contains(secondPoint),"scaled NSView hit test")
        try mouse(.leftMouseDown,secondPoint)
        try mouse(.leftMouseUp,secondPoint)
        try expect(window.firstResponder === second.term,"focus at 70%")
        try key(0,"a",[])
        try await wait()
        func contains(_ pane:SessionView,_ text:String) -> Bool {
            pane.term.terminalStateSnapshot().visibleRows.contains { $0.text.contains(text) }
        }
        try expect(contains(second,"› a") && !contains(first,"› a"),"scaled key input")
        guard let row = second.term.terminalStateSnapshot().visibleRows.firstIndex(where:{$0.text.contains("func project")})
        else { throw ProjectCreation.Issue("sample") }
        func textPoint(_ col:CGFloat) -> CGPoint {
            lab.convert(CGPoint(x:col*8,y:second.term.bounds.height-second.term.motionCellHeight*(CGFloat(row)+0.5)),from:second.term)
        }
        try drag(textPoint(1),textPoint(18))
        try expect(second.term.getSelection()?.contains("project") == true,"scaled text selection")
        lab.magnify(-0.28,at:lab.middle)
        try await wait()
        try expect(frames == windows.mapValues { $0.term.frame },"zoom changed terminal dimensions")
        lab.endZoom(cancelled:true)
        try await wait()
        let original = frame(ids[1])
        window.prismInput.contacts.update(2,at:ProcessInfo.processInfo.systemUptime)
        try mouse(.leftMouseDown,secondPoint)
        try mouse(.leftMouseDragged,CGPoint(x:secondPoint.x-1,y:secondPoint.y))
        window.prismInput.contacts.update(3,at:ProcessInfo.processInfo.systemUptime)
        let lifted = CGPoint(x:secondPoint.x-42,y:secondPoint.y)
        try mouse(.leftMouseDragged,lifted)
        try mouse(.leftMouseUp,lifted)
        try expect(abs(frame(ids[1]).minX-original.minX+42) < 1,"third contact after mouse down")
        try drag(lifted,secondPoint)
        window.prismInput.contacts.update(0,at:ProcessInfo.processInfo.systemUptime)
        try expect(abs(frame(ids[1]).minX-original.minX) < 1,"three finger return")
        let down = CGPoint(x:original.minX+48,y:original.minY-14)
        try drag(down,CGPoint(x:down.x-148,y:down.y+12),[.option])
        let moved = frame(ids[1])
        try expect(moved.intersects(frame(ids[0])) && abs(moved.minX-original.minX+148)<1,"overlap and header move")
        let corner = CGPoint(x:moved.maxX,y:moved.maxY)
        try drag(corner,CGPoint(x:corner.x+64,y:corner.y+25))
        try expect(frame(ids[1]).width > original.width+61,"free resize")
        try drag(CGPoint(x:12,y:9),CGPoint(x:size.width-14,y:size.height-10))
        try expect(lab.space.selection.count == 3,"rectangle selection")
        try key(5,"g")
        try await wait()
        try expect(lab.space.tiles.count == 1 && lab.space.canUngroup && Set(lab.space.members) == Set(ids),"group")
        try captureDesk("group")
        try key(5,"G",[.command,.shift])
        try await wait()
        try expect(lab.space.tiles.count == 3 && lab.space.canGroup,"ungroup")
        try key(5,"g")
        try await wait()
        let cell = lab.space.tiles[0].cells[0].1
        try drag(lab.space.camera.point(cell.centerPoint,in:size),CGPoint(x:size.width-20,y:size.height-20),[.shift])
        try expect(lab.space.tiles.count == 2 && Set(lab.space.members) == Set(ids),"pull out of grid")
        let tiles = lab.space.tiles
        let extra = workspace.projects.last!
        let fourth = extra.sessions[0].id
        lab.show(.project(extra.id))
        try await wait()
        try expect(window.firstResponder === windows[fourth]?.term && !lab.onDesk,"project focus")
        try key(2,"d")
        try key(19,"2")
        try await wait()
        try expect(lab.space.members.contains(fourth) && lab.space.members.count == 4,"pin in project")
        try expect(lab.bounds.contains(frame(fourth)), "new project terminal outside viewport")
        lab.togglePin(fourth)
        try await wait()
        try expect(lab.space.tiles == tiles && windows[fourth]?.available == true,"unpin without closing")
        try expect(workspace.projects.map(\.board) == boards && ids.allSatisfy { windows[$0]?.shellPid == pids[$0] },
                   "project layout and PID identity")
        try expect(contains(second,"› a"),"unsent draft")
        print("Live native input + text selection at 70%, PTY sizes, overlap, resize, marquee, grouping, extraction, project isolation, draft and PID checks passed")
        lab.preferences()
        try await wait()
        guard let panel = settingsPanel else { throw ProjectCreation.Issue("settings") }
        try capture("settings",from:panel.contentView)
        panel.automaticWorkers.state = .off
        _ = panel.automaticWorkers.sendAction(panel.automaticWorkers.action,to:panel.automaticWorkers.target)
        panel.close()
        try await wait()
        try expect(!options.automaticWorkers,"settings toggle")
        try lab.fixture.spawn(lab)
        let project = lab.testProject
        try await until("worker never started") { self.feeds[project]?.jobs.first?.workerID != nil }
        guard let row = feeds[project]?.jobs.first,let worker = row.workerID else { throw ProjectCreation.Issue("worker ID") }
        try expect(lab.space.owner(worker) == nil && root.workers.liveTerminal(worker) == nil,"project-only mode")
        lab.show(.project(project))
        try await until("missing project worker") { self.root.workers.liveTerminal(worker)?.available == true }
        let pid = root.workers.liveTerminal(worker)?.shellPid
        try expect((pid ?? 0) > 1, "empty fixture PID")
        toggleWorkerPin(worker,project:project)
        lab.show(.personal)
        try await until("manual worker pin") { lab.space.owner(worker) != nil && self.root.workers.liveTerminal(worker)?.shellPid == pid }
        toggleWorkerPin(worker,project:project)
        try expect(lab.space.owner(worker) == nil,"explicit unpin")
        setAutomaticWorkers(true)
        try expect(lab.space.owner(worker) == nil,"auto mode respects explicit exclusion")
        let old = lab.space.tiles
        try lab.fixture.spawn(lab)
        try await until("automatic worker pin") { lab.workerIDs.count == 1 && lab.workerIDs.first?.id != worker }
        try expect(lab.space.tiles.starts(with:old),"worker changed unrelated geometry")
        let fresh = lab.workerIDs[0].id
        try await until("automatic worker terminal") {
            guard let pane = self.root.workers.liveTerminal(fresh) else { return false }
            return pane.available && pane.shellPid > 1 && pane.shellPid != pid && pane.term.window === self.window
        }
        try expect(lab.space.owner(fresh) != nil && lab.bounds.contains(frame(fresh)), "worker outside viewport")
        try await wait()
        try captureDesk("worker")
        for job in feeds[project]?.jobs ?? [] where job.live { try stopWorker(job,in:project) }
        try await until("worker release") { lab.workerIDs.isEmpty && self.feeds[project]?.jobs.allSatisfy { !$0.live } == true }
        try expect(lab.space.tiles == old,"worker removal disturbed geometry")
        print("Settings, project-only, manual pin, same live worker PID, automatic placement, release passed")
    }
}
