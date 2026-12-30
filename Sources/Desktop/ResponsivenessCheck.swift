import AppKit
import WebKit
import LabTerm

extension Host {
    // Run with the same disposable HOME, workspace and PTYs as the canvas check.
    // Observe the delivery boundary from WebKit without timing hooks in the app.
    func measureOverview() async throws {
        guard testing, examples, isStudioCheck, art.available, windows.count == 3 else {
            throw ProjectCreation.Issue("Expected a disposable workspace")
        }
        let pids = windows.mapValues(\.shellPid)
        while workspace.projects.count < 50 {
            _ = workspace.include(Project(exampleRoot.appendingPathComponent("Fixture-\(workspace.projects.count)"),color:0))
        }
        let stores = workspace.projects.map { art.store($0.id) }
        guard stores.count == 50, stores.allSatisfy({
            $0.root.standardizedFileURL.path.hasPrefix(exampleRoot.standardizedFileURL.path + "/")
        }) else { throw ProjectCreation.Issue("Unexpected artwork location") }
        func add(_ store:ArtStore, _ index:Int) throws {
            try Data("{}".utf8).write(to:store.root.appendingPathComponent(String(format:"%032x.json",index)))
        }
        for store in stores {
            try store.prepare()
            for n in 0..<50 { try add(store,n) }
        }
        show(.overview,animate:false)
        guard let dashboard = root.overview.dashboard else { throw ProjectCreation.Issue("No dashboard") }
        let web = dashboard.web
        func waitFor(_ expression:String) async throws {
            for _ in 0..<800 {
                if try await web.evaluateJavaScript(expression) as? Bool == true { return }
                try await Task.sleep(for:.milliseconds(8))
            }
            throw ProjectCreation.Issue("Overview timeout for \(expression)")
        }
        try await waitFor("document.querySelectorAll('#rows .project').length===50")
        _ = try await web.evaluateJavaScript("""
        window.names = []
        const publish = window.updateOverview
        window.updateOverview = s => {
            if (s.name==='Retry' && !window.retried) {
                window.retried = true
                throw new Error('Simulated transient page failure')
            }
            publish(s)
            window.observed = s
            window.names.push(s.name)
            if (s.name==='Slow') return new Promise(resolve=>{window.resumeDelivery=resolve})
        }
        true
        """)
        var samples = [String:[Double]]()
        func stamp() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        for n in 0..<12 {
            overviewName = "Sample \(n)"
            let start = stamp()
            dashboard.redraw()
            let sync = stamp()-start
            try await waitFor("window.observed?.name==='Sample \(n)'")
            if n >= 2 {
                samples["changedSync", default:[]].append(sync)
                samples["viaWebKit", default:[]].append(stamp()-start)
            }
        }
        // Rapid arrivals must neither starve the first result nor lose the last.
        for n in 0..<20 {
            overviewName = "Burst \(n)"
            dashboard.redraw()
        }
        try await waitFor("names.includes('Burst 0') && observed.name==='Burst 19'")
        overviewName = "Retry"
        dashboard.redraw()
        try await waitFor("window.retried && observed.name==='Retry'")
        overviewName = "Slow"
        dashboard.redraw()
        try await waitFor("typeof window.resumeDelivery==='function'")
        for n in 0..<5 {
            overviewName = "Queued \(n)"
            dashboard.redraw()
            try await Task.sleep(for:.milliseconds(30))
        }
        _ = try await web.evaluateJavaScript("window.resumeDelivery(); true")
        try await waitFor("observed.name==='Queued 4' && names.filter(n=>n?.startsWith('Queued')).length===1")
        let a = String(format:"%032x",51), b = String(format:"%032x",52)
        let hasA = "observed.activity.some(x=>x.card==='\(a)')"
        let hasB = "observed.activity.some(x=>x.card==='\(b)')"
        try add(stores[0],51)
        try add(stores[1],52)
        try await waitFor("\(hasA) && \(hasB)")
        let manager = FileManager.default
        let path = stores[0].root.path
        try manager.setAttributes([.posixPermissions:0o755],ofItemAtPath:path)
        try await waitFor("!\(hasA) && \(hasB)")
        try manager.setAttributes([.posixPermissions:0o700],ofItemAtPath:path)
        try await waitFor("\(hasA) && \(hasB)")
        let moved = stores[0].root.deletingLastPathComponent().appendingPathComponent("displaced")
        try manager.moveItem(at:stores[0].root,to:moved)
        try await waitFor("!\(hasA) && \(hasB)")
        try stores[0].prepare()
        try add(stores[0],51)
        try await waitFor("\(hasA) && \(hasB)")
        try manager.removeItem(at:stores[0].root.appendingPathComponent(a+".json"))
        try await waitFor("!\(hasA) && \(hasB)")
        let original = workspace
        overviewName = "Prior workspace"
        dashboard.redraw()
        workspace = Workspace()
        overviewName = "Next workspace"
        dashboard.start()
        try await waitFor("observed.name==='Next workspace' && observed.projects.length===0")
        workspace = original
        dashboard.start()
        try await waitFor("observed.projects.length===50 && !names.includes('Prior workspace')")
        show(.personal,animate:false)
        guard windows.mapValues(\.shellPid) == pids else { throw ProjectCreation.Issue("PTY identity changed") }
        let bytes = try JSONSerialization.data(withJSONObject:samples,options:.sortedKeys)
        print("NEKYIA_OVERVIEW_MS " + String(decoding:bytes,as:UTF8.self))
    }

    // Opt-in only, inside the existing disposable --check-art workspace.
    // The measured paths contain no benchmark hooks during ordinary use.
    func measureInterface(_ lab: CanvasLab) async throws {
        guard testing, examples, isStudioCheck, lab.onDesk, art.available,
              let id = workspace.pins.first, let pane = windows[id],
              let project = workspace.owner(id), windows.count == 3 else {
            throw ProjectCreation.Issue("Expected three fixture shells")
        }
        var samples = [String: [Double]]()
        func stamp() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        func record(_ key: String, _ start: Double) { samples[key, default: []].append(stamp() - start) }
        let pids = windows.mapValues(\.shellPid)
        let store = art.store(project.id)
        try store.prepare()
        for i in 0..<50 {
            _ = try store.publish(title: "Sheet \(i)", kind: "text", content: String(repeating: "Text \(i)\n", count: 12), width: 520, height: 300)
        }
        for i in workspace.projects.count..<50 {
            _ = workspace.include(Project(exampleRoot.appendingPathComponent("Fixture-\(i)"), color: i % 3))
        }
        for sidebar in [true, false] {
            workspace.sidebar = sidebar
            show(.personal, focus: id, animate: false)
            for step in 0..<22 {
                try await Task.sleep(for: .milliseconds(12))
                let start = stamp()
                show(step.isMultiple(of: 2) ? .project(project.id) : .personal, focus: id, animate: false)
                root.layoutSubtreeIfNeeded()
                if step >= 2 { record(sidebar ? "navigateVisible" : "navigateHidden", start) }
                guard window.firstResponder === pane.term, !pane.isHiddenOrHasHiddenAncestor else {
                    throw ProjectCreation.Issue("Lost keyboard focus while switching between the project and desk")
                }
            }
        }
        for _ in 0..<5 {
            let start = stamp()
            let settings = SettingsPanel(host: self)
            settings.contentView?.layoutSubtreeIfNeeded()
            record("settingsConstruct", start)
            settings.close()
            try await Task.sleep(for: .milliseconds(20))
        }
        for busy in [false, true] {
            if busy {
                // Bounded, local output on only the three temporary PTYs.
                for terminal in windows.values {
                    terminal.term.send(txt: "for i in {1..200}; do printf 'fixture %s\\n' $i; /bin/sleep 0.03; done\r")
                }
                try await Task.sleep(for: .milliseconds(120))
            }
            for iteration in 0..<11 {
                let key = busy ? "canvasBusy" : iteration == 0 ? "canvasFirst" : "canvasReopen"
                let start = stamp()
                art.open(from: pane, id: nil)
                record(key + "Sync", start)
                guard let panel = art.panel else { throw ProjectCreation.Issue("Open fixture") }
                while panel.delivered.count != 50 && stamp() - start < 4000 {
                    try await Task.sleep(for: .milliseconds(1))
                }
                guard panel.delivered.count == 50,
                      try await panel.web.evaluateJavaScript("cards.size === 50 && !!document.querySelector('figure .art')") as? Bool == true else {
                    throw ProjectCreation.Issue("Expected 50 loaded cards and mounted DOM")
                }
                record(key + "DOM", start)
                if iteration == 1 {
                    // Dispatch a burst, then check the final camera after a frame.
                    let result = try await panel.web.callAsyncJavaScript("""
                        const initial=x, begin=performance.now()
                        for(let i=0;i<120;i++)document.body.dispatchEvent(new WheelEvent('wheel',{deltaX:1,bubbles:true,cancelable:true}))
                        const elapsed=performance.now()-begin
                        await new Promise(requestAnimationFrame)
                        if(Math.abs(initial-x-120)>.001 || Math.abs(new DOMMatrix(plane.style.transform).m41-x)>.1)return -1
                        return elapsed
                        """, arguments: [:], in: nil, contentWorld: .page)
                    guard let elapsed = result as? Double, elapsed >= 0 else { throw ProjectCreation.Issue("Pan fixture") }
                    samples["panBurstJS", default: []].append(elapsed)
                }
                guard art.close(), window.firstResponder === pane.term else { throw ProjectCreation.Issue("Lost focus") }
                try await Task.sleep(for: .milliseconds(55))
            }
        }
        guard windows.mapValues(\.shellPid) == pids else { throw ProjectCreation.Issue("Fixture PTYs changed") }
        let data = try JSONSerialization.data(withJSONObject: samples, options: .sortedKeys)
        print("NEKYIA_UI_MS " + String(decoding: data, as: UTF8.self))
    }
}

#if ICHOR
extension Host {
    // Isolated --check-art only. Compare opening actual shells with the cost
    // of the first manual switch to the secondary renderer.
    func measureWarm() async throws {
        guard testing, examples, isStudioCheck, usesIchor, windows.count == 3,
              let id = workspace.pins.first, let project = workspace.owner(id),
              project.remote == nil, project.station == nil, let pane = windows[id] else {
            throw ProjectCreation.Issue("Expected a disposable local ICHOR workspace")
        }
        func stamp() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        func measure(_ label: String) throws {
            var info = task_vm_info_data_t()
            let size = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
            var count = mach_msg_type_number_t(size)
            let status = withUnsafeMutablePointer(to:&info) { ptr in
                ptr.withMemoryRebound(to:integer_t.self,capacity:size) { ints in
                    task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),ints,&count)
                }
            }
            guard status == KERN_SUCCESS else { throw ProjectCreation.Issue("Process memory sample") }
            let active = windows.values.filter { $0.mirror?.active == true }.count
            let fallback = windows.values.filter { $0.term.isUsingMetalRenderer }.count
            let loops = windows.values.filter { $0.term.isUsingRenderLoop }.count
            print("MEM",label,windows.count,active,fallback,loops,info.phys_footprint,info.resident_size)
            guard active == windows.count, fallback == 0, loops == 0 else {
                throw ProjectCreation.Issue("Duplicate renderers during \(label)")
            }
        }
        try measure("first")
        let before = stamp()
        for _ in 3..<20 {
            guard let next = workspace.addTerminal(project.id,kind:.zsh) else {
                throw ProjectCreation.Issue("Capacity")
            }
            workspace.pin(next)
        }
        let added = stamp()
        show(.personal,animate:false)
        let shown = stamp()
        for _ in 0..<500 {
            if windows.count == 20 && windows.values.allSatisfy({
                $0.available && $0.shellPid > 1 && $0.mirror?.active == true
            }) { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        print("OPEN",added-before,shown-added,stamp()-added)
        let ids = windows.mapValues(\.shellPid)
        guard ids.count == 20, Set(ids.values).count == 20,
              windows.values.allSatisfy({ $0.available && $0.shellPid > 1 }) else {
            throw ProjectCreation.Issue("Expected 20 unique PTYs")
        }
        try measure("open")
        try await Task.sleep(for:.milliseconds(650))
        try measure("settled")
        try await Task.sleep(for:.milliseconds(1800))
        try measure("idle")
        pane.term.send(txt:"echo marker-$((112+85))\r")
        for _ in 0..<100 {
            if pane.checkShows("marker-197") { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        guard pane.checkShows("marker-197"), let mirror = pane.mirror else {
            throw ProjectCreation.Issue("Expected marker before switch")
        }
        let start = stamp()
        mirror.setEnabled(false)
        let switched = stamp()
        guard pane.term.isUsingMetalRenderer, pane.checkShows("marker-197") else {
            throw ProjectCreation.Issue("Expected a populated fallback surface")
        }
        mirror.setEnabled(true)
        print("FLIP",switched-start,stamp()-switched)
        guard mirror.active, pane.checkShows("marker-197"), windows.mapValues(\.shellPid) == ids else {
            throw ProjectCreation.Issue("Lost shell or screen on renderer change")
        }
        // Run only after all timing samples. These are the extra disposable
        // shells created above, never a terminal from the user's workspace.
        let others = windows.values.filter { $0 !== pane && !$0.term.isHiddenOrHasHiddenAncestor }
        guard let hidden = others.first, let display = hidden.mirror,
              let history = others.dropFirst().first, let original = history.mirror else {
            throw ProjectCreation.Issue("Expected two more visible terminals")
        }
        hidden.isHidden = true
        display.setEnabled(false)
        guard !display.active, !hidden.term.isUsingMetalRenderer else {
            throw ProjectCreation.Issue("A hidden renderer started a Metal thread")
        }
        hidden.term.send(txt:"echo hold-$((97+4))\r")
        for _ in 0..<100 {
            if hidden.checkShows("hold-101") { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        hidden.isHidden = false
        for _ in 0..<100 {
            if hidden.term.isUsingMetalRenderer { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        guard hidden.term.isUsingMetalRenderer, hidden.checkShows("hold-101") else {
            throw ProjectCreation.Issue("Missing output after revealing SwiftTerm")
        }
        history.isHidden = true
        original.setEnabled(false)
        original.setEnabled(true)
        history.isHidden = false
        try await Task.sleep(for:.milliseconds(30))
        guard original.visible, !history.term.isUsingMetalRenderer else {
            throw ProjectCreation.Issue("A cancelled renderer started on reveal")
        }
        history.term.send(txt:"for i in {1..120}; do echo history-$i; done; exit 0\r")
        for _ in 0..<200 {
            if !history.available { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        guard !history.available, history.mirror == nil, history.checkShows("history-120"),
              !history.term.isUsingMetalRenderer,
              let cg = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,
                               wheel1:3,wheel2:0,wheel3:0), let event = NSEvent(cgEvent:cg) else {
            throw ProjectCreation.Issue("Missing history after shell exit")
        }
        history.term.scrollWheel(with:event)
        guard history.term.isUsingMetalRenderer else {
            throw ProjectCreation.Issue("History did not resume accelerated scrolling")
        }
        for (key,pid) in ids where key != history.id {
            guard windows[key]?.shellPid == pid, windows[key]?.available == true else {
                throw ProjectCreation.Issue("Another terminal changed during history scroll")
            }
        }
        print("Hidden output, deferred renderer and exit history OK")
    }
}
#endif
