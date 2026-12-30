import AppKit

extension SessionView {
    var checkAccelerated: Bool {
#if ICHOR
        if let mirror, mirror.active { return mirror.visible }
#endif
        return term.isUsingMetalRenderer
    }

    var checkRows: [String] {
#if ICHOR
        if let native = term.native { return native.liveRows }
#endif
        return term.terminalStateSnapshot().visibleRows.map(\.text)
    }

    func checkShows(_ marker: String) -> Bool {
        checkRows.contains { $0.contains(marker) }
    }
}

extension Host {
    // The bundled bridge, holder, file watcher, renderer and input path all
    // run here. The only fixture is the final CLI, with no provider or login.
    func checkWorkerTerminal(_ project: Project, leader:SessionView, tools:URL) async throws {
        guard testing, let helper = Self.teamHelper else { throw SessionSocket.Issue.unavailable }
        let cli = tools.appendingPathComponent("terminal-fixture")
        let fixture = #"""
        #!/bin/sh
        test -t 0 && test -t 1 || exit 7
        echo 'PTY-READY'
        echo 'ready' | "$NEKYIA_WORKER_HOST" report
        while IFS= read -r line; do
          printf 'typed %s\n' "$line" | "$NEKYIA_WORKER_HOST" report
        done
        """#
        try fixture.write(to:cli,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
        let directory = runtime.reports(project.id)
        let config: [String:Any] = ["state":directory.path,"root":project.path,
                                     "isolated":false,"profiles":["pi":cli.path],
                                     "roster":["lead":[:],"slots":[["kind":"pi","options":[:],"quantity":5]]]]
        let pipe = Pipe(), bridge = Process()
        bridge.executableURL = helper
        bridge.arguments = ["stdio",String(decoding:try JSONSerialization.data(withJSONObject:config),as:UTF8.self)]
        bridge.environment = runtime.environment
        bridge.standardInput = pipe
        bridge.standardOutput = FileHandle.nullDevice
        try bridge.run()
        defer { try? pipe.fileHandleForWriting.close() }
        func until(_ message:String, _ test:() -> Bool) async throws {
            for _ in 0..<100 {
                root.layoutSubtreeIfNeeded()
                if test() { return }
                try await Task.sleep(for:.milliseconds(60))
            }
            throw ProjectCreation.Issue(message)
        }
        let pid = leader.shellPid
        guard window.makeFirstResponder(leader.term) else { throw ProjectCreation.Issue("leader focus") }
        let request = #"{"id":1,"method":"tools/call","params":{"name":"spawn_agent","arguments":{"profile":"pi","title":"Ввод с клавиатуры","task":"offline"}}}"#
        try pipe.fileHandleForWriting.write(contentsOf:Data((request+"\n").utf8))
        func row() -> TeamReport? { feeds[project.id]?.jobs.first { $0.interactive == true } }
        func worker() -> SessionView? { row().flatMap { root.workers.terminal($0.id) } }
        try await until("worker PTY never attached") {
            guard let view = worker(), view.shellPid > 1 else { return false }
            return view.checkShows("PTY-READY")
        }
        guard let session = worker(), let id = row()?.id, window.firstResponder === leader.term,
              session.checkAccelerated else { throw ProjectCreation.Issue("worker focus or Metal") }
        guard root.workers.onScreen(id), session.term.visibleRect.height > 100, root.workers.count == 1 else {
            throw ProjectCreation.Issue("previous reports obscured the live terminal")
        }
        let child = session.shellPid
#if ICHOR
        if isPrism && usesIchor {
            guard session.term.native != nil else { throw ProjectCreation.Issue("worker ICHOR missing") }
            setIchor(false)
            guard session.term.native == nil, session.checkShows("PTY-READY") else {
                throw ProjectCreation.Issue("worker handoff to SwiftTerm")
            }
            setIchor(true)
            guard session.term.native != nil, session.checkShows("PTY-READY"),
                  session.shellPid == child, window.firstResponder === leader.term else {
                throw ProjectCreation.Issue("worker handoff to ICHOR")
            }
            print("Worker ICHOR → SwiftTerm → ICHOR, screen, focus and PID OK")
        }
#endif
        guard window.makeFirstResponder(session.term) else { throw ProjectCreation.Issue("worker focus") }
        session.term.send(txt:"draft-Ж")
        try await Task.sleep(for:.milliseconds(150))
        feeds[project.id]?.setHidden(true,job:id)
        guard worker() == nil else { throw ProjectCreation.Issue("worker hide") }
        feeds[project.id]?.setHidden(false,job:id)
        try await until("worker PID changed") { worker()?.shellPid == child }
        guard let resumed = worker(), leader.shellPid == pid else { throw ProjectCreation.Issue("leader changed") }
        guard window.makeFirstResponder(resumed.term) else { throw ProjectCreation.Issue("restored worker focus") }
        resumed.term.send(txt:"-OK\r")
        try await until("worker draft or report lost") { row()?.report == "typed draft-Ж-OK\n" }
        guard let job = row(), window.firstResponder === resumed.term else { throw ProjectCreation.Issue("lost worker focus") }
        try capture("interactive-worker")
        if isPrism {
            guard window.makeFirstResponder(leader.term) else { throw ProjectCreation.Issue("leader focus") }
            for n in 2...5 {
                let next = request.replacingOccurrences(of:"\"id\":1",with:"\"id\":\(n)")
                                  .replacingOccurrences(of:"Ввод с клавиатуры",with:"Поток \(n)")
                try pipe.fileHandleForWriting.write(contentsOf:Data((next+"\n").utf8))
            }
            try await until("all five worker PTYs must appear automatically") {
                let active = feeds[project.id]?.jobs.filter { $0.workerID != nil } ?? []
                return active.count == 5 && root.workers.visiblePanes.count == 5 && active.allSatisfy { entry in
                    guard let view = root.workers.terminal(entry.id) else { return false }
                    return view.shellPid > 1 && view.checkAccelerated && view.term.visibleRect.height > 100 &&
                        view.term.visibleRect.height >= view.term.bounds.height - 1 &&
                        view.checkShows("PTY-READY")
                }
            }
            guard leader.shellPid == pid, leader.available, window.firstResponder === leader.term,
                  leader.checkShows("LEADER-READY"),
                  let jobs = feeds[project.id]?.jobs else { throw ProjectCreation.Issue("worker activation stole focus") }
            let stage = root.stage
            let durable = current
            func gesture(_ type:NSEvent.EventType, _ at:NSPoint, _ flags:NSEvent.ModifierFlags = []) throws {
                guard let event = NSEvent.mouseEvent(with:type,location:at,modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:0,clickCount:1,pressure:1) else { throw ProjectCreation.Issue("worker gesture") }
                window.sendEvent(event)
            }
            func center(_ pane:SessionView) -> NSPoint {
                pane.term.convert(CGPoint(x:pane.term.bounds.midX,y:pane.term.bounds.midY),to:nil)
            }
            let first = center(resumed), last = center(leader)
            let slot = stage.board.order.firstIndex(of:leader.id)
            window.prismInput.contacts.update(3,at:ProcessInfo.processInfo.systemUptime)
            try gesture(.leftMouseDown,first)
            try gesture(.leftMouseDragged,last)
            try gesture(.leftMouseUp,last)
            window.prismInput.contacts.update(0,at:ProcessInfo.processInfo.systemUptime)
            guard stage.hasWorkers, stage.board.order.firstIndex(of:resumed.id) == slot, resumed.shellPid == child,
                  leader.shellPid == pid, window.firstResponder === resumed.term, current == durable else {
                throw ProjectCreation.Issue("swap worker and coordinator")
            }
            try gesture(.leftMouseDown,center(resumed),[.shift])
            try gesture(.leftMouseDragged,center(leader),[.shift])
            try gesture(.leftMouseUp,center(leader),[.shift])
            guard stage.board.order.firstIndex(of:leader.id) == slot else {throw ProjectCreation.Issue("shift swap worker")}
            for vertical in [true,false] {
                let old = stage.board.geometry
                let handles = old.dividers(size:stage.bounds.size)
                guard let (_,line) = handles.first(where:{
                    if case .column = $0.0 {return vertical}
                    return !vertical
                }) else {throw ProjectCreation.Issue("missing worker divider")}
                let start = stage.convert(CGPoint(x:line.midX,y:line.midY),to:nil)
                let end = CGPoint(x:start.x + (vertical ? -35 : 0),y:start.y + (vertical ? 0 : -30))
                try gesture(.leftMouseDown,start)
                try gesture(.leftMouseDragged,end)
                try gesture(.leftMouseUp,end)
                root.layoutSubtreeIfNeeded()
                guard stage.board.geometry != old, current == durable else {throw ProjectCreation.Issue("resize worker divider \(vertical)")}
            }
            let edited = stage.board
            root.refreshWorkers(self)
            root.layoutSubtreeIfNeeded()
            guard stage.board == edited, resumed.shellPid == child, leader.shellPid == pid else {throw ProjectCreation.Issue("team layout lost")}
            print("Worker three-finger and Shift drag, horizontal and vertical resize, PID and focus OK")
            try captureDesk("workers-five")
            let bottom = leader.convert(CGPoint(x:leader.bounds.midX,y:leader.bounds.maxY-14),to:nil)
            try gesture(.leftMouseDown,center(resumed),[.shift])
            try gesture(.leftMouseDragged,bottom,[.shift])
            let landing = stage.landingFrame
            try gesture(.leftMouseUp,bottom,[.shift])
            let split = stage.board
            root.refreshWorkers(self)
            root.layoutSubtreeIfNeeded()
            guard let workerFrame = stage.container(resumed.id)?.frame, workerFrame == landing,
                  workerFrame.minY == leader.frame.maxY+8, stage.board == split, stage.board.validGrid,
                  current == durable, window.firstResponder === resumed.term, resumed.shellPid == child,
                  leader.shellPid == pid else { throw ProjectCreation.Issue("worker edge placement and refresh") }
            print("Worker edge placement, projected frame, refresh, focus and stable processes OK")
            try captureDesk("workers-split")
            guard let match = QuickResult.matches("Поток 5",in:quickResults()).first,
                  case .worker(let projectID,let key) = match.target, projectID == project.id else {
                throw ProjectCreation.Issue("find worker")
            }
            navigate(to:match.target)
            guard window.firstResponder === root.workers.terminal(key)?.term else {
                throw ProjectCreation.Issue("focus worker by search")
            }
            for item in jobs where item.workerID != nil && item.id != id { try stopWorker(item,in:project.id) }
            try await until("closing other workers") { root.workers.count == 1 }
            print("Five live worker PTYs appeared, visible and searchable without taking focus")
        }
        try stopWorker(job,in:project.id)
        try await until("closing worker did not release terminal") {
            feeds[project.id]?.jobs.first { $0.id == id }?.status == "done" && root.workers.terminal(id) == nil
        }
        try FileManager.default.removeItem(at:directory.appendingPathComponent(id + ".json"))
        print("Interactive worker Metal, focus, keyboard, hide, same PID, draft, report and stop OK.")
    }
}
