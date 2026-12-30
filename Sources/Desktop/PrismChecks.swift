import AppKit
import WebKit
import CryptoKit
import LabTerm

extension Host {
    func checkPrism() {
        Task { @MainActor in
            var result: Int32 = 0
            do {
                if ProcessInfo.processInfo.environment["NEKYIA_CHECK_SWARM_CHAT"] == "1" {
                    try await checkSwarmChat()
                } else if CommandLine.arguments.last == "--mobile-only" {
                    try await Task.sleep(for:.milliseconds(700))
                    try await checkMobileWorkspace()
                } else if CommandLine.arguments.last == "--workers-only" {
                    try await Task.sleep(for:.milliseconds(550))
                    try await checkPrismWorkers()
                } else {
                    try await exercisePrism()
                }
                print("Prism checks OK")
            } catch {
                fputs("Prism check failed \(error)\n",stderr)
                result = 1
            }
            shutdown()
            try? await Task.sleep(for:.milliseconds(260))
            try? FileManager.default.removeItem(at:exampleRoot)
            exit(result)
        }
    }

    // AppKit's cacheDisplay excludes CAMetalLayer. For offline visual checks,
    // composite the terminal's current grid using the existing Overview renderer.
    func captureDesk(_ name:String) throws {
        var grids = [NSImageView]()
        defer { grids.forEach { $0.removeFromSuperview() } }
        let workers = workerProjects.flatMap { feeds[$0]?.jobs ?? [] }.compactMap { root.workers.terminal($0.id) }
        for pane in current.displayed.compactMap({ windows[$0] }) + workers {
            guard let image = thumbnail(pane,paint) else { continue }
            let preview = NSImageView(frame:pane.term.frame)
            preview.image = image
            preview.imageAlignment = .alignTopLeft
            preview.imageScaling = .scaleProportionallyUpOrDown
            pane.addSubview(preview)
            grids.append(preview)
        }
        try capture(name)
    }

    private func exercisePrism() async throws {
        struct Failure:Error { let detail:String }
        func expect(_ ok:Bool,_ detail:String) throws {
            guard ok else { throw Failure(detail:detail) }
        }
        func wait(_ ms:Int = 230) async throws {
            try await Task.sleep(for:.milliseconds(ms))
            root.layoutSubtreeIfNeeded()
        }
        func event(_ type:NSEvent.EventType,_ at:NSPoint,_ flags:NSEvent.ModifierFlags = []) throws {
            guard let e = NSEvent.mouseEvent(with:type,location:at,modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                context:nil,eventNumber:0,clickCount:1,pressure:1) else { throw Failure(detail:"mouse") }
            window.sendEvent(e)
        }
        try await wait(650)
        for key in PrismIcons.assets.keys {
            try expect(glyph(key, size: 14)?.isTemplate == true, "packaged icon \(key)")
        }
        try expect(isPrism && examples && workspace.valid && location == .personal, "initial workspace")
        let ids = current.displayed
        let views = ids.compactMap { windows[$0] }
        try expect(Prism.canReattachDesk(workspace) && !Prism.canReattachDesk(Workspace()), "resume live desk only")
        var inactive = workspace
        if let extra = inactive.addTerminal(workspace.projects[0].id) {
            inactive.pin(extra)
            try expect(!Prism.canReattachDesk(inactive), "inactive pin blocks automatic launch")
        }
        let imported = workspace.projects[0].id
        let testRuntime = AgentRuntime(home:exampleRoot.path,inherited:[:],previewTeams:[imported])
        try expect(testRuntime.reports(imported).path.contains("/art.nekyia.DesktopPreview/Teams/") &&
                   testRuntime.reports(workspace.projects[1].id).path.contains("/art.nekyia.PrismStudio/Teams/"),
                   "live bridge continues to use its own project directory")
        try expect(views.count == 3 && views.allSatisfy { $0.available && $0.checkAccelerated }, "3 Metal/PTYS")
        try expect(Set(ids.compactMap { workspace.owner($0)?.id }).count == 2, "cross-project desk")
        let a = views[0], b = views[1], c = views[2]
        let frames = views.map { $0.term.frame }
        let pids = views.map(\.shellPid)
        let mobileResponder = window.firstResponder
        try expect(views.allSatisfy { !$0.mobileRows().isEmpty }, "mobile live PTY screens")
        try expect(views.map(\.shellPid) == pids && views.map { $0.term.frame } == frames &&
                   window.firstResponder === mobileResponder, "mobile preserves desktop attachments")
        try expect(views.allSatisfy { !$0.captionVisible && $0.layer?.borderWidth == 0 }, "default hidden titles")
        try captureDesk("desk")
        let beforePage = window.firstResponder
        root.sidebar.gear.performClick(nil)
        try await wait()
        try expect(settingsPanel?.isVisible == true && settingsPanel?.section == .general, "gear opens settings")
        root.showAppearance()
        try await wait()
        try expect(settingsPanel?.section == .appearance && !root.sidebar.isHidden, "appearance in settings")
        personalize(titles:.split,mono:false)
        try await wait()
        try expect(views.allSatisfy(\.captionVisible), "labels on split panes")
        try captureDesk("quartet-appearance")
        root.applyAppearance(Quartet(theme:.midnight, colors:false, dim:22, contrast:30, reduceMotion:true))
        try await wait()
        try expect(!PrismMotion.enabled && views.allSatisfy {$0.term.nativeBackgroundColor == Quartet.Theme.midnight.screen}, "theme and motion")
        try captureDesk("quartet-midnight")
        root.applyAppearance(Quartet())
        personalize(titles:.command,mono:false)
        settingsPanel?.close()
        try await wait()
        try expect(settingsPanel?.isVisible != true && !root.sidebar.isHidden && window.firstResponder === beforePage &&
                   views.map(\.shellPid) == pids && views.map({$0.term.frame}) == frames, "settings restore focus, geometry and PTYs")
        _ = window.makeFirstResponder(a.term)
        _ = window.makeFirstResponder(nil)
        // Command-line previews can run behind another application. A real
        // click must restore the active terminal before the next keystroke.
        a.term.takeMouseFocus()
        try expect(window.firstResponder === a.term, "recover input after closing settings")
        _ = window.makeFirstResponder(nil)
        if !window.isKeyWindow {window.makeKeyAndOrderFront(nil)}
        window.restoreTerminalIfVacant()
        try expect(window.firstResponder === a.term, "recover vacant terminal focus")
        let field = NSTextField(frame:CGRect(x:12,y:10,width:125,height:23))
        root.addSubview(field)
        _ = window.makeFirstResponder(field)
        window.restoreTerminalIfVacant()
        try expect(field.currentEditor() === window.firstResponder,"leave editor focus intact")
        field.removeFromSuperview()
        _ = window.makeFirstResponder(a.term)
        let overviewName = PrismLanguage.isEnglish ? "Overview" : "Обзор"
        let deskName = PrismLanguage.isEnglish ? "My Desk" : "Мой стол"
        try expect(name(.overview) == overviewName && name(.personal) == deskName,
                   "localized navigation and original desk")
        try expect(NSApp.mainMenu?.items.contains { $0.title == (PrismLanguage.isEnglish ? "File" : "Файл") } == true,
                   "application menu language")
        try expect(completionCue != nil, "system completion sound")
        root.sidebar.projectRow(workspace.projects[0].id)?.disclosure?()
        try expect(root.sidebar.sessionRow(a.id) == nil && current.displayed == ids, "collapse without changing board")
        root.sidebar.projectRow(workspace.projects[0].id)?.disclosure?()
        try expect(root.sidebar.sessionRow(a.id) != nil, "expand without changing board")
        window.commandFlags([.command])
        try await wait()
        try expect(views.allSatisfy { $0.captionVisible && $0.crown.isHidden }, "hold Command")
        try expect(frames == views.map { $0.term.frame } && window.firstResponder === a.term, "unchanged grid and focus")
        try captureDesk("titles")
        window.commandFlags([])
        try expect(views.allSatisfy { !$0.captionVisible }, "release Command")
        window.commandFlags([.command])
        window.endCommand()
        try await wait()
        try expect(views.allSatisfy { !$0.captionVisible }, "shortcut never flashes titles")
        let rows = b.checkRows
        guard let row = rows.firstIndex(where: { $0.contains("float profile") }) else { throw Failure(detail:"sample") }
        func point(_ pane:SessionView,_ col:CGFloat,_ row:Int) -> NSPoint {
            let h = pane.term.motionCellHeight
            return pane.term.convert(CGPoint(x:col * 8,y:pane.term.bounds.height - h * (CGFloat(row)+0.48)),to:nil)
        }
        let start = point(b,1,row), end = point(b,19,row)
        func center(_ view: NSView) -> NSPoint {
            view.convert(CGPoint(x:view.bounds.midX,y:view.bounds.midY),to:nil)
        }
        let other = center(c), originalB = center(b)
        _ = window.makeFirstResponder(nil)
        try event(.leftMouseDown,start)
        try expect(window.firstResponder === b.term, "click reclaims input on the selected terminal")
        try event(.leftMouseDragged,end)
        try event(.leftMouseUp,end)
        // Read the renderer that received the drag, just as checkRows does.
#if ICHOR
        let selection = b.term.native?.selectedText ?? b.term.getSelection() ?? ""
#else
        let selection = b.term.getSelection() ?? ""
#endif
        try expect(selection.contains("profile") && current.focus == b.id && current.displayed == ids,
                   "native selection + focus")
        window.prismInput.contacts.update(2,at:ProcessInfo.processInfo.systemUptime)
        try event(.leftMouseDown,start)
        try event(.leftMouseDragged,NSPoint(x:start.x+1,y:start.y))
        window.prismInput.contacts.update(3,at:ProcessInfo.processInfo.systemUptime)
        try event(.leftMouseDragged,other)
        try event(.leftMouseUp,other)
        try expect(current.displayed == [a.id,c.id,b.id] && current.focus == b.id, "three-finger swap")
        try event(.leftMouseDown,other,[.shift])
        try event(.leftMouseDragged,originalB,[.shift])
        try event(.leftMouseUp,originalB,[.shift])
        try expect(current.displayed == ids, "Shift swap")
        try event(.leftMouseDown,start,[.shift])
        try event(.leftMouseDragged,other,[.shift])
        window.prismInput.cancel()
        try event(.leftMouseUp,other)
        try expect(b.alphaValue == 1 && current.displayed == ids && root.stage.landingFrame == nil,"cancel drag")
        window.prismInput.contacts.update(0,at:ProcessInfo.processInfo.systemUptime)
        let beforeSplit = current
        let destination = a.convert(CGPoint(x:a.bounds.midX,y:a.bounds.maxY-14),to:nil)
        try event(.leftMouseDown,center(b),[.shift])
        try event(.leftMouseDragged,destination,[.shift])
        let preview = root.stage.landingFrame
        try expect(preview != nil && current == beforeSplit && views.map({ $0.term.frame }) == frames,
                   "preview without terminal resize")
        try event(.leftMouseUp,destination,[.shift])
        try await wait()
        try expect(preview == b.frame && root.stage.landingFrame == nil &&
                   b.frame.minY == a.frame.maxY + 8 && b.frame.width == a.frame.width &&
                   c.frame.height == root.stage.bounds.height && window.firstResponder === b.term &&
                   current.valid && views.map(\.shellPid) == pids, "bottom edge split and focus")
        try captureDesk("split-bottom")
        let side = a.convert(CGPoint(x:a.bounds.maxX-12,y:a.bounds.midY),to:nil)
        try event(.leftMouseDown,center(c))
        window.prismInput.contacts.update(3,at:ProcessInfo.processInfo.systemUptime)
        try event(.leftMouseDragged,side)
        let nested = root.stage.landingFrame
        try event(.leftMouseUp,side)
        window.prismInput.contacts.update(0,at:ProcessInfo.processInfo.systemUptime)
        try await wait()
        try expect(nested == c.frame && c.frame.minX == a.frame.maxX+8 &&
                   b.frame.width == root.stage.bounds.width && views.map(\.shellPid) == pids, "nested split")
        try captureDesk("split-right")
        guard let divider = current.dividers(root.stage.bounds.size).first(where: {
            if case .column = $0.0 { return true }
            return false
        })?.1 else { throw Failure(detail:"no nested divider") }
        let down = root.stage.convert(CGPoint(x:divider.midX,y:divider.midY),to:nil)
        let moved = CGPoint(x:down.x+44,y:down.y)
        let oldWidth = a.frame.width, bottomFrame = b.frame
        try event(.leftMouseDown,down)
        try event(.leftMouseDragged,moved)
        try event(.leftMouseUp,moved)
        try await wait()
        try expect(a.frame.width == oldWidth+44 && b.frame == bottomFrame && views.map(\.shellPid) == pids,
                   "nested divider leaves lower pane unchanged")
        modify { $0 = beforeSplit }
        try await wait()
        try expect(views.map({$0.term.frame}) == frames,"original layout restored")
        print("Center swaps, bottom/right drops, preview, nested resize, cancellation and PTYs OK")
        let responder = window.firstResponder
        for _ in 0..<3 { toggleSidebar();toggleSidebar() }
        try expect(!root.navigation.isHidden && window.firstResponder === responder &&
                   views.map(\.shellPid) == pids && views.map({$0.term.frame}) == frames,
                   "interruptible sidebar preserves focus, PTYs and terminal geometry")
        try expect(root.layer?.sublayers?.contains(where:{$0.name == PrismMotion.exitName}) != true,
                   "interrupted rail leaves no copy")
        toggleSidebar()
        try await wait()
        try expect(root.navigation.isHidden, "sidebar hidden")
        try captureDesk("compact")
        toggleSidebar()
        preferences()
        guard let panel = settingsPanel else { throw Failure(detail:"no settings") }
        try await wait()
        try capture("personalization",from:panel.contentView)
        panel.select(.agents)
        try await wait()
        try capture("agent-marks",from:panel.contentView)
        panel.select(.appearance)
        panel.titleMode.selectedSegment = 1
        panel.titleMode.sendAction(panel.titleMode.action,to:panel.titleMode.target)
        try expect(views.allSatisfy { $0.captionVisible } && options.paneTitles == .always, "always visible")
        panel.interfaceFont.selectedSegment = 0
        panel.interfaceFont.sendAction(panel.interfaceFont.action,to:panel.interfaceFont.target)
        try expect(options.monospacedUI, "UI typeface")
        let domain = "art.nekyia.prism.checks.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName:domain) else { throw Failure(detail:"defaults") }
        defer { store.removePersistentDomain(forName:domain) }
        options.save(store)
        try expect(WorkspacePreferences.load(store) == options,"settings persisted")
        panel.restore()
        try expect(options.paneTitles == .command && options.monospacedUI == WorkspacePreferences().monospacedUI, "reset selection")
        panel.close()
        window.makeKeyAndOrderFront(nil)
        show(.overview,animate:false)
        try await wait()
        try await checkDashboard()
        try capture("overview")
        show(.project(workspace.projects[0].id),animate:false)
        try expect(current.displayed.count == 2, "project sessions")
        show(.personal,animate:false)
        try await wait()
        try expect(views.map(\.shellPid) == pids && frames == views.map { $0.term.frame }, "layout restores same PTYs")
        let local = AgentRuntime(home:NSHomeDirectory(),inherited:["PATH":"/usr/bin:/bin:/usr/sbin:/sbin"])
        print("CLI lookup with minimal PATH", AgentKind.allCases.filter { local.has($0) }.map(\.title))
        let settingsFrame = panel.frame
        usagePanel()
        try await wait()
        try expect(panel.frame == settingsFrame,"statistics keeps settings frame")
        guard let stats = panel.usage, panel.section == .statistics, let content = panel.contentView else {
            throw Failure(detail:"statistics should open inside settings")
        }
        stats.cancel()
        let models = UsageSnapshot.settingsModels
        stats.display(.settingsExample())
        try await wait()
        guard let scroller = stats.subviews.compactMap({ $0 as? Scroller }).first,
              let graph = scroller.document.subviews.compactMap({ $0 as? UsageChart }).first,
              let metric = graph.subviews.compactMap({ $0 as? NSSegmentedControl }).first,
              let model = stats.subviews.compactMap({ $0 as? NSPopUpButton }).first(where: { $0.title == L("Все модели","All models") })
        else { throw Failure(detail:"statistics controls") }
        try expect(graph.frame.height > 100 && model.numberOfItems == 5,"model picker & chart")
        try capture("statistics",from:content)
        metric.selectedSegment = UsageMetric.cost.rawValue
        try expect(metric.sendAction(metric.action,to:metric.target),"cost metric")
        model.selectItem(withTitle:models[2])
        try expect(model.sendAction(model.action,to:model.target),"model filter")
        try await wait()
        let filteredChart = scroller.document.subviews.compactMap { $0 as? UsageChart }.first
        let selected = filteredChart?.subviews.compactMap { $0 as? NSSegmentedControl }.first?.selectedSegment
        try expect(selected == UsageMetric.cost.rawValue,"preserve chart metric")
        try capture("statistics-filtered",from:content)
        panel.select(.appearance)
        try expect(stats.isHiddenOrHasHiddenAncestor && content.bounds.width == 790, "restore settings size")
        panel.close()
        try expect(panel.usage == nil && window.attachedSheet == nil, "discard statistics on close")
        window.makeKeyAndOrderFront(nil)
        try await wait()
        try await checkNavigation()
        try await checkAnswers()
        try await checkPrismWorkers()
    }

    private func checkDashboard() async throws {
        guard let dashboard = root.overview.dashboard, root.overview.groups.isEmpty else {
            throw ProjectCreation.Issue("Missing dashboard or old previews active")
        }
        let web = dashboard.web
        func js(_ script:String) async throws -> Bool {
            try await web.evaluateJavaScript(script) as? Bool == true
        }
        func snapshot(_ name:String) async throws {
            let image = try await web.takeSnapshot(configuration:nil)
            guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:])
                else {throw ProjectCreation.Issue("Dashboard snapshot")}
            let dir = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
            try png.write(to:dir.appendingPathComponent(name+".png"))
        }
        for _ in 0..<75 {
            if try await js("document.body?.classList.contains('mounted') === true") {break}
            try await Task.sleep(for:.milliseconds(60))
        }
        guard try await js("""
          document.documentElement.lang === '\(PrismLanguage.isEnglish ? "en":"ru")' &&
          document.querySelectorAll('.project').length === 2 && !document.querySelector('.terminal') &&
          document.documentElement.scrollWidth <= innerWidth && !document.querySelector('.intro .sky')
          """) else {throw ProjectCreation.Issue("Dashboard not ready")}
        _ = try await js("document.querySelector('#editName').click();true")
        try await Task.sleep(for:.milliseconds(250))
        try await snapshot("welcome")
        guard try await js("!document.querySelector('#welcome').hidden") else {throw ProjectCreation.Issue("welcome")}
        _ = try await js("document.querySelector('#name').value='  Tester <b>  ';document.querySelector('#submit').click();true")
        try await Task.sleep(for:.milliseconds(550))
        guard overviewName == "Tester <b>", try await js("document.querySelector('#hello').textContent.includes('Tester <b>') && !document.querySelector('#hello b')") else {
            throw ProjectCreation.Issue("unsafe or unsaved greeting")
        }
        try await snapshot("dashboard")
        _ = try await js("document.querySelector('#find').click();const field=document.querySelector('#search');field.value='Orbit';field.dispatchEvent(new Event('input'));true")
        guard try await js("document.querySelectorAll('.project').length===1 && document.querySelector('.project').textContent.includes('Orbit')") else {throw ProjectCreation.Issue("dashboard search")}
        _ = try await js("document.querySelector('#find').click();true")
        let savedTheme = Quartet.current
        var alternate = savedTheme
        alternate.theme = .midnight
        root.applyAppearance(alternate)
        try await Task.sleep(for:.milliseconds(400))
        guard try await js("getComputedStyle(document.body).backgroundColor === 'rgb(14, 18, 28)' && !document.getAnimations().some(a=>a.effect.getTiming().iterations===Infinity)") else {
            throw ProjectCreation.Issue("Overview did not adopt theme or has an idle loop")
        }
        root.applyAppearance(savedTheme)
        show(.personal,animate:false)
        try await Task.sleep(for:.milliseconds(70))
        guard root.overview.dashboard == nil, web.superview == nil,
              try await js("document.documentElement.classList.contains('paused')") else {
            throw ProjectCreation.Issue("Background dashboard still active")
        }
        show(.overview,animate:false)
        try await Task.sleep(for:.milliseconds(100))
        guard root.overview.dashboard === dashboard, web.superview != nil,
              try await js("!document.documentElement.classList.contains('paused')") else {
            throw ProjectCreation.Issue("Overview resume")
        }
        print("Dashboard OK · theme, no idle loop, localized greeting, no terminal tiles, search")
    }

    private func checkNavigation() async throws {
        func expect(_ condition:Bool, _ issue:String) throws {
            if !condition { throw ProjectCreation.Issue(issue) }
        }
        func key(_ code:UInt16, _ text:String, command:Bool = false) throws {
            guard let active = NSApp.keyWindow,
                  let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:command ? .command : [],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:active.windowNumber,context:nil,
                    characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code) else {
                throw ProjectCreation.Issue("keyboard event")
            }
            NSApp.sendEvent(e)
        }
        let original = workspace, first = original.projects[0], second = original.projects[1]
        let board = current, responder = window.firstResponder, pids = windows.mapValues(\.shellPid)
        let sidebar = root.sidebar
        for i in 1...40 { _ = workspace.include(Project(exampleRoot.appendingPathComponent("Test \(i)"),color:0)) }
        let end = workspace.projects.last!.id
        sidebar.load(self)
        root.layoutSubtreeIfNeeded()
        let rows = workspace.projects.compactMap { sidebar.projectRow($0.id) }
        guard let clip = rows.first?.enclosingScrollView?.contentView else { throw ProjectCreation.Issue("clip") }
        let position = rows[0].convert(CGPoint(x:53,y:14),to:nil)
        sidebar.updateHover(at:position)
        try expect(rows[0].over, "first hovered project")
        for n in 1...24 {
            clip.scroll(to:CGPoint(x:0,y:CGFloat(n*38)))
            try expect(!rows[0].over,"scroll clears the clipped row even without a mouse event")
            sidebar.updateHover(at:position)
            try expect(rows.filter(\.over).count <= 1 && !rows[0].over,"no stale hover after scroll")
        }
        sidebar.updateHover(at:nil)
        try expect(!rows.contains(where:\.over),"clear hover on exit")
        let pin = projectMenu(end)
        guard let pinIndex = pin.items.firstIndex(where:{$0.title == L("Закрепить проект","Pin Project")}) else {
            throw ProjectCreation.Issue("pin command")
        }
        pin.performActionForItem(at:pinIndex)
        root.layoutSubtreeIfNeeded()
        try expect(navigationProjects.first?.id == end && current == board && workspace.pins == original.pins &&
                   window.firstResponder === responder && sidebar.projectRow(end)?.visibleRect.isEmpty == false,
                   "pin moves project to top without moving a terminal")
        sortProjects(.name)
        root.layoutSubtreeIfNeeded()
        // The sample projects are NEKYIA and Orbit. The pinned Test 40 stays first.
        try expect(navigationProjects.prefix(3).map(\.id) == [end,first.id,second.id],"pin above sorted projects")
        try captureDesk("pinned")
        try key(40,"k",command:true)
        try await Task.sleep(for:.milliseconds(150))
        guard let panel = quickOpen, panel.isKeyWindow, let editor = panel.firstResponder as? NSTextView else {
            throw ProjectCreation.Issue("search shortcut or focus")
        }
        guard let file = NSApp.mainMenu?.items.compactMap(\.submenu).first(where:{ $0.items.contains { $0.keyEquivalent == "t" } }) else {
            throw ProjectCreation.Issue("file menu")
        }
        file.update()
        let actions = file.items.filter { ["t","T","o","O"].contains($0.keyEquivalent) }
        try expect(Set(actions.map(\.keyEquivalent)) == ["t","T","o","O"] && actions.allSatisfy { !$0.isEnabled },
                   "workspace commands belong to the main window and distinguish Shift")
        try key(17,"t",command:true)
        try key(18,"1",command:true)
        try expect(quickOpen === panel && panel.isKeyWindow && current == board &&
                   windows.mapValues(\.shellPid) == pids,"a background shortcut changed the desk behind search")
        editor.insertText("Test 40",replacementRange:NSRange(location:NSNotFound,length:0))
        try expect(panel.results.first?.target == .project(end),"find pinned project")
        try expect(current == board && windows.mapValues(\.shellPid) == pids,"typing never opens a PTY")
        try capture("search",from:panel.contentView)
        editor.selectAll(nil)
        editor.insertText("not-a-match",replacementRange:NSRange(location:NSNotFound,length:0))
        try expect(panel.results.isEmpty,"empty results")
        try key(36,"\r")
        try expect(quickOpen === panel && current == board,"no implicit choice on empty query")
        try key(53,"\u{1b}")
        // AppKit restores the key window asynchronously after closing a child panel.
        for _ in 0..<40 {
            if quickOpen == nil, window.firstResponder === responder, window.isKeyWindow { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        try expect(quickOpen == nil && window.firstResponder === responder && window.isKeyWindow,"restore on Escape")
        file.update()
        try expect(actions.filter { $0.keyEquivalent != "O" }.allSatisfy(\.isEnabled), "workspace commands restored")
        try key(40,"k",command:true)
        try await Task.sleep(for:.milliseconds(150))
        guard let search = quickOpen, let query = search.firstResponder as? NSTextView else {
            throw ProjectCreation.Issue("settings search")
        }
        query.selectAll(nil)
        query.insertText("> install",replacementRange:NSRange(location:NSNotFound,length:0))
        try expect(search.results.first?.target == .settingsPage(.agents),"agent installation is discoverable")
        try key(36,"\r")
        try await Task.sleep(for:.milliseconds(180))
        try expect(quickOpen == nil && settingsPanel?.section == .agents && settingsPanel?.isKeyWindow == true,
                   "open agent settings from search")
        try key(17,"t",command:true)
        try key(18,"1",command:true)
        try expect(settingsPanel?.isKeyWindow == true && current == board && windows.mapValues(\.shellPid) == pids,
                   "settings never mutate the workspace behind them")
        settingsPanel?.close()
        for _ in 0..<40 {
            if window.firstResponder === responder, window.isKeyWindow { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        try expect(window.firstResponder === responder && window.isKeyWindow,"return from settings to the same terminal")
        let sheet = NSPanel(contentRect:CGRect(x:0,y:0,width:320,height:110),styleMask:[.titled],backing:.buffered,defer:false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet,completionHandler:nil)
        for _ in 0..<50 {
            if sheet.isKeyWindow { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        try expect(sheet.isKeyWindow && window.attachedSheet === sheet,"test sheet became key")
        try key(17,"t",command:true)
        try key(18,"1",command:true)
        try expect(sheet.isKeyWindow && current == board && windows.mapValues(\.shellPid) == pids,
                   "no terminal, focus, or project change behind sheets")
        window.endSheet(sheet)
        for _ in 0..<50 {
            if window.attachedSheet == nil, window.isKeyWindow, window.firstResponder === responder { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        try expect(window.firstResponder === responder && window.isKeyWindow,"return from sheet to the same terminal")
        toggleProjectPin(end)
        for p in workspace.projects.dropFirst(2) { workspace.exclude(p.id) }
        show(.overview,animate:false)
        try expect(root.overview.dashboard?.projectIDs == [first.id,second.id] && root.overview.groups.isEmpty,"overview follows sort")
        try key(21,"4",command:true)
        try expect(location == .project(second.id),"project shortcuts follow the sidebar")
        sortProjects(.recent)
        try expect(navigationProjects.first?.id == second.id,"most recently visited")
        show(.personal,animate:false)
        toggleSidebar()
        try key(40,"л",command:true)
        try await Task.sleep(for:.milliseconds(120))
        guard let next = quickOpen, let field = next.firstResponder as? NSTextView else {
            throw ProjectCreation.Issue("search when sidebar hidden")
        }
        field.insertText(first.title.lowercased() + " zsh",replacementRange:NSRange(location:NSNotFound,length:0))
        try expect(next.results.count == 2,"filter on project and session")
        try key(125,"\u{f701}")
        try key(36,"\r")
        try await Task.sleep(for:.milliseconds(90))
        try expect(quickOpen == nil && current.focus == first.sessions[1].id && root.navigation.isHidden &&
                   location == .personal && window.firstResponder === windows[first.sessions[1].id]?.term &&
                   windows.mapValues(\.shellPid) == pids,"select existing session on the personal desk")
        workspace = original
        show(.personal,animate:false)
        print("Scroll, project pin, sort, overview, shortcuts, search and unchanged PTYs OK")
    }

    private func checkPrismWorkers() async throws {
        switchSpace()
        let tools = exampleRoot.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at:tools,withIntermediateDirectories:true)
        for name in ["codex","pi"] {
            let executable = tools.appendingPathComponent(name)
            let probe = name == "codex" ? Self.testCodexProbe : ""
            let script = "#!/bin/sh\n" + probe + "\necho LEADER-READY\nexec /bin/cat\n"
            try script.write(to:executable,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
        }
        let leader = Session("Lead",agent:.codex)
        var p = Project(exampleRoot.appendingPathComponent("Studio"),color:0,sessions:[leader])
        p.team = ProjectTeam(leader:leader.id,roster:TeamRoster(slots:[TeamSlot(kind:.pi,quantity:5)]),isolated:false)
        _ = workspace.include(p)
        workspace.pin(leader.id)
        show(.personal,animate:false)
        for _ in 0..<50 {
            if let pane = windows[leader.id], pane.shellPid > 1, pane.available,
               pane.checkShows("LEADER-READY") {
                try await checkActivity(pane,project:p)
                try await checkWorkerTerminal(p,leader:pane,tools:tools)
                return
            }
            try await Task.sleep(for:.milliseconds(50))
        }
        guard let pane = windows[leader.id] else { throw ProjectCreation.Issue("leader pane missing from desk") }
        throw ProjectCreation.Issue("leader test PTY: started \(pane.started), failed \(pane.failed), connected \(pane.available), pid \(pane.shellPid), rows \(pane.checkRows.count)")
    }

    // checkPrismWorkers has connected this pane to its own /bin/cat fixture.
    private func checkActivity(_ pane:SessionView,project:Project) async throws {
        guard testing, workspace.owner(pane.id)?.id == project.id, project.url.path.hasPrefix(exampleRoot.path)
        else { throw ProjectCreation.Issue("unexpected activity fixture") }
        let sidebar = root.sidebar
        let pid = pane.shellPid, frame = pane.term.frame, focus = window.firstResponder
        func wait(_ signal:AgentActivity) async throws {
            for _ in 0..<55 {
                if pane.activity == signal { root.layoutSubtreeIfNeeded(); return }
                try await Task.sleep(for:.milliseconds(50))
            }
            throw ProjectCreation.Issue("activity timeout \(signal) · \(pane.activity)")
        }
        func emit(_ message:String) {
            pane.send(source:pane.term,data:Array((message+"\n").utf8)[...])
        }
        if sidebar.sessionRow(pane.id) == nil {sidebar.projectRow(project.id)?.disclosure?()}
        emit("Working (1s • esc to interrupt)")
        try await wait(.working)
        guard sidebar.sessionRow(pane.id)?.activity == .working else {throw ProjectCreation.Issue("missing child stars")}
        try await Task.sleep(for:.milliseconds(550))
        try capture("activity-row",from:sidebar)
        sidebar.projectRow(project.id)?.disclosure?()
        guard sidebar.projectRow(project.id)?.activity == .working else {throw ProjectCreation.Issue("missing project stars")}
        try capture("activity-folded",from:sidebar)
        emit("Would you like to run this command?\n1. Yes, proceed (y)\nEnter to confirm or esc to cancel")
        try await wait(.waiting)
        sidebar.projectRow(project.id)?.disclosure?()
        guard sidebar.sessionRow(pane.id)?.activity == .waiting else {throw ProjectCreation.Issue("missing approval ring")}
        emit(String(repeating:"\n",count:18)+"LEADER-READY")
        try await wait(.idle)
        emit(String(repeating:"\n",count:100)+"Working (2s • esc to interrupt)")
        try await wait(.working)
        // WorkerCheck expects this sentinel on the visible screen, even
        // after the preceding stress input has scrolled the first one away.
        emit("Worked for 2s\nLEADER-READY")
        try await wait(.idle)
        guard pane.shellPid == pid, pane.term.frame == frame, window.firstResponder === focus,
              sidebar.sessionRow(pane.id)?.activity == .idle else {throw ProjectCreation.Issue("activity changed terminal")}
        print("Activity OK · PTY, folded project, approval, idle, focus and size")
    }

    private func checkAnswers() async throws {
        let lead = Session("Разработка",agent:.codex)
        let other = Session("Проверка",agent:.codex)
        var project = Project(exampleRoot.appendingPathComponent("Roles"),color:0,sessions:[lead,other])
        project.team = ProjectTeam(leader:lead.id,profiles:[.pi],isolated:false)
        _ = workspace.include(project)
        defer { feeds.removeValue(forKey:project.id); workspace.exclude(project.id) }
        let ink = NSMenuItem()
        let responder = window.firstResponder
        let running = windows.mapValues(\.shellPid)
        guard agentInkMode == 2 else {throw ProjectCreation.Issue("Restore should enable Mono")}
        setAgentInk(0)
        toggleAgentInk(ink)
        let leader = SessionView(lead,folder:project.url,host:self)
        guard leader.term.usesAgentInk, ink.state == .on,
              windows.values.filter({$0.kind == .zsh}).allSatisfy({!$0.term.usesAgentInk}) else {
            throw ProjectCreation.Issue("Agent colors must exclude shells")
        }
        toggleAgentInk(ink)
        leader.updateAgentInk()
        guard !leader.term.usesAgentInk, ink.state == .off, responder === window.firstResponder,
              running == windows.mapValues(\.shellPid) else {throw ProjectCreation.Issue("Color toggle changed session or focus")}
        setAgentInk(2)
        leader.updateAgentInk()
        print("Agent colors OK · Mono by default, shell, focus, PTYs")
        let peer = SessionView(other,folder:project.url,host:self)
        options.paneTitles = .always
        leader.configure()
        peer.configure()
        guard leader.captionText == lead.displayName, !leader.crown.isHidden, peer.crown.isHidden else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        root.sidebar.load(self)
        let dir = runtime.reports(project.id)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let token = dir.appendingPathComponent(".reply-"+lead.id.uuidString.lowercased())
        func publish(_ digit:String) throws {
            let tmp = dir.appendingPathComponent(UUID().uuidString)
            try Data(String(repeating:digit,count:24).utf8).write(to:tmp)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:tmp.path)
            guard rename(tmp.path,token.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        try publish("a")
        feeds[project.id] = WorkerFeed(project.id,host:self)
        try await Task.sleep(for:.milliseconds(180))
        receivedAnswer(other.id,in:project.id)
        guard !hasReplies else { throw CocoaError(.validationMultipleErrors) }
        try publish("b")
        try await Task.sleep(for:.milliseconds(350))
        let sidebar = root.sidebar
        guard unreadReplies == [lead.id], let row = sidebar.projectRow(project.id), row.hasReply else {
            throw CocoaError(.fileReadUnknown)
        }
        row.disclosure?()
        guard sidebar.sessionRow(lead.id)?.hasReply == true, sidebar.sessionRow(other.id)?.hasReply == false,
              sidebar.projectRow(project.id)?.hasReply == false else { throw CocoaError(.fileReadCorruptFile) }
        let sample = Surface()
        sample.frame = CGRect(x:0,y:0,width:700,height:92)
        sample.layer?.backgroundColor = NSColor.black.cgColor
        for (i,pane) in [leader,peer].enumerated() {
            pane.isHidden = false
            pane.frame = CGRect(x:CGFloat(i)*355,y:8,width:345,height:80)
            sample.addSubview(pane)
        }
        try capture("roles",from:sample)
        try captureDesk("reply")
        markRead(lead.id)
        try publish("b")
        try await Task.sleep(for:.milliseconds(200))
        guard !hasReplies else { throw CocoaError(.validationMultipleErrors) }
    }
}


extension Host {
    /// Exercise the packaged resources and real panes without opening a port.
    private func checkMobileWorkspace() async throws {
        struct Failure:Error { let detail:String }
        func expect(_ value:Bool,_ detail:String) throws {
            if !value { throw Failure(detail:detail) }
        }
        guard testing, examples, let parent = MobileProjects.Root(exampleRoot),
              let resources = Bundle.main.resourceURL, let url = URL(string:"https://fixture.test:9443/") else {
            throw Failure(detail:"isolated workspace")
        }
        let gate = try MobileGate(url:url,resources:resources.appendingPathComponent("Mobile"))
        let locked = MobileWorkspace(host:self,gate:gate,writable:false,parent:nil)
        let list = ["action":"state","tab":"projects"]
        let create = ["action":"create","agent":AgentKind.zsh.rawValue,"name":"From phone","request":UUID().uuidString]
        try expect(gate.perform?(list)["error"] as? String == "closed","unpaired")
        let key = P256.Signing.PrivateKey()
        let body = try JSONSerialization.data(withJSONObject:["action":"pair","ticket":gate.code ?? "",
            "key":key.publicKey.x963Representation.base64EncodedString()])
        let headers = ["host":"fixture.test:9443","origin":"https://fixture.test:9443","x-nekyia":"1","content-type":"application/json"]
        try expect(gate.handle(MobileRequest(method:"POST",path:"/api",headers:headers,body:body)).status == 200,"pair")
        try expect(gate.perform?(create)["error"] as? String == "readonly","creation opt-in")
        locked.close()
        let phone = MobileWorkspace(host:self,gate:gate,writable:true,parent:parent)
        defer { phone.close(); gate.revoke() }
        guard let api = gate.perform, let projects = api(list)["projects"] as? [MobileGate.Object] else {
            throw Failure(detail:"projects")
        }
        try expect(projects.compactMap { $0["id"] as? String } == navigationProjects.map { $0.id.uuidString },"sidebar order")
        let desk = current.displayed, pids = desk.map { windows[$0]?.shellPid }
        let focus = window.firstResponder
        let ids = desk.compactMap { workspace.owner($0)?.id.uuidString }
        guard let a = ids.first, let b = ids.first(where:{ $0 != a }) else { throw Failure(detail:"two projects") }
        let first = api(["action":"state","project":a])
        let second = api(["action":"state","project":b])
        try expect(first["ticket"] != nil && second["ticket"] != nil,"live panes")
        try expect(api(["action":"send","project":a,"ticket":first["ticket"]!,"id":first["current"]!,"text":"stale"])["error"] as? String == "stale","stale input")
        try expect(api(["action":"step","project":a])["error"] as? String == "stale","stale plan")
        try expect(api(["action":"state","project":UUID().uuidString])["error"] as? String == "project","missing project")
        try expect(api(create)["ok"] as? Bool == true && api(create)["ok"] as? Bool == true,"repeat create")
        for _ in 0..<120 {
            try await Task.sleep(for:.milliseconds(100))
            guard let result = api(list)["creation"] as? MobileGate.Object, result["status"] as? String != "pending" else { continue }
            guard let id = result["project"] as? String, let uuid = UUID(uuidString:id),
                  let project = workspace.project(uuid), let sid = project.sessions.first?.id else {
                throw Failure(detail:"create \(result["error"] ?? "unknown")")
            }
            try expect(navigationProjects.count == projects.count + 1 && project.url.lastPathComponent == create["name"],"single new project")
            try expect(FileManager.default.fileExists(atPath:project.path + "/.git"),"Git repository")
            try await Task.sleep(for:.milliseconds(450))
            let view = api(["action":"state","project":id])
            try expect(view["current"] as? String == sid.uuidString && view["ticket"] != nil && windows[sid]?.isHidden == true,"background terminal")
            try expect(location == .personal && current.displayed == desk && desk.map { windows[$0]?.shellPid } == pids &&
                       window.firstResponder === focus,"desktop state")
            gate.revoke()
            try expect(api(list)["error"] as? String == "closed","revoked")
            return
        }
        throw Failure(detail:"mobile creation timed out")
    }
}

extension Host {
    // Isolated example terminals only. No project channel calls or agent launches.
    private func checkSwarmChat() async throws {
        struct Failure: Error { let detail: String }
        func expect(_ ok: Bool, _ detail: String) throws {
            if !ok { throw Failure(detail: detail) }
        }
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(220))
            root.layoutSubtreeIfNeeded()
        }
        try await settle()
        try expect(testing && examples && workspace.projects.count >= 2, "missing example workspace")
        let project = workspace.projects[0]
        let target = ProjectChannel(project, host:self)
        show(.project(project.id), animate:false)
        try await settle()
        let pids = current.displayed.compactMap { windows[$0]?.shellPid }
        let full = root.stage.frame
        func fixture(_ seq:Int, ended:Bool = false) throws -> SwarmSnapshot {
            let first = L("Проверю установку на чистой системе.", "I’ll check installation on a fresh system.")
            let events: [[String:Any]] = [
                ["kind":"peer","seq":1,"member":"a","author":"1 · codex","round":1,"to":"all","text":first],
                ["kind":"peer","seq":2,"member":"b","author":"2 · opencode","round":1,"to":"a",
                 "text":L("Я возьму восстановление терминалов. Проверь ещё запуск без сети.", "I’ll take terminal recovery. Could you check offline startup too?")],
                ["kind":"user","seq":3,"author":"user","to":"a","round":1,"replyTo":1,"quote":first,
                 "text":L("Проверь и первый запуск без доступа к папке проекта.", "Include the first launch without access to the project folder.")],
                ["kind":"peer","seq":4,"member":"c","author":"3 · codex","round":2,"to":"all",
                 "text":L("После переоткрытия окна все три сессии на месте.", "All three sessions survived reopening the window.")],
                ["kind":"peer","seq":5,"member":"a","author":"1 · codex","round":2,"to":"user","text":"OK"],
                ["kind":"peer","seq":6,"member":"b","author":"2 · opencode","round":2,"to":"user","text":"OK"]
            ]
            return try SwarmSnapshot(["id":"demo", "status":ended ? "done":"running", "chat":true,
                "live":true, "eventSeq":seq, "round":2, "rounds":3, "maxPeers":8,
                "task":L("Проверьте первый запуск.", "Review the first launch."),
                "members":[["id":"a","name":"Jack","profile":"codex","status":"running"],
                           ["id":"b","name":"Grace","profile":"opencode","status":"running"],
                           ["id":"c","name":"Oliver","profile":"codex","status":"running"]],
                "events":Array(events.prefix(seq))])
        }
        showSwarmChat(target, try fixture(4))
        try await settle()
        guard let chat = root.swarmChat else { throw Failure(detail:"missing chat") }
        try expect(chat.view.frame.minX > root.stage.frame.maxX && chat.view.frame.width >= 300, "chat layout")
        try expect(chat.view.frame.maxX == full.maxX && root.stage.frame.minX == full.minX &&
                   root.stage.frame.width + 9 + chat.view.frame.width == full.width, "trailing chat inside the desk")
        try captureDesk("swarm-desk")
        try capture("swarm-chat", from:chat.view)
        chat.view.focusComposer()
        guard let input = window.firstResponder as? NSTextView, input.isDescendant(of:chat.view) else {
            throw Failure(detail:"chat composer focus")
        }
        var sent: [(String, String, Int?)] = []
        chat.view.onSend = { sent.append(($0, $1, $2)) }
        func type(_ text:String) {
            input.insertText(text, replacementRange:NSRange(location:NSNotFound,length:0))
        }
        func key(_ code:UInt16, _ text:String, _ flags:NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                context:nil, characters:text, charactersIgnoringModifiers:text, isARepeat:false,
                keyCode:code) else { throw Failure(detail:"missing keyboard event") }
            window.sendEvent(event)
        }
        type("@Jcak verify")
        try key(36, "\r")
        try expect(sent.isEmpty && input.string == "@Jcak verify", "unknown name broadcast")
        input.selectAll(nil)
        type("@Codex")
        try await settle()
        try capture("swarm-mention", from:chat.view)
        try key(125, "\u{F701}")
        try key(36, "\r")
        try expect(input.string.isEmpty && sent.isEmpty, "mention selection")
        type("Check")
        try key(36, "\r", .shift)
        type("again")
        try key(36, "\r")
        try expect(sent.count == 1 && sent.first?.0 == "Check\nagain" && sent.first?.1 == "c" &&
                   sent.first?.2 == nil, "direct send to second Codex")
        chat.view.didSend()
        func replyButton(_ view:NSView) -> NSButton? {
            if let b = view as? NSButton, !b.isHidden, b.title == L("Ответить","Reply") { return b }
            for child in view.subviews {
                if let b = replyButton(child) { return b }
            }
            return nil
        }
        guard let reply = replyButton(chat.view) else { throw Failure(detail:"missing reply") }
        reply.performClick(nil)
        type("Thanks")
        try await settle()
        try capture("swarm-reply", from:chat.view)
        try key(36, "\r")
        try expect(sent.count == 2 && sent.last?.2 != nil && sent.last?.1 != "all", "reply routing")
        chat.view.didSend()
        type("@Grace")
        try key(36, "\r")
        type("Update")
        try key(36, "\r")
        try expect(sent.count == 3 && sent.last?.1 == "b" && sent.last?.0 == "Update", "address by name")
        chat.view.didSend()
        type("Draft")
        chat.toggle()
        try await settle()
        try expect(chat.view.superview == nil && root.stage.frame == full, "collapse must restore stage")
        chat.observe(try fixture(6))
        try expect(chat.unread == 2, "unread count \(chat.unread)")
        try captureDesk("swarm-unread")
        chat.toggle()
        try await settle()
        try expect(input.string == "Draft" && chat.unread == 0, "draft/read on expand \(chat.unread)")
        show(.project(workspace.projects[1].id), animate:false)
        try await settle()
        try expect(root.swarmChat == nil && chat.view.superview == nil, "chat leaked into another project")
        show(.project(project.id), animate:false)
        try await settle()
        try expect(root.swarmChat === chat && input.string == "Draft", "draft after project switch")
        window.setContentSize(NSSize(width:920,height:590))
        try await settle()
        try captureDesk("swarm-compact")
        try expect(chat.view.frame.width >= 300 && root.stage.frame.width >= 230, "compact width")
        chat.observe(try fixture(6,ended:true))
        try await settle()
        try expect(!input.isEditable, "ended run still editable")
        try expect(pids == current.displayed.compactMap { windows[$0]?.shellPid }, "terminal identity")
        forgetSwarm(project.id)
        try await settle()
        try expect(chat.view.superview == nil && root.swarmChat == nil, "chat teardown")
    }
}
