import AppKit
import LabTerm
import Network
import WebKit

extension Host {
    // Production canvas and chrome, but with a temporary HOME and fresh PTYs.
    // Never connect to a user's station or create a paid request.
    func checkStudio(_ lab:CanvasLab) {
        Task { @MainActor in
            guard testing && isStudioCheck && examples else {exit(2)}
            var ok = false
            do { try await exerciseStudio(lab); ok = true }
            catch {fputs("Studio check failed: \(error)\n",stderr)}
            let ids = Array(windows.keys) + lab.workerIDs.map(\.id)
            shutdown()
            for _ in 0..<36 {
                if !ids.contains(where:{SessionSocket(id:$0).exists}) {break}
                try? await Task.sleep(for:.milliseconds(120))
            }
            if ids.contains(where:{SessionSocket(id:$0).exists}) {
                fputs("Fixture socket still present\n",stderr)
                ok = false
            }
            try? FileManager.default.removeItem(at:exampleRoot)
            if ok {
                let suite = CommandLine.arguments[1] == "--check-art" ? "Art" : String(CommandLine.arguments[1].suffix(2))
                print("Studio \(suite) checks OK")
            }
            exit(ok ? 0 : 1)
        }
    }
    private func exerciseStudio(_ lab:CanvasLab) async throws {
        func check(_ value:Bool,_ name:String) throws {
            if !value { throw ProjectCreation.Issue(name) }
        }
        func wait(_ ms:Int = 180) async throws {
            try await Task.sleep(for:.milliseconds(ms))
            root.layoutSubtreeIfNeeded()
        }
        func until(_ name:String,_ condition:()->Bool) async throws {
            for _ in 0..<100 {if condition() {return};try await wait(85)}
            throw ProjectCreation.Issue(name)
        }
        func mouse(_ type:NSEvent.EventType,_ point:CGPoint,_ flags:NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.mouseEvent(with:type,location:lab.convert(point,to:nil),modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                eventNumber:0,clickCount:1,pressure:1) else {throw ProjectCreation.Issue("mouse")}
            window.sendEvent(event)
        }
        func key(_ code:UInt16,_ text:String,_ flags:NSEvent.ModifierFlags = [.command]) throws {
            guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)
            else {throw ProjectCreation.Issue("key")}
            // Deliver to our isolated window, including while the login screen
            // has application-level focus. Never send a shortcut to another app.
            window.sendEvent(event)
        }
        try await wait(650)
        let ids = workspace.pins
        let original = workspace.desk.board
        let grids = workspace.projects.map(\.board)
        let pid = windows.mapValues(\.shellPid)
        try check(lab.onDesk && !lab.bar.isHidden && lab.space.tiles.count == 1 && ids.count == 3,"initial migration")
        try check(Set(pid.values).count == 3 && !pid.values.contains(0),"real PTYs")
        if lab.deskMode, CommandLine.arguments.dropFirst() == ["--check-art", "--measure-ui"] {
            try await measureInterface(lab)
            return
        }
        if lab.deskMode, CommandLine.arguments.dropFirst() == ["--check-art", "--measure-overview"] {
            try await measureOverview()
            return
        }
#if ICHOR
        if lab.deskMode, CommandLine.arguments.dropFirst() == ["--check-art", "--measure-warm"] {
            try await measureWarm()
            return
        }
#endif
        try captureDesk("01-migration")
        if lab.deskMode {
            if CommandLine.arguments[1] == "--check-art" {
                try await exerciseArt(lab)
                return
            }
            try await exerciseDesks(lab)
            return
        }
        lab.setMode(false)
        try await wait()
        try check(!lab.onDesk && lab.isHidden && !root.stage.isHidden && root.stage.board == original,"grid mode")
        lab.setMode(true)
        try await wait()
        try check(lab.onDesk && !lab.isHidden && lab.space.members == ids,"canvas mode")
        lab.space.selection = Set(lab.space.tiles.map(\.id))
        try key(5,"G",[.command,.shift])
        try check(lab.space.tiles.count == 3,"ungroup")
        lab.space.camera = lab.space.camera.zoom(to:0.7,around:lab.middle,in:lab.bounds.size)
        lab.displaySpace()
        try await wait()
        guard let first = windows[ids[0]],let second = windows[ids[1]] else {throw ProjectCreation.Issue("no zsh")}
        let point = lab.convert(second.term.bounds.centerPoint,from:second.term)
        try mouse(.leftMouseDown,point)
        try mouse(.leftMouseUp,point)
        try check(window.firstResponder === second.term,"scaled click")
        try key(0,"a",[])
        func draft() -> Bool {
            second.checkShows("› a")
        }
        try await until("draft") {draft()}
        let old = lab.space.owner(ids[1])!.rect
        let header = lab.space.frame(lab.space.owner(ids[1])!,in:lab.bounds.size)
        let down = CGPoint(x:header.midX,y:header.minY-13)
        let moved = CGPoint(x:down.x+57,y:down.y+41)
        try mouse(.leftMouseDown,down)
        try mouse(.leftMouseDragged,moved)
        try mouse(.leftMouseUp,moved)
        let next = lab.space.owner(ids[1])!.rect
        try check(next != old,"move")
        try key(6,"z")
        try check(lab.space.owner(ids[1])?.rect == old,"undo")
        try key(6,"Z",[.command,.shift])
        try check(lab.space.owner(ids[1])?.rect == next,"redo")
        let camera = lab.space.camera
        lab.frameSelection()
        try await wait(350)
        try check(lab.space.camera != camera,"frame")
        lab.returnToPrevious()
        try await wait(350)
        try check(lab.space.camera == camera,"back")
        lab.space.selection = Set(lab.space.tiles.map(\.id))
        try key(5,"g")
        try check(lab.space.tiles.count == 1 && lab.space.members.count == 3,"regroup")
        let group = lab.space.tiles[0]
        let beforeFocus = lab.space
        let groupCenter = lab.space.frame(group,in:lab.bounds.size).centerPoint
        lab.magnify(0.62,at:groupCenter)
        lab.magnify(0.08,at:groupCenter)
        lab.endZoom()
        try await wait(300)
        try check(lab.gridID == group.id && lab.space.camera == camera && lab.document.valid,"grid pinch")
        try check(lab.space.tiles.first?.rect == group.rect && lab.presentation.camera.scale == 1,"native layout")
        try check(lab.convert(second.bounds,from:second) == group.board.frames(lab.bounds.size).first(where:{$0.0 == second.id})?.1,"native frame")
        try captureDesk("05-group-grid")
        let cell = lab.convert(first.term.bounds.centerPoint,from:first.term)
        try mouse(.leftMouseDown,cell)
        try mouse(.leftMouseUp,cell)
        try check(lab.activePane == first.id,"native focus")
        guard let split = group.board.dividers(lab.bounds.size).first?.1.centerPoint else { throw ProjectCreation.Issue("missing divider") }
        let adjusted = CGPoint(x:split.x+48,y:split.y)
        try mouse(.leftMouseDown,split)
        try mouse(.leftMouseDragged,adjusted)
        try mouse(.leftMouseUp,adjusted)
        try check(abs((lab.space.tiles[0].board.dividers(lab.bounds.size).first?.1.midX ?? 0)-adjusted.x)<2,"native divider")
        let source = lab.convert(second.term.bounds.centerPoint,from:second.term)
        let dest = lab.convert(first.term.bounds.centerPoint,from:first.term)
        try mouse(.leftMouseDown,source,[.shift])
        try mouse(.leftMouseDragged,dest,[.shift])
        try mouse(.leftMouseUp,dest,[.shift])
        let rearranged = lab.space.tiles[0]
        try check(rearranged.board.order != group.board.order && rearranged.rect == group.rect,"native swap")
        lab.magnify(-0.14,at:lab.middle)
        lab.endZoom()
        try await wait(280)
        try check(lab.gridID == nil && lab.space.camera == camera && lab.space.tiles[0] == rearranged,"pinch back")
        try key(6,"z")
        try key(6,"z")
        try check(lab.space.tiles[0].board.geometry == group.board.geometry && lab.space.members == beforeFocus.members,"native undo")
        lab.magnify(0.65,at:groupCenter)
        lab.endZoom(cancelled:true)
        try check(lab.gridID == nil && lab.space.camera == camera,"pinch cancel")
        try key(36,"\r")
        try await wait(280)
        try check(lab.gridID == group.id,"grid shortcut")
        try key(36,"\r")
        try await wait(280)
        try check(lab.gridID == nil && pid == windows.mapValues(\.shellPid) && draft(),"grid return, PIDs and draft")
        print("Group grid pinch, native scale, focus, divider, swap, undo, cancellation, keyboard, camera, PTYs and draft OK")
        lab.space.tiles[0].name = "Студия"
        lab.displaySpace()
        let main = workspace.desk.id
        let saved = lab.document
        lab.checkpoint()
        try check(saved.valid,"document")
        try check(workspace.newDesk("Копия",copy:true),"copy")
        lab.copyDesk(to:workspace.desk.id)
        show(.personal,animate:false)
        try check(lab.document.space.tiles.first?.name == "Студия","copied group")
        lab.ungroup()
        try check(workspace.switchDesk(main),"restore")
        show(.personal,animate:false)
        try await wait()
        try check(lab.space.tiles.count == 1 && lab.space.tiles.first?.name == "Студия" && lab.space.camera == camera,"independent desks")
        show(.project(lab.testProject),animate:false)
        try await wait()
        show(.overview,animate:false)
        try await wait()
        try check(!root.overview.isHidden && lab.isHidden,"overview")
        show(.personal,animate:false)
        try await wait()
        try check(workspace.projects.map(\.board) == grids && draft() && pid == windows.mapValues(\.shellPid),"project isolation and draft")
        print("Migration, modes, 70% input, undo/redo, groups, named desks, overview, draft and PIDs OK")
        let project = lab.testProject
        guard let fourth = workspace.addTerminal(project) else { throw ProjectCreation.Issue("extra terminal") }
        root.sidebar.reveal(project,session:fourth)
        root.sidebar.load(self)
        root.layoutSubtreeIfNeeded()
        guard let row = root.sidebar.sessionRow(fourth),row.moveToDesk != nil else {throw ProjectCreation.Issue("sidebar drag")}
        let at = CGPoint(x:lab.bounds.midX,y:lab.bounds.midY)
        row.moveToDesk?(lab.convert(at,to:nil),false)
        try check(lab.overlay.box != nil,"sidebar preview")
        row.moveToDesk?(lab.convert(at,to:nil),true)
        try await until("sidebar pin") {lab.space.owner(fourth) != nil && self.windows[fourth]?.available == true}
        lab.togglePin(fourth)
        try check(windows[fourth]?.available == true && lab.space.owner(fourth) == nil,"unpin")
        lab.focus(ids[1])
        let beforeLaunch = lab.space.camera
        try lab.fixture.spawn(lab)
        try await until("worker attach") {lab.workerIDs.count == 1 && self.root.workers.liveTerminal(lab.workerIDs[0].id)?.available == true}
        let worker = lab.workerIDs[0].id
        try check(lab.space.camera == beforeLaunch && window.firstResponder === second.term && draft(),"worker stole focus or zoom")
        lab.showRelations(true)
        try check(lab.overlay.links.count == 1,"links")
        lab.fit()
        try await wait(345)
        try captureDesk("02-team")
        lab.showRelations(false)
        try check(lab.overlay.links.isEmpty,"links dismissal")
        lab.space.camera.center.x -= 6000
        lab.displaySpace()
        try check(lab.overlay.badges.first?.target == worker,"arrival marker")
        if let marker = lab.overlay.badges.first {
            try mouse(.leftMouseDown,marker.frame.centerPoint)
            try await wait(355)
            try check(lab.activePane == worker && lab.overlay.badges.isEmpty,"edge navigation")
        }
        let workerPID = root.workers.liveTerminal(worker)?.shellPid
        setAutomaticWorkers(false)
        try check(lab.space.owner(worker) == nil,"manual only")
        toggleWorkerPin(worker,project:project)
        try await until("manual worker pin") {self.root.workers.liveTerminal(worker)?.shellPid == workerPID}
        for job in feeds[project]?.jobs ?? [] where job.live { try stopWorker(job,in:project) }
        try await until("worker cleanup") { lab.workerIDs.isEmpty }
        lab.focus(ids[0])
        lab.fit()
        try await wait(330)
        print("Sidebar drop, worker policy, links, edge navigation, focus and zoom retention OK")
        try await exerciseObjects(lab,project:project)
        try check(first.shellPid == pid[ids[0]] && draft(),"tools changed terminal")
        var extra = [UUID]()
        for _ in 0..<16 {
            guard let id = workspace.addTerminal(project) else {throw ProjectCreation.Issue("capacity")}
            workspace.pin(id)
            extra.append(id)
        }
        show(.personal,animate:false)
        try await until("20 PTYs") {
            self.windows.values.allSatisfy { pane in
                guard pane.available, pane.shellPid > 1 else { return false }
#if ICHOR
                if pane.mirror?.active == true { return true }
#endif
                return pane.term.isUsingMetalRenderer
            }
        }
        let identities = windows.mapValues(\.shellPid)
        try check(Set(identities.values).count == 20 && lab.space.members.count == 19,"20 processes")
        lab.fit()
        try await wait(350)
        // Exercise the actual socket detach path without sleeping the machine.
        let reconnectID = extra[0]
        guard let test = windows[reconnectID] else {throw ProjectCreation.Issue("missing socket fixture")}
        test.term.send(txt:"v=39; (sleep 0.35; print -- offline-$v) &!\r")
        try await wait(130)
        let cameraAtDrop = lab.space.camera
        test.disconnect()
        try await wait(380)
        test.start(attachOnly:true)
        try await until("socket restore") {
            test.reconnected && test.shellPid == identities[reconnectID] &&
            test.checkShows("offline-39")
        }
        try check(lab.space.camera == cameraAtDrop && draft(),"reconnect focus")
        print("Dropped PTY connection, same process, detached output and camera OK")
        for id in extra {
            windows[id]?.term.send(txt:"for i in {1..80}; do print -- load-$i; done\r")
        }
        var samples = [Double]()
        for i in 0..<90 {
            let started = CACurrentMediaTime()
            lab.space.camera = lab.space.camera.translated(by:CGPoint(x:i%2 == 0 ? 3 : -3,y:-2))
            lab.displaySpace()
            samples.append((CACurrentMediaTime()-started)*1000)
            try await Task.sleep(for:.milliseconds(10))
        }
        let elapsed = samples.reduce(0,+)/Double(samples.count)
        let p95 = samples.sorted()[85]
        try await until("parallel terminal output") {
            extra.allSatisfy { id in
                self.windows[id]?.checkShows("load-80") == true
            }
        }
        lab.fit()
        try await wait(350)
        try check(windows.mapValues(\.shellPid) == identities && draft(),"load identity")
        print("20 distinct PTYs (19 on canvas), 90 camera updates, synchronous layout mean \(String(format:"%.2f",elapsed)) ms, p95 \(String(format:"%.2f",p95)) ms")
        try captureDesk("04-load")
    }
}
