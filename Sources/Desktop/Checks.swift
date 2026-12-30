import AppKit
import SQLite3
import LabTerm
import WorkspaceKit

extension Host {
    static let testCodexProbe = #"""
    if [ "$1" = mcp ]; then
        case "$*" in
        *mcp_servers.nekyia=*|*mcp_servers=*) echo '[{"name":"nekyia","enabled":true}]' ;;
        *) echo '[]' ;;
        esac
        exit 0
    fi
    """#

    func startChecks() {
        Task { @MainActor in
            do { try await checkDesktop(); print("Desktop checks OK") }
            catch {
                fputs("Desktop error \(error)\n", stderr)
                shutdown()
                exit(1)
            }
            shutdown()
            try? await Task.sleep(for: .milliseconds(300))
            try? FileManager.default.removeItem(at: exampleRoot)
            exit(0)
        }
    }
    func capture(_ file: String, from view: NSView? = nil) throws {
        guard testing, CommandLine.arguments.count == 3, CommandLine.arguments[2] != "--workers-only" else { return }
        let surface = view ?? root
        surface.layoutSubtreeIfNeeded()
        let rect = surface.bounds
        guard let bitmap = surface.bitmapImageRepForCachingDisplay(in: rect) else { throw CocoaError(.fileWriteUnknown) }
        surface.cacheDisplay(in: rect, to: bitmap)
        let url = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).appendingPathComponent(file+".png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    private func checkDesktop() async throws {
        struct Failure: Error { let issue: String }
        func require(_ condition: Bool, _ detail: String) throws {
            if !condition { throw Failure(issue: detail) }
        }
        func wait() async throws {
            try await Task.sleep(for: .milliseconds(420))
            root.layoutSubtreeIfNeeded()
        }
        // Resolve the actual AppKit hit target even when another application
        // has focus. Keep the original receiver for the whole drag.
        func send(_ kinds: [NSEvent.EventType], from a: NSPoint, to b: NSPoint,
                  via: NSPoint? = nil, flags: NSEvent.ModifierFlags = [], duringDrag: (() throws -> Void)? = nil) throws {
            guard let receiver = root.hitTest(a) else { throw Failure(issue: "hit outside content") }
            let foreground = NSApp.isActive && window.isKeyWindow && window.occlusionState.contains(.visible)
            let route = foreground ? "window" : "view"
            print("\(route) → \(type(of: receiver))")
            for (i, kind) in kinds.enumerated() {
                let position = kind == .leftMouseDown ? a : (i == 1 ? via ?? b : b)
                guard let event = NSEvent.mouseEvent(with: kind, location: position,
                    modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { throw Failure(issue: "event") }
                if foreground {
                    window.sendEvent(event)
                } else {
                    switch kind {
                    case .mouseMoved: receiver.mouseMoved(with: event)
                    case .leftMouseDown: receiver.mouseDown(with: event)
                    case .leftMouseDragged: receiver.mouseDragged(with: event)
                    case .leftMouseUp: receiver.mouseUp(with: event)
                    default: throw Failure(issue: "unexpected event")
                    }
                }
                if kind == .leftMouseDragged { try duringDrag?() }
            }
        }
        func click(_ view: NSView, modifiers: NSEvent.ModifierFlags = []) throws {
            let p = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            try send([.leftMouseDown,.leftMouseUp], from: p, to: p, flags: modifiers)
        }
        func drag(_ src: NSView, _ start: CGPoint, _ dst: NSView, _ end: CGPoint) throws {
            try send([.leftMouseDown,.leftMouseDragged,.leftMouseUp],
                     from: src.convert(start, to: nil), to: dst.convert(end, to: nil))
        }
        try await wait()
        try require(workspace.valid && root.overview.groups.count == 3, "overview")
        try require(windows.values.allSatisfy { !$0.started }, "premature shell")
        try capture("overview")
        preferences()
        try await wait()
        guard let panel = settingsPanel, let content = panel.contentView else { throw Failure(issue: "style panel") }
        try capture("settings", from: content)
        for category in SettingsSection.allCases {
            let point = NSPoint(x:92,y:71+category.rawValue*38)
            guard let link = content.hitTest(content.convert(point,to:content.superview)) as? NSButton else {
                throw Failure(issue:"settings sidebar hit test")
            }
            link.performClick(nil)
            try require(panel.section == category,"settings sidebar navigation")
            try await Task.sleep(for:.milliseconds(80))
            try capture("settings-\(category)",from:content)
        }
        func sendControl(_ control:NSControl) throws {
            try require(control.sendAction(control.action,to:control.target),"settings action")
        }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        func slide(_ control:NSSlider, _ amount:Int) throws {
            control.integerValue = amount
            try sendControl(control)
        }
        func near(_ value:CGFloat?,_ expected:CGFloat) -> Bool { abs((value ?? -1)-expected) < 0.001 }
        func bare(_ backdrop:PaneBackground) -> Bool {
            backdrop.material.isHidden && backdrop.lens?.isHidden != false
        }
        panel.select(.appearance)
        try slide(panel.windowSlider,100)
        try slide(panel.sidebarSlider,0)
        try slide(panel.terminalSlider,39)
        try require(root.sidebarBackground.pigmentAlpha == 1 && bare(root.sidebarBackground) &&
                    near(root.layer?.backgroundColor?.alpha,reduced ? 1 : 0.01) &&
                    root.sidebar.alphaValue == 1 && window.alphaValue == 1 && window.backgroundColor?.alphaComponent == 0,
                    "opaque sidebar over bare window")
        try require(!root.subviews.contains { $0 is NSVisualEffectView }, "shared backdrop covers the desktop")
        try slide(panel.windowSlider,0)
        try slide(panel.sidebarSlider,100)
        try require(bare(root.sidebarBackground) && root.sidebarBackground.pigmentAlpha == (reduced ? 1 : 0) &&
                    root.layer?.backgroundColor?.alpha == 1 && style.terminalTransparency == 39,
                    "clear sidebar on an opaque window")
        // Test the actual backing layer. An equally colored layer in the
        // gaps alone would make transparent panels reveal the desktop.
        func checkWindowFill(_ alpha: CGFloat) throws {
            guard let base = root.layer else { throw Failure(issue:"missing window layer") }
            try require(base.bounds == root.bounds && base.mask == nil && base.opacity == 1 &&
                        window.hasShadow == (reduced || alpha == 1) &&
                        near(base.backgroundColor?.alpha,reduced ? 1 : alpha),
                        "the fill must cover the whole window under every panel")
        }
        try checkWindowFill(1)
        panel.restore()
        try require(style == DesktopStyle(), "reset all three transparency sliders")
        panel.select(.general)
        panel.github.state = .off
        panel.sound.state = .off
        try sendControl(panel.sound)
        try require(!options.autoRepository && !options.completionSound && soundMenuItem?.state == .off,"project and sound preferences")
        panel.select(.agents)
        panel.isolate.state = .on
        panel.firstAgent.selectItem(at:AgentKind.allCases.count)
        try sendControl(panel.firstAgent)
        try require(options.isolatedWorkers && options.firstAgent == .zsh,"default profile")
        panel.select(.browser)
        panel.widthControl.integerValue = 69
        try sendControl(panel.widthControl)
        panel.newTab.state = .off
        try sendControl(panel.newTab)
        try require(abs(options.browserWidth-0.69)<0.001 && !options.newLocalTab,"browser defaults")
        options = WorkspacePreferences()
        saveOptions()
        panel.select(.appearance)
        print("Verified settings categories, agent, GitHub, sound, browser and isolation defaults.")
        try require(window.effectiveAppearance.bestMatch(from: [.aqua,.darkAqua]) == .darkAqua, "dark only")
        panel.close()
        window.makeKeyAndOrderFront(nil)
        try await wait()
        let project = workspace.projects[0]
        let first = project.sessions[0].id, second = project.sessions[1].id
        let target = Location.project(project.id)
        try click(root.overview.groups[0].tiles[0])
        try require(location == target && current.focus == first,"clicking preview content")
        try await wait()
        guard let a = windows[first], let b = windows[second] else { throw Failure(issue: "sessions") }
        for _ in 0..<5 {
            if a.shellPid > 0 && b.shellPid > 0 { break }
            try await wait()
        }
        let pid = a.shellPid
        try require(pid > 0 && a.available && b.available && pid != b.shellPid, "PTY startup \(pid) \(a.available) \(b.shellPid) \(b.available)")
        try require(a.term.isUsingMetalRenderer && window.firstResponder === a.term, "renderer / focus")
        try await checkBrowser(a)
        a.term.send(txt: "draft-Ж")
        try await wait()
        let grip = CGPoint(x: 16,y: 16)
        try drag(a, grip, root.sidebar.personal, CGPoint(x: 40,y: 18))
        try require(workspace.pins.contains(first), "drag to personal")
        let stage = root.stage
        let middle = CGPoint(x: stage.bounds.midX,y: stage.bounds.midY)
        try drag(stage,middle,stage,CGPoint(x: middle.x-55, y: middle.y))
        stage.layoutSubtreeIfNeeded()
        try require(current.geometry.x[1] < 0.49, "drag to resize")
        try drag(a, grip, b, CGPoint(x: 100,y: 100))
        try require(current.order == [second,first], "drag to swap")
        let original = current
        try click(root.sidebar.personal)
        try require(location == .personal && current.focus == first, "sidebar click")
        try await wait()
        try capture("personal")
        try require(a.shellPid == pid && window.firstResponder === a.term, "session transfer")
        modify { $0.hide(second) }
        modify { $0.expand(first) }
        b.term.send(txt: "only-second\r")
        try await wait()
        try require(b.term.terminalStateSnapshot().visibleRows.contains { $0.text.contains("only-second") }, "hidden PTY")
        try require(workspace.project(project.id)?.board == original, "changed source board")
        show(target)
        try await wait()
        let text = a.term.terminalStateSnapshot().visibleRows.map(\.text).joined()
        try require(text.contains("draft-Ж") && !text.contains("only-second"),"draft isolation")
        try require(current == original && a.shellPid == pid, "source layout")
        show(.overview)
        try await wait()
        try require(!a.term.hasMarkedText(), "input state")
        style.palette = .midnight
        style.accent = 0xffab82
        style.fontSize = 15
        style.font = .menlo
        style.multicolor = false
        glassEnabled = false
        applyLook()
        window.setContentSize(.init(width: 920,height: 590))
        try await wait()
        try require(a.term.font.pointSize == 15 && paint.color(2) == paint.accent, "appearance update")
        try capture("midnight")
        preferences()
        try await wait()
        try capture("settings-updated", from: content)
        let customized = style
        panel.restore()
        try require(style.palette == .graphite && style.font == .menlo && style.fontSize == 15,
                    "appearance reset must keep terminal settings")
        style = customized
        panel.select(.terminal)
        panel.restore()
        try require(style.palette == .midnight && style.fontSize == 13 && style.font == .system,
                    "terminal reset must keep appearance")
        panel.select(.appearance)
        style = customized
        applyLook()
        panel.close()
        window.makeKeyAndOrderFront(nil)
        let orbit = workspace.projects[1].sessions[0].id
        guard let untouched = windows[orbit] else { throw Failure(issue: "unopened session") }
        let screen = untouched.term.terminalStateSnapshot()
        try require(!untouched.started && screen.dimensions.cols > 20 &&
                    screen.visibleRows.contains { $0.text.trimmingCharacters(in: .whitespaces).count > 5 },
                    "unopened view at \(screen.dimensions.cols) × \(screen.dimensions.rows)")
        toggleSidebar()
        show(.personal, focus: first)
        try await wait()
        try require(a.shellPid == pid && b.available, "resize / appearance")
        arrange()
        try require(workspace.valid, "arrange")
        let realFolder = exampleRoot.appendingPathComponent("local-test")
        try FileManager.default.createDirectory(at: realFolder, withIntermediateDirectories: true)
        include(realFolder)
        try await wait()
        try require(!examples && current.order.count == 1 && windows[current.order[0]]?.available == true, "new project")
        let initial = current.order[0]
        windows[initial]?.term.send(txt: "print -r -- TEST-DIR-$(basename \"$PWD\")\r")
        try await wait()
        let output = windows[initial]?.term.terminalStateSnapshot().visibleRows.map(\.text).joined() ?? ""
        try require(output.contains("TEST-DIR-local-test"),"real zsh project directory")
        newTerminal()
        try await wait()
        try require(current.order.count == 2 && current.focus != initial, "new terminal")
        for _ in 2..<7 { newTerminal() }
        try await wait()
        let seven = current
        let ids = seven.order
        let processes = ids.map { windows[$0]?.shellPid }
        try require(seven.geometry.rowsPerColumn == [2, 2, 3] &&
                    processes.allSatisfy { ($0 ?? 0) > 0 } && Set(processes).count == 7, "seven PTYs")
        guard let split = seven.geometry.dividers(size: stage.bounds.size).first(where: { $0.0 == .row(0, 1) })
        else { throw Failure(issue: "first horizontal divider") }
        let center = stage.convert(CGPoint(x: split.1.midX, y: split.1.midY), to: nil)
        let bottom = stage.convert(CGPoint(x: split.1.midX, y: stage.bounds.height - 3), to: nil)
        try send([.mouseMoved], from: center, to: center)
        try require(root.hitTest(center) === stage, "hover indicator intercepted drag")
        try send([.leftMouseDown, .leftMouseDragged, .leftMouseUp], from: center, to: bottom) {
            stage.layoutSubtreeIfNeeded()
            try require(self.current == seven && stage.board.geometry.rowsPerColumn == [1, 3, 3], "live resize preview")
            guard let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: self.window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                keyCode: 53) else { throw Failure(issue: "Escape event") }
            self.window.sendEvent(esc)
        }
        try require(!stage.isResizing && current == seven && stage.board == seven, "Escape restores board")
        stage.layoutSubtreeIfNeeded()
        try send([.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp],
                 from: center, to: center, via: bottom)
        try require(!stage.isResizing && current == seven && stage.board == seven, "pull back before release")
        stage.layoutSubtreeIfNeeded()
        try send([.leftMouseDown, .leftMouseDragged, .leftMouseUp], from: center, to: bottom)
        try await wait()
        let moved = current
        let visible = ids.compactMap { windows[$0] }
        try require(moved.valid && moved.geometry.rowsPerColumn == [1, 3, 3] && visible.count == 7, "snap")
        try require(visible[0].frame.height == stage.bounds.height &&
                    visible[1].frame.minX == visible[2].frame.minX && visible[1].frame.minY > visible[3].frame.maxY,
                    "second moved below third and fourth")
        try require(moved.focus == seven.focus && window.firstResponder === visible[6].term, "preserve terminal focus")
        try require(visible.allSatisfy { $0.available && !$0.isHidden }, "visible PTYs")
        try capture("seven-after")
        panel.material.selectedSegment = 1
        panel.terminalGlass.state = .on
        try sendControl(panel.material)
        panel.windowSlider.integerValue = 0
        try sendControl(panel.windowSlider)
        panel.terminalSlider.integerValue = 100
        try sendControl(panel.terminalSlider)
        try checkWindowFill(1)
        try require(visible.allSatisfy { bare($0.backdrop) && $0.backdrop.pigmentAlpha == (reduced ? 1 : 0) },
                    "transparent panes over a solid window")
        try capture("clear-panes")
        try slide(panel.windowSlider,60)
        try checkWindowFill(0.4)
        try require(visible.allSatisfy { bare($0.backdrop) && $0.backdrop.pigmentAlpha == (reduced ? 1 : 0) },
                    "changing the window fill must not recolor the panes")
        try slide(panel.windowSlider,100)
        try require(style.terminalTransparency == 100, "independent window transparency")
        panel.terminalSlider.integerValue = 0
        try sendControl(panel.terminalSlider)
        try require(near(root.layer?.backgroundColor?.alpha,reduced ? 1 : 0.01) && visible.allSatisfy {
            $0.backdrop.pigmentAlpha == 1 && $0.term.alphaValue == 1 && bare($0.backdrop)
        }, "opaque panes on transparent chrome")
        try capture("solid-panes")
        let hidden = root.navigation.isHidden
        if hidden { toggleSidebar() }
        root.layoutSubtreeIfNeeded()
        panel.material.selectedSegment = 0
        panel.terminalGlass.state = .off
        try sendControl(panel.material)
        let originalStyle = style
        if !reduced { panel.floating.performClick(nil) }
        else { applyFloatingPanels() }
        try require(style == originalStyle.floatingPanels && style.material == .clear && style.glass &&
                    style.palette == originalStyle.palette && style.accent == originalStyle.accent &&
                    style.font == originalStyle.font && panel.windowSlider.integerValue == 97 &&
                    panel.sidebarSlider.integerValue == 67 && panel.terminalSlider.integerValue == 22,
                    "floating preset and slider sync")
        try await wait()
        try checkWindowFill(0.03)
        try require(!root.navigation.isHidden && near(root.sidebarBackground.pigmentAlpha,reduced ? 1 : 0.33) &&
                    visible.allSatisfy { near($0.backdrop.pigmentAlpha,reduced ? 1 : 0.78) && $0.term.alphaValue == 1 },
                    "three independent backgrounds")
        if !reduced {
            let panels = [root.sidebarBackground] + visible.map { $0.backdrop }
            func diffuses(_ pane: PaneBackground) -> Bool {
                !pane.material.isHidden && pane.material.style == .regular && pane.material.alphaValue == 1
            }
            try require(panels.allSatisfy {
                diffuses($0) && $0.lens?.style == .clear && $0.lens?.isHidden == false && $0.lens?.alphaValue == 1
            }, "clear glass must diffuse the wallpaper behind both the sidebar and the terminals")
            panel.material.selectedSegment = 0
            try sendControl(panel.material)
            try require(panels.allSatisfy { diffuses($0) && $0.lens?.isHidden == true }, "regular glass only")
            panel.terminalGlass.state = .off
            try sendControl(panel.terminalGlass)
            try require(visible.allSatisfy { bare($0.backdrop) } && diffuses(root.sidebarBackground),
                        "disabling terminal glass must leave sidebar optics intact")
            panel.floating.performClick(nil)
            try await wait()
        }
        try capture("floating-panes")
        try capture("settings-glass",from:content)
        toggleSidebar()
        root.layoutSubtreeIfNeeded()
        try require(root.navigation.isHidden, "sidebar still visible")
        try checkWindowFill(0.03)
        if !hidden { toggleSidebar() }
        try require(style.windowTransparency == 97 && style.sidebarTransparency == 67 &&
                    style.terminalTransparency == 22 && current == moved && ids.map { windows[$0]?.shellPid } == processes &&
                    window.firstResponder === visible[6].term, "background slider must preserve PTYs and focus")
        print("Verified continuous window fill, shadow, diffusion and clear glass on seven live panes.")
        let projectLocation = location
        show(.overview)
        show(projectLocation)
        try require(current == moved && ids.map { windows[$0]?.shellPid } == processes, "same seven shells")
        arrange()
        try require(current == seven, "arrange after snap")
        print("Seven windows: verified edge preview, Escape, reversal, 1+3+3, focus, process identity and reset.")
        togglePin(initial)
        show(.personal)
        try require(current.order == [initial] && workspace.valid, "independent examples")
        switchSpace()
        try require(windows[first]?.shellPid == pid,"sample switch")
        print("Live PTY identity, draft, isolation, overview, hidden and cross-project panels verified.")
        let native = ProcessInfo.processInfo.environment["NEKYIA_CHECK_CLI"] == "1"
        let tools = exampleRoot.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let finder = AgentRuntime(home: NSHomeDirectory(), inherited: [:])
        for name in ["codex", "pi", "opencode", "node","agy","claude","cursor-agent"] {
            let target = tools.appendingPathComponent(name)
            if native && !["agy","claude","cursor-agent"].contains(name) {
                guard let installed = finder.executable(name) else { throw Failure(issue: "missing \(name)") }
                try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: installed)
            } else {
                let probe = name == "codex" ? Self.testCodexProbe : ""
                let script = "#!/bin/sh\n" + probe + "\nprintf '\\033]0;01111111-2222-7333-8444-55555...\\007'\n" +
                    "printf 'test-\(name) %s %s\\n' \"$1\" \"$2\"\nexec /bin/cat\n"
                try script.write(to: target, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
            }
        }
        let github = tools.appendingPathComponent("gh")
        try "#!/bin/sh\nprintf '%s' '{\"full_name\":\"fixture/Aurora\",\"private\":true}'\n".write(to: github, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: github.path)
        let codexHome = exampleRoot.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        guard let physicalRoot = realpath(exampleRoot.path, nil) else { throw Failure(issue: "temporary directory") }
        defer { free(physicalRoot) }
        let config = """
        model_provider = "fixture"
        model = "local"
        check_for_update_on_startup = false
        [model_providers.fixture]
        name = "fixture"
        base_url = "http://127.0.0.1:1/v1"
        wire_api = "responses"
        [projects."\(String(cString: physicalRoot))/Aurora"]
        trust_level = "trusted"
        """
        try config.write(to: codexHome.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        style = DesktopStyle()
        glassEnabled = true
        applyLook()
        show(.overview)
        newProject()
        try await wait()
        guard let form = sheet, let surface = form.contentView else { throw Failure(issue: "missing project sheet") }
        form.setDraft("Aurora", github: true, kind: .codex)
        try capture("new-project", from: surface)
        form.accept()
        for _ in 0..<30 {
            try await wait()
            if !form.busy, sheet == nil { break }
        }
        guard !examples, let p = workspace.projects.last, p.title == "Aurora", p.repo == .connected("fixture/Aurora"),
              current.order.count == 1, let pane = windows[current.order[0]], pane.kind == .codex else {
            throw Failure(issue: "project creation and initial agent")
        }
        for _ in 0..<12 {
            if workspace.session(pane.id)?.codexMarker != nil { break }
            try await wait()
        }
        guard let marker = workspace.session(pane.id)?.codexMarker else {
            let state = pane.term.terminalStateSnapshot().visibleRows.map(\.text).joined()
            print("Codex diagnostics: running=\(pane.available), ready=\(state.contains("OpenAI Codex")), trust=\(state.contains("trust")), login=\(state.contains("Sign in")), error=\(state.contains("Error"))")
            throw Failure(issue: "Codex session title")
        }
        try require(pane.available && current.focus == pane.id, "first agent")
        if native {
            // This process has a temporary HOME, no user credentials and a loopback-only model provider.
            let screenshot = exampleRoot.appendingPathComponent("Снимок экрана — 2026-12-24 в 04.05.01.png")
            let image = try Data(contentsOf:Bundle.main.url(forResource:"Syzygy",withExtension:"png")!)
            try image.write(to:screenshot)
            let clipboard = NSPasteboard.withUniqueName()
            defer { clipboard.releaseGlobally() }
            try require(clipboard.writeObjects([screenshot as NSURL]) && pane.term.importContent(clipboard),"file URL drop")
            try FileManager.default.removeItem(at:screenshot)
            for _ in 0..<8 {
                try await wait()
                if pane.term.terminalStateSnapshot().visibleRows.contains(where: { $0.text.contains("[Image #1]") }) { break }
            }
            let screen = pane.term.terminalStateSnapshot().visibleRows.map(\.text).joined()
            if !screen.contains("[Image #1]") {
                print("Drop diagnostic",String(screen.suffix(1000)))
                throw Failure(issue:"Codex screenshot not recognized")
            }
            clipboard.clearContents()
            try require(clipboard.setData(image,forType:.png) && pane.term.importContent(clipboard),"PNG paste")
            try await wait()
            try require(pane.term.terminalStateSnapshot().visibleRows.contains { $0.text.contains("[Image #2]") }, "second attachment")
            print("Codex identified both the unlinked temporary screenshot and the pasted PNG as images.")
            pane.term.send(txt: "local fixture")
            try await Task.sleep(for: .milliseconds(200))
            pane.term.send(txt: "\r")
            var exact: String?
            for _ in 0..<12 {
                try await wait()
                exact = CodexHistory.resolve(marker, in: p.url, env: runtime.environment)
                if exact != nil { break }
            }
            try require(exact != nil, "local Codex exact thread match")
        }
        let codexPid = pane.shellPid
        newTerminal(.pi)
        newTerminal(.opencode)
        try await wait()
        let agents = current.order.compactMap { windows[$0] }
        try require(agents.map(\.kind) == [.codex, .pi, .opencode], "agent types")
        for _ in 0..<15 {
            if agents.allSatisfy({ $0.term.terminalStateSnapshot().visibleRows.contains { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty } }) { break }
            try await wait()
        }
        for agent in agents {
            let rows = agent.term.terminalStateSnapshot().visibleRows
            try require(agent.available && rows.contains { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty },
                        "\(agent.kind.title) terminal startup")
        }
        show(.overview)
        try await wait()
        if !native { try capture("agent-project") }
        include(p.url)
        try require(current.order.count == 3 && pane.shellPid == codexPid, "reopen without a duplicate")
        try require(workspace.valid && workspace.projects.last?.sessions.first?.codexMarker == marker, "session marker")
        if native {
            let saved = try JSONEncoder().encode(workspace)
            show(.overview)
            discard([pane.id], terminate: false)
            try await wait()
            workspace = try JSONDecoder().decode(Workspace.self, from: saved)
            show(.project(p.id), focus: pane.id)
            try await wait()
            guard let attached = windows[pane.id] else { throw Failure(issue: "Codex reattachment") }
            try require(attached.available && attached.reconnected && attached.shellPid == codexPid &&
                        attached.term.terminalStateSnapshot().visibleRows.contains { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty },
                        "Codex live PID and screen")
            print("Reattached live Codex process and restored its screen.")
            show(.overview)
            discard([pane.id])
            try await wait()
            if ProcessInfo.processInfo.environment["NEKYIA_CHECK_ZSTD"] == "1" {
                // Rotate only this fixture's isolated rollout before invoking
                // the installed CLI. Never change an existing user transcript.
                let store = HistoryStore(runtime.environment)
                guard let uuid = CodexHistory.resolve(marker,in:p.url,env:runtime.environment) else { throw Failure(issue:"fixture identity") }
                guard let file = store.codex(uuid,cwd:p.path) else { throw Failure(issue:"fixture index") }
                guard file.resolvingSymlinksInPath().path.hasPrefix(exampleRoot.resolvingSymlinksInPath().path+"/") else {
                    throw Failure(issue:"fixture path")
                }
                if file.pathExtension != "zst" {
                    let zip = Process()
                    zip.executableURL = URL(fileURLWithPath:"/opt/homebrew/bin/zstd")
                    zip.arguments = ["-q","--rm","--",file.path]
                    try zip.run();zip.waitUntilExit()
                    try require(zip.terminationStatus == 0,"compress fixture")
                }
                try require(store.codex(uuid,cwd:p.path)?.pathExtension == "zst","compressed Codex metadata")
                print("Testing native Codex resume from compressed history")
            }
            workspace = try JSONDecoder().decode(Workspace.self, from: saved)
            show(.project(p.id), focus: pane.id)
            guard let replacement = windows[pane.id], replacement !== pane else { throw Failure(issue: "Codex relaunch") }
            for _ in 0..<16 {
                if replacement.reportedCodexMarker != nil { break }
                try await wait()
            }
            try require(replacement.available && replacement.shellPid != codexPid &&
                        replacement.reportedCodexMarker == marker, "reopened original Codex thread")
            print("Restored original local Codex conversation in a new PTY.")
            let samePID = replacement.shellPid
            replacement.term.send(txt:"live-draft-21")
            try await wait()
            for count in [2,3] {
                teamSettings(p.id,prefer:pane.id)
                try await wait()
                guard let panel = self.teamPanel else { throw Failure(issue:"live team sheet") }
                if panel.rows.isEmpty {
                    try sendControl(panel.addRow)
                    guard let row = panel.rows.first, let pi = row.harness.itemArray.first(where: {
                        $0.representedObject as? String == "pi"
                    }) else { throw Failure(issue:"live Pi row") }
                    row.harness.select(pi)
                    try sendControl(row.harness)
                    panel.mode = .develop
                    try sendControl(panel.permissions)
                }
                guard let row = panel.rows.first else { throw Failure(issue:"missing live row") }
                row.count.selectItem(at:count-1)
                try sendControl(row.count)
                try require(panel.commit.isEnabled && panel.commit.title == (count == 2 ? "Подключить команду" : "Применить"),
                            "live button title and action")
                if let surface = panel.contentView {
                    try capture(count == 2 ? "team-connect" : "team-resize",from:surface)
                }
                panel.commit.performClick(nil)
                for _ in 0..<15 {
                    try await wait()
                    if self.teamPanel == nil { break }
                }
                try require(self.teamPanel == nil && workspace.project(p.id)?.team?.roster.total == count &&
                            windows[pane.id] === replacement && samePID == replacement.shellPid, "apply live pool")
            }
            try await configureTeam(p.id,choice:.off,profiles:[],isolated:false)
            try await wait()
            try require(workspace.project(p.id)?.team == nil && windows[pane.id] === replacement &&
                        replacement.shellPid == samePID && replacement.reportedCodexMarker == marker &&
                        replacement.term.terminalStateSnapshot().visibleRows.contains { $0.text.contains("live-draft-21") },
                        "live Codex identity and input")
            replacement.term.send(txt:"\u{15}")
            print("Live team on, Pi 2 to 3, off. Same Codex PID, history and typed draft.")

        }
        if !native {
            let models = #"{"models":[{"slug":"gpt-6.3-astra","supported_reasoning_levels":[{"effort":"xhigh"},{"effort":"max"}]},{"slug":"gpt-6-luna","supported_reasoning_levels":[{"effort":"xhigh"}]}]}"#
            try models.write(to:codexHome.appendingPathComponent("models_cache.json"),atomically:true,encoding:.utf8)
            let piStore = exampleRoot.appendingPathComponent(".pi/agent")
            try FileManager.default.createDirectory(at:piStore,withIntermediateDirectories:true)
            try #"{"opencode-go":{"models":[{"id":"deepseek-v4.1-flash","reasoning":true,"thinkingLevelMap":{"high":"high","max":"max","xhigh":null}}]}}"#
                .write(to:piStore.appendingPathComponent("models-store.json"),atomically:true,encoding:.utf8)
        }
        teamSettings(p.id, prefer: pane.id)
        try await wait()
        guard let teamPanel, let formView = teamPanel.contentView else { throw Failure(issue:"team sheet") }
        try require(teamPanel.choice == .session(pane.id) && teamPanel.profiles.isEmpty && workspace.project(p.id)?.team == nil, "team opt in")
        try capture("team", from:formView)
        if !native {
            func select(_ button:NSPopUpButton, _ value:String) throws {
                guard let item = button.itemArray.first(where:{ $0.representedObject as? String == value }) else {
                    throw Failure(issue:"team option " + value)
                }
                button.select(item)
                try sendControl(button)
            }
            try select(teamPanel.leadPicker.model,"gpt-6.3-astra")
            try select(teamPanel.leadPicker.effort,"max")
            for (cli,id,level,n) in [("codex","gpt-6.3-astra","xhigh",2),("codex","gpt-6-luna","xhigh",5),
                                     ("pi","opencode-go/deepseek-v4.1-flash","max",3)] {
                try sendControl(teamPanel.addRow)
                guard let row = teamPanel.rows.last else { throw Failure(issue:"add team row") }
                try select(row.harness,cli)
                try select(row.picker.model,id)
                try select(row.picker.effort,level)
                row.count.selectItem(at:n-1)
                try sendControl(row.count)
            }
            try require(teamPanel.roster.limit == 10 && teamPanel.profiles == [.codex,.pi] && teamPanel.commit.isEnabled &&
                        teamPanel.roster.lead.effort == "max" && workspace.project(p.id)?.team == nil,"independent worker rows")
            let pool = teamPanel.roster
            let saveMenu = teamPanel.presetsMenu()
            saveMenu.performActionForItem(at:saveMenu.indexOfItem(withTitle:"Сохранить пул исполнителей"))
            try sendControl(teamPanel.rows[1].remove)
            try select(teamPanel.leadPicker.effort,"xhigh")
            let restoreMenu = teamPanel.presetsMenu()
            guard let saved = restoreMenu.items.firstIndex(where:{ $0.title == pool.poolLabel }) else {
                throw Failure(issue:"missing saved worker pool")
            }
            restoreMenu.performActionForItem(at:saved)
            try require(teamPanel.roster.workersOnly == pool.workersOnly && teamPanel.roster.lead.effort == "xhigh",
                        "pool restores all rows without changing lead")
            teamPanel.mode = .develop
            try sendControl(teamPanel.permissions)
            try capture("team-pool",from:formView)
            try sendControl(teamPanel.addRow)
            if let last = teamPanel.rows.last {
                try select(last.harness,"codex")
                try select(last.picker.model,"gpt-6-luna")
                try select(last.picker.effort,"xhigh")
                try require(!teamPanel.commit.isEnabled,"duplicate row")
                try sendControl(last.remove)
                try require(teamPanel.commit.isEnabled && teamPanel.roster.limit == 10,"remove duplicate")
            }
        }
        // Teardown the unsaved sample roster without applying it.
        teamPanel.sheetParent?.endSheet(teamPanel)
        try await wait()
        let peers = agents.dropFirst().map(\.shellPid)
        let board = current
        let lead = native ? pane.id : agents[1].id
        try await configureTeam(p.id,choice:.session(lead),profiles:[.agy,.claude,.cursor],isolated:false)
        try await wait()
        guard let main = windows[lead] else { throw Failure(issue:"missing team leader") }
        if native {
            for _ in 0..<18 {
                if main.reportedCodexMarker != nil { break }
                try await wait()
            }
            if main.reportedCodexMarker != marker {
                print("Lead fixture diagnostics",main.term.terminalStateSnapshot().visibleRows.map(\.text).joined(separator:" ").prefix(1200))
            }
            try require(main.reportedCodexMarker == marker && peers == agents.dropFirst().map(\.shellPid), "lead Codex exact resume")
        }
        try require(main.available && workspace.project(p.id)?.team?.leader == lead && workspace.valid &&
                    current.order == board.order && current.geometry == board.geometry,"team enabled without rearrange")
        togglePin(lead)
        show(.personal,focus:lead)
        try require(windows[lead] === main && workspace.owner(lead)?.team?.leader == lead, "lead on personal desk")
        show(.project(p.id))
        try capture("team-active")
        func switchLeaderMode(_ mode:LeaderMode) async throws {
            let unaffected = windows.filter { $0.key != lead }.mapValues(\.shellPid)
            let previous = windows[lead]?.shellPid
            let oldBoard = current
            teamSettings(p.id)
            try await wait()
            guard let panel = self.teamPanel, let surface = panel.contentView,
                  let control = surface.hitTest(surface.convert(NSPoint(x:208,y:142),to:surface.superview)) as? NSSegmentedControl,
                  let save = surface.hitTest(surface.convert(NSPoint(x:638,y:540),to:surface.superview)) as? NSButton else {
                throw Failure(issue:"team permissions controls")
            }
            try require(panel.mode != mode && !save.isEnabled && control.isEnabled,"initial leader mode")
            control.selectedSegment = mode == .develop ? 1 : 0
            try sendControl(control)
            try require(panel.mode == mode && save.isEnabled && workspace.project(p.id)?.team?.mode != mode,"unapplied mode")
            try capture("team-" + mode.rawValue,from:surface)
            save.performClick(nil)
            for _ in 0..<24 {
                try await wait()
                if self.teamPanel == nil, windows[lead]?.available == true,
                   !native || windows[lead]?.reportedCodexMarker == marker { break }
            }
            try require(self.teamPanel == nil && workspace.project(p.id)?.team?.mode == mode &&
                        windows[lead]?.available == true && windows[lead]?.shellPid != previous &&
                        current == oldBoard && unaffected.allSatisfy { windows[$0.key]?.shellPid == $0.value },
                        "new permissions preserve layout and other processes")
            if native { try require(windows[lead]?.reportedCodexMarker == marker,"same Codex thread on mode switch") }
        }
        if !native {
            arrange()
            try require(current.order.first == lead, "arrange puts the lead first")
            let jobID = "1234567890abcdef12345678"
            let auxID = "8888888890abcdef12345678"
            let dir = runtime.reports(p.id)
            let activeBoard = current
            let originalFocus = window.firstResponder
            let pid = main.shellPid
            let time = Date().timeIntervalSince1970
            func result(_ id: String, done: Bool) throws {
                var row: [String:Any] = ["id":id, "started":time+(id == jobID ? 0 : 0.01),
                    "profile":id == jobID ? "codex" : "pi", "title": id == jobID ? "Проверка навигации" : "Мобильная версия",
                    "steps":["started","read","command","commandDone"], "status":done ? "done" : "running"]
                if done {
                    row["report"] = "Переходы работают. Все 12 ссылок проверены."
                    row["usage"] = ["input":1240,"cached":1050,"output":157]
                }
                try JSONSerialization.data(withJSONObject:row).write(to:dir.appendingPathComponent(id+".json"), options:.atomic)
            }
            try result(jobID,done:false)
            try result(auxID,done:false)
            try await wait()
            try require(root.workers.count == 2 && current == activeBoard && originalFocus === window.firstResponder, "worker windows keep focus")
            try result(jobID,done:true)
            try await wait()
            try capture("worker-windows")
            feeds[p.id]?.setHidden(true,job:jobID)
            try require(!root.workers.contains(jobID) && root.workers.contains(auxID), "hide one job")
            show(.personal,focus:lead)
            try require(root.workers.contains(auxID) && main.shellPid == pid, "personal worker identity")
            feeds[p.id]?.setHidden(false,job:jobID)
            show(.project(p.id))
            try require(root.workers.contains(jobID) && activeBoard == current, "restore worker")
            try result(auxID,done:true)
            try await wait()
            let extras = (0..<10).map { String(format:"%024x",900+$0) }
            for (i,id) in extras.enumerated() {
                let row: [String:Any] = ["id":id,"started":time+Double(i+1),"status":"running",
                    "profile":i<7 ? "codex":"pi","title":"Проверка \(i+1)","steps":["started","read"],
                    "requestedModel":i<2 ? "gpt-6.3-astra" : i<7 ? "gpt-6-luna" : "opencode-go/deepseek-v4.1-flash",
                    "effort":i<7 ? "xhigh":"max"]
                try JSONSerialization.data(withJSONObject:row).write(to:dir.appendingPathComponent(id+".json"),options:.atomic)
            }
            try await wait()
            try require(root.workers.count == 10 && !root.workers.visiblePanes.isEmpty &&
                        root.workers.visiblePanes.allSatisfy { $0.bounds.height >= 120 } && main.shellPid == pid,"ten readable workers")
            try capture("ten-workers")
            for id in extras { try FileManager.default.removeItem(at:dir.appendingPathComponent(id+".json")) }
            try await wait()
            try await checkWorkerTerminal(p, leader:main, tools:tools)
            print("Worker events, individual hide, personal board, finish and focus OK.")
            try await switchLeaderMode(.develop)
            try await switchLeaderMode(.coordinate)
            print("Both orchestrator modes, confirmation and sibling PIDs OK.")
            let pack = SkillBundle(repo:"test/local",revision:String(repeating:"a",count:40),name:"desk-check",files:[("SKILL.md",Data("Test skill".utf8)),("assets/fixture.txt",Data("42".utf8))])
            try await Task.detached { try pack.install(p,dest:".agents",home:p.url) }.value
            let data = try Data(contentsOf:p.url.appendingPathComponent(".agents/skills/desk-check/assets/fixture.txt"))
            try require(data == Data("42".utf8),"installed skill")
            let libraryOK = try await Task.detached {
                let library = ExtensionLibrary(remote:nil,home:p.url)
                guard let item = try library.list(check:true).first, item.intact == true else { return false }
                let expanded = try library.assign(item,to:[.codex,.pi])
                let pi = p.url.appendingPathComponent(".pi/skills/desk-check/SKILL.md")
                guard try Data(contentsOf:pi) == Data("Test skill".utf8) else { return false }
                let paused = try library.enable(expanded,false)
                guard !FileManager.default.fileExists(atPath:pi.path) else { return false }
                let active = try library.enable(paused,true)
                try library.remove(active)
                let server = try library.server("test",.process("/usr/bin/false",[]),agents:[.cursor,.claude],root:nil)
                let intact = try library.list(check:true).first?.intact
                try library.remove(server)
                return try intact == true && library.list().isEmpty
            }.value
            try require(libraryOK,"extension registry")
            print("Managed skill and MCP lifecycle OK in an isolated home.")
            skillPanel(p.id)
            try await wait()
            guard let skill = window.attachedSheet as? SkillPanel, let sheet = skill.contentView else { throw Failure(issue:"skills sheet") }
            try capture("skills",from:sheet)
            window.endSheet(skill)
            try await wait()
            usagePanel()
            try await wait()
            guard let meter = settingsPanel, meter.section == .statistics, meter.usage != nil,
                  let panel = meter.contentView else { throw Failure(issue:"usage settings") }
            try capture("usage",from:panel)
            meter.close()
            try await wait()
            let report = runtime.reports(p.id).appendingPathComponent("010203040506070809101112.json")
            try Data(#"{"id":"010203040506070809101112","title":"Проверка навигации","profile":"pi","started":1798054435,"status":"done","report":"Проверены ссылки и управление с клавиатуры. Ошибок нет."}"#.utf8).write(to:report)
            teamSettings(p.id)
            try await wait()
            guard let settings = self.teamPanel, let panelView = settings.contentView else { throw Failure(issue:"active team sheet") }
            try capture("team-settings",from:panelView)
            settings.showReports()
            try await wait()
            try capture("team-reports",from:panelView)
            settings.dismiss()
            try await wait()
            try await configureTeam(p.id,choice:.off,profiles:[],isolated:false)
            try await wait()
            try require(workspace.owner(lead)?.team == nil && windows[lead]?.available == true, "back to solo")
            for kind in [AgentKind.agy,.claude,.cursor] {
                newTerminal(kind)
                try await wait()
                guard let key = current.focus, let v = windows[key], v.kind == kind, v.available else { throw Failure(issue:kind.title) }
                try require(v.term.terminalStateSnapshot().visibleRows.contains { $0.text.contains("test-") }, "new CLI startup")
            }
            try require(testing && !examples && runtime.environment["HOME"] == exampleRoot.path, "isolated import")
            let store = HistoryStore(runtime.environment)
            let folder = exampleRoot.appendingPathComponent("Archive",isDirectory:true).standardizedFileURL
            let uuid = UUID().uuidString.lowercased()
            let slug = folder.path.replacingOccurrences(of:"[^a-zA-Z0-9]",with:"-",options:.regularExpression)
            let nativeFile = exampleRoot.appendingPathComponent(".claude/projects/\(slug)/\(uuid).jsonl")
            for dir in [folder,nativeFile.deletingLastPathComponent(),store.legacy] {
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            }
            try Data("{}\n".utf8).write(to:nativeFile)
            let old:[String:Any] = ["kind":["claudeCode":[String:String]()],"status":["exited":[String:String]()],
                                  "id":"s_111122223333","projectID":"archive","agentSessionID":uuid,
                                  "title":"Проверка мобильной версии","cwd":folder.path]
            let teamID = UUID().uuidString.lowercased()
            let teamKey = "s_aaaabbbbcccc"
            let teamFile = nativeFile.deletingLastPathComponent().appendingPathComponent(teamID+".jsonl")
            try Data("{}\n".utf8).write(to:teamFile)
            var cto = old
            cto["id"] = teamKey
            cto["agentSessionID"] = teamID
            cto["title"] = "План выпуска"
            var db:OpaquePointer?
            let sql = """
            CREATE TABLE team_config_v1(value TEXT);
            INSERT INTO team_config_v1 VALUES ('{"cto":"\(teamKey)"}');
            """
            let opened = sqlite3_open(store.legacy.appendingPathComponent("team-v1.sqlite").path,&db)
            let seeded = opened == SQLITE_OK && sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK
            sqlite3_close(db)
            try require(seeded,"legacy team fixture")
            let state:[String:Any] = ["version":1,"projects":[["root":folder.path,"id":"archive"]],"sessions":[old,cto]]
            try JSONSerialization.data(withJSONObject:state).write(to:store.legacy.appendingPathComponent("state.json"))
            importHistory()
            for _ in 0..<8 where window.attachedSheet == nil { try await wait() }
            try await wait()
            guard let sheet = window.attachedSheet as? ImportPanel,let content = sheet.contentView else {
                throw Failure(issue:"import panel")
            }
            try capture("import",from:content)
            sheet.apply()
            for _ in 0..<8 where window.attachedSheet != nil { try await wait() }
            guard let project = workspace.projects.first(where:{ $0.path == folder.path }),
                  let key = project.sessions.first?.id else { throw Failure(issue:"apply import") }
            show(.project(project.id),focus:key)
            try await wait()
            guard let oldPane = windows[key], !oldPane.started, !SessionSocket(id:key).exists else {
                throw Failure(issue:"unexpected automatic launch")
            }
            try capture("import-paused")
            guard let leader = project.sessions.last?.id,let leadPane = windows[leader],!leadPane.started else {
                throw Failure(issue:"paused leader")
            }
            leadPane.resumeImported()
            try await wait()
            guard let menu = self.teamPanel,menu.choice == .session(leader),menu.profiles.isEmpty,
                  !SessionSocket(id:leader).exists else { throw Failure(issue:"leader requires profile selection") }
            menu.dismiss()
            try await wait()
            oldPane.resumeImported()
            try await wait()
            let output = oldPane.term.terminalStateSnapshot().visibleRows.map(\.text).joined().replacingOccurrences(of:" ",with:"")
            try require(oldPane.available && output.contains("--resume") && output.contains(uuid), "explicit original history")
            print("Verified import sheet, paused state and explicit resume with original ID.")
        }
        if native {
            try await switchLeaderMode(.develop)
            try await switchLeaderMode(.coordinate)
            print("Both modes restored the same native Codex thread.")
        }
        print("Team opt-in, same layout, role change, custom desk and background checks OK.")
        print("New project and private remote fixture, Codex, Pi, OpenCode, saved identity OK (installed CLIs: \(native)).")
    }
}
