import AppKit
import LabTerm

@MainActor
final class Host: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let testing = isSettingsPreview || isOpticsLab || isCanvasLab || isStudioCheck || ["--check-prism","--check-desktop","--check-remote","--check-linux-shell"].contains(CommandLine.arguments.dropFirst().first ?? "")
    var window: MainWindow!
    let root = DesktopView()
    lazy var art = ArtHub(self)
    private let prefs = UserDefaults.standard
    let startedAt = Date().timeIntervalSince1970
    var tunnels = [String:LoopbackTunnel]()
    var externalForwards = Set<String>()
    var unreadReplies = Set<UUID>()
    var nameRequests = Set<UUID>()
    var overviewReceipts = OverviewReceipts()
    var overviewName:String?
    var firstWelcome = false
    var agentManager: PrismWelcome?
    var usesDashboard:Bool { isPrism && !isCanvasLab && !isOpticsLab && !isStudioLifecycle && !isSettingsPreview }
    var mobile: MobileShare?
    var feeds = [UUID:WorkerFeed]()
    var deskWorkers = CanvasWorkers()
    lazy var completionCue = NSSound(named:"Pop")
    var browsers = [Location:Browser]()
    var sheet: ProjectSheet?
    var swarmChats = [UUID:SwarmChat]()
    var teamPanel: TeamPanel?
    weak var editingTeam: (any TeamDraftEditor)?
    var teamPopover: NSPopover?
    let wakeRecovery = WakeRecovery()
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var reattachOnly = Set<UUID>()
    var changingRoles = Set<UUID>()
    var connecting = Set<UUID>()
    var favorite: AgentKind {
        get { testing ? .codex : AgentKind(rawValue: prefs.string(forKey: "Favorite") ?? "") ?? .codex }
        set { if !testing { prefs.set(newValue.rawValue, forKey: "Favorite") } }
    }
    var projectParent: URL {
        if testing { return exampleRoot }
        if let saved = prefs.url(forKey: "NewProjectParent"), FileManager.default.isWritableFile(atPath: saved.path) { return saved }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let developer = home.appendingPathComponent("Developer", isDirectory: true)
        return FileManager.default.fileExists(atPath: developer.path) ? developer : home
    }
    func rememberParent(_ url: URL) { if !testing { prefs.set(url, forKey: "NewProjectParent") } }
    var settingsPanel: SettingsPanel?
    lazy var servers = ServerBook(defaults:testing ? nil : prefs)
    var quickOpen: QuickOpenPanel?
    var navigationProjects: [Project] { isPrism ? workspace.orderedProjects : workspace.projects }
    weak var soundMenuItem: NSMenuItem?
    var options = WorkspacePreferences() {
        didSet {
            if options.agentBanners && !oldValue.agentBanners {
                feeds.values.forEach { $0.seedLocalAlerts() }
            }
        }
    }
    var style = DesktopStyle()
#if ICHOR
    private var startup: RendererStartup?
    var rendererRecovery: Bool { startup?.recovering == true }
    private(set) var usesIchor = true
    func setIchor(_ enabled: Bool) {
        usesIchor = enabled
        if !testing { prefs.set(enabled, forKey: "NEKYIA.useIchor") }
        for pane in windows.values { pane.mirror?.setEnabled(enabled) }
        for entry in root.workers.liveIDs {
            root.workers.liveTerminal(entry.id)?.mirror?.setEnabled(enabled)
        }
    }
#endif
    private(set) var agentInkMode: UInt8 = 0
    var agentInk: Bool { agentInkMode != 0 }
    weak var inkMenu: NSMenuItem?
    @objc func toggleAgentInk(_ item:NSMenuItem) {
        setAgentInk(agentInk ? 0 : 2)
        item.state = agentInk ? .on : .off
    }
    func setAgentInk(_ mode: UInt8) {
        agentInkMode = mode
        inkMenu?.state = agentInk ? .on : .off
        settingsPanel?.refreshInk()
        if !testing { prefs.set(Int(mode), forKey:"NEKYIA.agentInkMode") }
        // Do not rebuild the desk or change the first responder, viewport or PTY size.
        for pane in windows.values { pane.updateAgentInk() }
        root.workers.updateAgentInk()
    }

    var paint: Paint { Paint(style: style) }
    var glassEnabled: Bool {
        get { style.glass }
        set { style.glass = newValue }
    }
    var motion: TerminalMotion {
        get { style.motion }
        set { style.motion = newValue }
    }
    private(set) var examples = false
    private(set) var location = Location.overview
    var workspace = Workspace()
    var current: Board {
        if let canvas = window?.canvas, canvas.onDesk {
            var visible = Board(workspace.pins)
            if let id = canvas.firstFocus ?? canvas.focused ?? workspace.desk.board.focus { visible.select(id) }
            return visible
        }
        return workspace.board(location) ?? Board()
    }
    private var other = Workspace()
    lazy var runtime: AgentRuntime = {
        if testing || isStudioLifecycle {
            let isolated = ["CODEX_HOME": exampleRoot.appendingPathComponent(".codex").path,
                            "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1",
                            "OPENCODE_DISABLE_AUTOUPDATE": "1", "OPENCODE_DISABLE_MODELS_FETCH": "1",
                            "PI_SKIP_VERSION_CHECK": "1", "NO_PROXY": "127.0.0.1,localhost"]
            return AgentRuntime(home: exampleRoot.path, inherited: isolated, tools: exampleRoot.appendingPathComponent("bin").path)
        }
        let existingTeams = isPrism ? prefs.stringArray(forKey:"Prism.previewTeams.v1") ?? [] : []
        return AgentRuntime(home:NSHomeDirectory(), inherited:ProcessInfo.processInfo.environment,
                            previewTeams:Set(existingTeams.compactMap(UUID.init(uuidString:))))
    }()
    func hasFolder(_ url: URL) -> Bool {
        (examples ? other : workspace).projects.contains { $0.remote == nil && $0.path == url.path }
    }
    func updateRepo(_ repo: ProjectRepo, id: UUID) {
        if examples { other.setRepo(repo, for: id); saveOther() }
        else { workspace.setRepo(repo, for: id); save() }
    }
    private func saveOther() {
        if !testing {
            try? WorkspaceJournal(prefs:prefs,key:examples ? "Folders.v1" : "Examples.v1").save(other)
        }
    }
    func rememberDaimon(_ title: String, id: UUID) {
        if workspace.recordDaimonTitle(title, for: id) { save() }
        else if other.recordDaimonTitle(title, for: id) { saveOther() }
    }
    func rememberCodex(_ marker: String, id: UUID) {
        if workspace.recordMarker(marker, for: id) { save(); refreshName(id); suggestNames(for:id) }
        else if other.recordMarker(marker, for: id) { saveOther() }
    }
    private(set) var windows: [UUID:SessionView] = [:]
    private var pictures: [UUID:NSImage] = [:]
    private var changing = false
    private var dragTarget: UUID?
    private var dragZone: DropZone = .center
    private var draggingToDesk = false
    private var restored = false
    private(set) var stopped = false
    var checkingRelease = false
    lazy var exampleRoot: URL = {
        let fm = FileManager.default
        if isStudioLifecycle {
            let home = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true).appendingPathComponent("Home",isDirectory:true)
            try? fm.createDirectory(at:home,withIntermediateDirectories:true)
            return home
        }
        if testing { return fm.temporaryDirectory.appendingPathComponent("NEKYIA-fixture-\(UUID())", isDirectory: true) }
        return fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(appSupportID)/Examples", isDirectory: true)
    }()
    func isExample(_ url: URL) -> Bool { url.deletingLastPathComponent().standardizedFileURL.path == exampleRoot.path }
    func icon(_ p: Project) -> String {
        if p.remote != nil { return "server.rack" }
        if let s = p.sessions.first?.specimen {
            switch s {
            case .terrain,.palette: return "mountain.2"
            case .orbit: return "globe.americas"
            case .signal: return "waveform"
            }
        }
        return isPrism ? "chevron.right" : "folder"
    }
    func name(_ target: Location) -> String {
        switch target {
        case .overview: return L("Обзор", "Overview")
        case .personal: return workspace.desk.displayName
        case .project(let id): return workspace.project(id)?.title ?? ""
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if isFlowPreview { presentFlowPreview(); return }
        var demo = isPrism ? Prism.workspace(in:exampleRoot) : Workspace.examples(in:exampleRoot)
        if isCanvasLab { CanvasExamples.extend(&demo, in:exampleRoot) }
        var real = Workspace()
        if !testing {
            style = DesktopStyle.load(from: prefs)
#if ICHOR
            usesIchor = prefs.object(forKey: "NEKYIA.useIchor") as? Bool ?? true
            if usesIchor && Bundle.main.bundleIdentifier == "art.nekyia.PrismStudio" {
                let guardrail = RendererStartup(prefs, build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
                startup = guardrail
                if guardrail.recovering { usesIchor = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + RendererStartup.grace) { guardrail.finish() }
            }
#endif
            if isPrism {
                if let mode = prefs.object(forKey:"NEKYIA.agentInkMode") as? Int, (0...2).contains(mode) {
                    agentInkMode = UInt8(mode)
                } else { agentInkMode = prefs.bool(forKey:"Prism.agentInk") ? 1 : 2 }
            }
            options = WorkspacePreferences.load(prefs)
            for (name,samples) in [("Folders.v1",false), ("Examples.v1",true)] {
                if let value = WorkspaceJournal(prefs:prefs,key:name).restore() {
                    if samples { demo = value } else { real = value }
                }
            }
        }
        examples = testing || (prefs.object(forKey: "Examples") as? Bool ?? real.projects.isEmpty)
        if usesDashboard && !testing {
            AgentAccess.bootstrap(prefs, returning: !real.projects.isEmpty)
            overviewName = prefs.string(forKey:"Prism.displayName").map(OverviewData.clean)
            firstWelcome = overviewName == nil && real.projects.isEmpty && prefs.object(forKey:"Examples") == nil
            if firstWelcome { examples = false }
            if let bytes = prefs.data(forKey:"Prism.replies.v1"),
               var journal = try? JSONDecoder().decode(OverviewReceipts.self,from:bytes) {
                journal.keep(Set(real.projects.compactMap(\.leaderID)))
                overviewReceipts = journal
                if !examples { unreadReplies = journal.unread }
            }
        }
        if isPrism {
            Prism.monospaced = options.monospacedUI
            if (examples && !isStudioLifecycle) || (prefs.bool(forKey:"Prism.resumeDesk") && Prism.canReattachDesk(real)) {
                location = .personal
            }
        }
        workspace = examples ? demo : real
        other = examples ? real : demo
        let frame = NSRect(x: 0, y: 0, width: 1320, height: 800)
        window = MainWindow(contentRect: frame, styleMask: [.titled,.resizable,.closable,.miniaturizable,.fullSizeContentView],
                            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        if isPrism && !isCanvasLab {
            // Let AppKit position and manage its own traffic lights, including during zoom.
            let controls = NSToolbar(identifier:isBarLab ? "OpticsBar" : "WorkspaceBar")
            controls.displayMode = .iconOnly
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.toolbar = controls
        }
        window.isReleasedWhenClosed = false
        window.title = isPrism ? productName : "NEKYIA"
        window.minSize = NSSize(width: 920,height: 590)
        window.isOpaque = isPrism
        window.backgroundColor = isPrism ? .black : .clear
        window.acceptsMouseMovedEvents = true
        window.contentView = root
        window.delegate = self
        window.onFocus = { [weak self] in self?.focused() }
        window.center()
        if !testing { window.setFrameAutosaveName(isPrism ? "Prism-v1" : "DesktopPreview-v1") }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applyLook),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        if isPrism && !testing {
            let events = NSWorkspace.shared.notificationCenter
            events.addObserver(self,selector:#selector(detachForSleep),name:NSWorkspace.willSleepNotification,object:nil)
            events.addObserver(self,selector:#selector(rejoinAfterWake),name:NSWorkspace.didWakeNotification,object:nil)
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            source.setEventHandler { [weak self] in self?.releasePreviews() }
            memoryPressure = source
            source.resume()
        }
        if !isCanvasLab { menu() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        restored = true
#if ICHOR
        if rendererRecovery {
            let alert = NSAlert()
            alert.messageText = L("Терминалы открыты в SwiftTerm", "Terminals opened in SwiftTerm")
            alert.informativeText = L("Два запуска подряд прервались. В этом окне ICHOR временно отключён. При следующем запуске вернётся твоя настройка.",
                                      "Two launches ended early. ICHOR is paused for this window. Your usual setting returns on the next launch.")
            alert.beginSheetModal(for: window)
        }
#endif
        applyLook()
        suggestNames()
        if !testing, isPrism, CommandLine.arguments.count == 4,
           CommandLine.arguments[1] == "--station-session" {
            openStation(request:CommandLine.arguments[2],title:CommandLine.arguments[3])
        }
        if (isSettingsPreview && CommandLine.arguments.count == 1) || isOpticsLab || isCanvasLab || (isPrism && (!testing || isStudioCheck)) {
            let lab = CanvasLab(host:self)
            window.canvas = lab
            lab.install()
#if PRISM_OPTICS
            if isOpticsLab { OpticalDemo.begin(self) }
#endif
            if isSettingsPreview { preferences() }
            else if isStudioCheck { checkStudio(lab) }
            else if !testing, art.available, CommandLine.arguments.count == 4,
                    ["--show-art","--edit-art"].contains(CommandLine.arguments[1]),
                    let session = UUID(uuidString:CommandLine.arguments[2]),
                    let key = ArtLink.target(CommandLine.arguments[3]) {
                // An explicit user launch may target an already visible session.
                // Background publications never change the current workspace.
                Task { @MainActor [weak self] in
                    for _ in 0..<30 {
                        try? await Task.sleep(for:.milliseconds(100))
                        guard let self, !self.stopped, self.art.panel == nil else {return}
                        if let pane = self.windows[session],pane.window === self.window,
                           !pane.isHiddenOrHasHiddenAncestor, pane.available {
                            self.art.open(from:pane,id:key)
                            return
                        }
                    }
                }
            }
            else if !isCanvasLab, CommandLine.arguments.dropFirst().first == "--resume-imported" {
                resumeImports(Array(CommandLine.arguments.dropFirst(2)))
            }
            else if isCanvasLab && CommandLine.arguments.dropFirst().first == "--check-canvas" { checkCanvas(lab) }
        } else if testing {
            switch CommandLine.arguments[1] {
            case "--check-settings" where isSettingsPreview: checkSettings()
            case "--check-prism": checkPrism()
            case "--check-remote": remoteChecks()
            case "--check-linux-shell": linuxShellCheck()
            default: startChecks()
            }
        }
        if Bundle.main.bundleIdentifier?.hasPrefix("art.nekyia.lifecycle.") == true,
           CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--check-lifecycle" {
            checkLifecycle(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
        }
    }
    private func releasePreviews() {
        pictures.removeAll()
        root.overview.dropParked()
        art.webReuse.clear()
    }

    // A station owns its PTY. Drop the client before sleep so it never holds
    // stale input in a suspended SSH socket. Rejoin only visible live sessions.
    @objc private func detachForSleep() {
        releasePreviews()
        let remote = Set(workspace.projects.filter { $0.remote != nil }.map(\.id))
        let projects = remote.intersection(workerProjects)
        var targets = Set(projects.map(WakeRecovery.Target.reports))
        for (id, project) in root.workers.liveIDs where projects.contains(project) {
            guard let pane = root.workers.liveTerminal(id), pane.available || pane.opening else { continue }
            targets.insert(.worker(project: project, session: id))
        }
        for (id,view) in windows where workspace.owner(id)?.remote != nil && (view.opening || view.available) {
            reattachOnly.insert(id)
            targets.insert(.terminal(id))
        }
        wakeRecovery.suspend(targets)
        root.workers.suspend(remote)
        for id in remote {feeds[id] = nil}
        for case .terminal(let id) in targets {
            windows[id]?.disconnect()
        }
    }
    @objc private func rejoinAfterWake() {
        // Network interfaces and VPN routes may take longer to return than
        // the display. Retry only the original visible panes, attach-only.
        wakeRecovery.wake { [weak self] target in
            guard let self, !stopped else { return true }
            switch target {
            case .terminal(let id):
                guard current.displayed.contains(id), workspace.owner(id)?.remote != nil,
                      let pane = windows[id] else { return true }
                return pane.recoverAfterWake()
            case .worker(let project, let id):
                guard workerProjects.contains(project), workspace.project(project)?.remote != nil,
                      let pane = root.workers.liveTerminal(id), !pane.isHiddenOrHasHiddenAncestor else { return true }
                return pane.recoverAfterWake()
            case .reports(let project):
                guard workerProjects.contains(project), workspace.project(project)?.remote != nil,
                      workspace.project(project)?.teamLeaderID != nil else { return true }
                // A working shell doesn't mean its independent report stream
                // came back. Retry only disconnected feeds, never a live one.
                connectReports(project)
                return feeds[project]?.availability.phase == .current
            }
        }
    }

    func reconnectRemote(_ project:UUID) {
        guard let owner = workspace.project(project), owner.remote != nil, changingRoles.isEmpty else {return}
        if location != .project(project) {
            reattachOnly.formUnion(owner.board.displayed)
            show(.project(project))
        }
        feeds[project] = nil
        // A stale worker channel still looks connected to attachWorker().
        // Release it first, including any worker hidden by zoom.
        root.workers.suspend([project])
        syncWorkers()
        for id in owner.board.displayed {
            guard let pane = windows[id], !pane.opening else {continue}
            pane.disconnect()
            pane.start(attachOnly:true)
        }
        root.workers.rejoin([project])
    }
    // Dragging the slider must not rebuild chrome, disturb focus or resize PTYs.
    func setTransparency(_ region:BackgroundRegion, to value:Int) {
        let value = min(100,max(0,value))
        guard style[region] != value else { return }
        style[region] = value
        if !testing { prefs.set(value,forKey:region.rawValue) }
        refreshBackgrounds(region)
    }
    func updateGlass(material:GlassMaterial, terminals:Bool) {
        style.material = material
        style.glass = terminals
        if !testing {
            prefs.set(material.rawValue,forKey:"GlassMaterial")
            prefs.set(terminals,forKey:"Glass")
        }
        refreshBackgrounds(nil)
    }
    func applyFloatingPanels() {
        style = style.floatingPanels
        if !testing { style.save(to:prefs) }
        refreshBackgrounds(nil)
    }
    private func refreshBackgrounds(_ region:BackgroundRegion?) {
        if region != .terminal { root.shade(style,region:region) }
        if region == nil || region == .terminal {
            root.workers.shade(style)
            for pane in windows.values { pane.shade(style) }
        }
        settingsPanel?.refreshTransparency()
    }
    @objc func applyLook() {
        guard restored, !stopped else { return }
        window.appearance = NSAppearance(named: .darkAqua)
        if !testing { style.save(to: prefs) }
        settingsPanel?.refresh()
        pictures.removeAll()
        for view in browsers.values { view.applyLook(paint) }
        for pane in windows.values { pane.applyLook() }
        show(location, animate: false)
    }
    func save() {
        guard !testing, restored else { return }
        prefs.set(examples, forKey: "Examples")
        if isPrism && !examples { prefs.set(location == .personal, forKey:"Prism.resumeDesk") }
        try? WorkspaceJournal(prefs:prefs,key:examples ? "Examples.v1" : "Folders.v1").save(workspace)
    }
    func commitHistory(_ updated:Workspace) throws {
        guard !examples,updated.valid,changingRoles.isEmpty else { throw ProjectCreation.Issue(L("Проекты изменились. Повтори перенос.", "Projects have changed. Try importing again.")) }
        if !testing {
            prefs.set(try JSONEncoder().encode(workspace),forKey:"Folders.beforeHistory.v1")
            try WorkspaceJournal(prefs:prefs,key:"Folders.v1").save(updated)
        }
        workspace = updated
        suggestNames()
    }
    func switchSpace() {
        guard changingRoles.isEmpty else { return }
        save()
        mobile?.stop()
        let old = workspace
        workspace = other
        other = old
        examples.toggle()
        if usesDashboard {unreadReplies = examples ? [] : overviewReceipts.unread; suggestNames() }
        show(.overview)
    }
    /// Exercise the real desktop and pane without starting a CLI or restoring user state.
    func prepareGraphFixture(_ project:Project) throws -> SessionView {
        guard testing, isFlowPreview, windows.isEmpty, project.remote == nil,
              let id = project.leaderID, workspace.include(project) == project.id,
              let pane = ensure(id) else { throw CocoaError(.userCancelled) }
        location = .project(project.id)
        window.contentView = root
        pane.isHidden = false
        pane.configure(board:project.board)
        root.load(self)
        root.layoutSubtreeIfNeeded()
        _ = window.makeFirstResponder(pane.term)
        return pane
    }

    private func ensure(_ id: UUID) -> SessionView? {
        guard !changingRoles.contains(id) else { return nil }
        if let pane = windows[id] { return pane }
        guard let folder = workspace.owner(id), let session = workspace.session(id) else { return nil }
        let pane = SessionView(session, folder: folder.url, host: self)
        windows[id] = pane
        root.stage.addSubview(pane)
        return pane
    }
    /// Register a new local project without navigating away from the Mac user's
    /// desk, dismissing a sheet, changing the default agent or stealing focus.
    func includeFromMobile(_ folder:URL,kind:AgentKind) throws -> (project:UUID,started:Bool) {
        guard !stopped, !examples || testing, changingRoles.isEmpty,
              folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.path,
              FileManager.default.fileExists(atPath:folder.path) else { throw MobileProjects.Failure.failed }
        let (updated,project) = try MobileProjects.adding(folder:folder,kind:kind,to:workspace)
        if !testing { try WorkspaceJournal(prefs:prefs,key:"Folders.v1").save(updated) }
        workspace = updated
        let pane = project.sessions.first.flatMap { ensure($0.id) }
        if let pane {
            // The new pane starts hidden, so AppKit has not assigned its size.
            pane.frame = CGRect(x:0,y:0,width:760,height:480)
            pane.configure(board:project.board)
            pane.layoutSubtreeIfNeeded()
            pane.start()
        }
        root.sidebar.load(self)
        if location == .overview { root.overview.load(self) }
        return (project.id,pane?.available == true)
    }

    func preview(_ id: UUID) -> NSImage? {
        if let image = pictures[id] { return image }
        guard let session = workspace.session(id),
              windows[id] != nil || session.specimen != nil,
              let pane = ensure(id) else { return nil }
        pane.watching = true
        let image = thumbnail(pane, paint)
        pictures[id] = image
        return image
    }
    func refreshPreview(_ id: UUID) {
        pictures[id] = nil
        if location == .overview && !usesDashboard { root.overview.refresh(id) }
        else if location == .personal {window?.canvas?.switcher.invalidatePreview(id)}
    }

    func show(_ target: Location, focus: UUID? = nil, animate: Bool = true) {
        teamPopover?.close()
        if isPrism { window.prismInput.cancel() }
        if case .project(let id) = target, workspace.project(id) == nil { return }
        guard art.close() else {return}
        root.closeGraph(restoreFocus:false)
        let previousDesk = window.canvas?.deskKey
        window.canvas?.willShow()
        let previous = location
        if isPrism, previous != target, case .project(let id) = target {
            workspace.openedProject(id)
        }
        let settle = animate && target == previous && !isCanvasLab
        let old = settle ? windows.filter { !$0.value.isHidden }.mapValues(\.frame) : [:]
        changing = true
        location = target
        window.canvas?.prepare()
        if let focus {
            if let canvas = window.canvas,canvas.onDesk { canvas.firstFocus = focus }
            else { workspace.edit(target) { $0.select(focus) } }
        }
        let board = current
        let displayed = board.displayed
        let movingToDesk = window.canvas?.onDesk == true
        if target == .overview || previous == .overview ||
            (movingToDesk && previous != target && window.firstResponder is InputTerminal) {
            _ = window.makeFirstResponder(nil)
        }
        if target != .overview { pictures.removeAll(); root.overview.discard(allowReuse:true) }
        for (id,view) in windows {
            let hidden = !displayed.contains(id)
            if view.isHidden != hidden { view.isHidden = hidden }
            if view.watching { view.watching = false }
        }
        for id in displayed {
            guard let pane = ensure(id) else { continue }
            if pane.isHidden { pane.isHidden = false }
            pane.configure(board:board)
        }
        if isPrism, case .project(let id) = target, previous != target || focus != nil {
            root.sidebar.reveal(id, session: focus)
        }
        root.load(self)
        root.layoutSubtreeIfNeeded()
        for id in displayed {
            guard let view = windows[id] else { continue }
            let remote = workspace.owner(id)?.remote != nil
            if remote && wakeRecovery.sleeping { continue }
            if !view.started || (remote && !view.available && (previous != target || focus == id)) {
                view.start(attachOnly:remote && (view.started || reattachOnly.contains(id)))
            }
        }
        syncWorkers()
        if let id = board.focus, let pane = windows[id] {
            // didShow restores the responder after reparenting the panes.
            // Focusing the temporary stage first makes AppKit rescan the key loop.
            if movingToDesk { window.canvas?.focused = id }
            else { _ = window.makeFirstResponder(pane.term) }
        }
        changing = false
        focused()
        window.canvas?.didShow()
        art.observeFocus()
        if animate && isPrism && !isCanvasLab {
            if let lab = window.canvas, lab.onDesk {
                if previous != target || previousDesk != lab.deskKey {
                    let desks = workspace.orderedDesks
                    let from = desks.firstIndex { lab.key($0.id) == previousDesk }
                    let to = desks.firstIndex { $0.id == workspace.desk.id }
                    PrismMotion.shift(lab,dx:(to ?? 0) < (from ?? 0) ? -10 : 10)
                }
            } else if target != previous {
                let content:NSView = target == .overview ? root.overview : root.stage
                PrismMotion.shift(content,dy:7)
            } else {
                root.stage.settlePanes(from:old)
            }
        } else if animate && !isCanvasLab && window.canvas?.onDesk != true {
            if target != previous { enter(target == .overview ? root.overview : root.stage, from: CGPoint(x: 0,y: 5)) }
            else {
                for id in displayed {
                    guard let view = windows[id] else { continue }
                    if let frame = old[id] {
                        let delta = CGPoint(x: frame.midX-view.frame.midX,y: frame.midY-view.frame.midY)
                        if frame.size == view.frame.size { glide(view, by: delta) }
                        else if frame != view.frame { enter(view, from: CGPoint(x: delta.x*0.08, y: delta.y*0.08)) }
                    } else { enter(view, from: CGPoint(x: 0,y: 8)) }
                }
            }
        }
        save()
    }

    private func focused() {
        if root.graph != nil { return }
        defer { if !changing { root.refreshFocusLight(); art.observeFocus() } }
        root.workers.highlightFocus()
        if !changing, let term = window.firstResponder as? InputTerminal, let pane = term.pane, windows[pane.id] == nil {
            root.focusPath(pane.id,host:self)
            root.sidebar.focus(nil)
            for key in current.displayed { windows[key]?.highlight(false) }
            return
        }
        guard !changing, let term = window.firstResponder as? TerminalView,
              let id = windows.first(where: { $0.value.term === term })?.key,
              current.displayed.contains(id) else { return }
        if let lab = window.canvas, lab.onDesk {lab.focused = id}
        else if current.focus != id {
            workspace.edit(location) { $0.select(id) }
            save()
        }
        for key in current.displayed { windows[key]?.highlight(key == id) }
        root.sidebar.focus(id)
        root.focusPath(id,host:self)
        if isPrism && window.isKeyWindow { markRead(id) }
    }
    func modify(_ block: (inout Board) -> Void) {
        workspace.edit(location, block)
        show(location)
    }
    @objc func showOverview() { show(.overview) }
    func toggleSidebar() {
        workspace.sidebar.toggle()
        if isPrism && !isCanvasLab {
            root.setSidebar(workspace.sidebar,host:self)
            save()
        } else {
            show(location, animate: false)
            if workspace.sidebar { enter(root.navigation, from: CGPoint(x: -14, y: 0)) }
        }
    }
    func arrange() {
        if isPrism {root.stage.resetLiveLayout()}
        var ids = workspace.pins
        if case .project(let id) = location, let project = workspace.project(id) {
            ids = project.sessions.map(\.id)
            if let lead = project.leaderID {
                ids.removeAll { $0 == lead }
                ids.insert(lead, at: 0)
            }
        }
        modify { $0.arrange(ids) }
    }
    func togglePin(_ id: UUID) {
        if let canvas = window.canvas, canvas.onDesk || isCanvasLab { canvas.togglePin(id); return }
        if workspace.pins.contains(id) { workspace.unpin(id) }
        else {
            guard workspace.pins.count < Board.capacity else { info(L("На столе уже 20 окон.", "This desk already has 20 panes.")); return }
            workspace.pin(id)
            if let lab = window.canvas,lab.enabled {lab.pinToReveal[workspace.desk.id] = id}
        }
        show(location, animate: location == .personal)
    }
    func cancelDrag() {
        root.sidebar.personal?.drop = false
        root.stage.clearLanding()
        if let target = dragTarget, !isPrism { root.stage.terminal(target)?.restoreHighlight() }
        draggingToDesk = false
        dragTarget = nil
    }
    func drag(_ id: UUID, point: NSPoint?) {
        if let point {
            let stage = root.stage
            if let last = dragTarget, !isPrism { stage.terminal(last)?.restoreHighlight() }
            let sidebar = root.sidebar
            draggingToDesk = workspace.sidebar && windows[id] != nil && !workspace.pins.contains(id) &&
                sidebar.personal.frame.contains(sidebar.convert(point, from: nil))
            sidebar.personal.drop = draggingToDesk
            let p = stage.convert(point, from:nil)
            guard !draggingToDesk, stage.board.displayed.contains(id),
                  let dest = stage.board.displayed.first(where:{
                      $0 != id && stage.container($0)?.frame.contains(p) == true && stage.terminal($0) != nil
                  }), let rect = stage.container(dest)?.frame,
                  let zone = DropZone.at(p,in:rect) else {
                dragTarget = nil
                stage.clearLanding()
                return
            }
            if isPrism {
                if dest != dragTarget || zone != dragZone || stage.landingFrame == nil {
                    stage.previewLanding(id,dest,zone:zone)
                }
            } else {
                stage.terminal(dest)?.highlight(false,target:true)
            }
            dragTarget = dest
            dragZone = isPrism ? zone : .center
        } else {
            let pin = draggingToDesk, dest = dragTarget, zone = dragZone
            cancelDrag()
            if pin { togglePin(id) }
            else if let dest {
                if root.stage.hasWorkers { root.stage.placeLive(id,dest,zone:zone) }
                else { modify { $0.place(id,at:zone,of:dest) } }
            }
        }
    }
    var allProjects: [Project] { workspace.projects + other.projects }
    @discardableResult
    func discard(_ ids: [UUID], terminate: Bool = true) -> Bool {
        if terminate {
            for id in ids where windows[id]?.available == true || SessionSocket(id: id).exists {
                if allProjects.contains(where: { $0.remote != nil && $0.board.order.contains(id) }) { continue }
                do { try SessionSocket(id: id).stop() }
                catch {
                    if !stopped { info(error.localizedDescription); return false }
                }
            }
        }
        for id in ids {
            windows.removeValue(forKey: id)?.detach()
            reattachOnly.remove(id)
            pictures[id] = nil
        }
        return true
    }
    private var knownIDs: [UUID] {
        (workspace.projects + other.projects).flatMap { $0.sessions.map(\.id) }
    }
    func stopAllAndQuit() {
        guard allowQuit(), confirm(L("Завершить все процессы и выйти?", "Stop all processes and quit?"),
            L("Остановятся агенты и терминалы \(buildName), включая скрытые. Папки и раскладки сохранятся.", "All \(buildName) agents and terminals will stop, including hidden ones. Folders and layouts will be kept."),
            L("Завершить и выйти", "Stop and Quit")) else { return }
        endSessions(knownIDs) { NSApp.terminate(nil) }
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        root.swarmChat?.resume()
        if let window, !window.occlusionState.contains(.visible) {
            root.overview.dropParked()
            art.webReuse.clear()
        }
        root.overview.dashboard?.visibilityChanged()
    }
    func shutdown() {
        swarmChats.values.forEach { $0.pause() }
        mobile?.stop()
        root.overview.discard()
        guard !stopped else { return }
        stopped = true
        root.closeGraph(restoreFocus:false)
        wakeRecovery.stop()
        memoryPressure?.cancel()
        memoryPressure = nil
#if ICHOR
        startup?.finish()
#endif
        art.close(confirmed:true)
        art.webReuse.clear()
        window?.canvas?.stop()
        teamPopover?.close()
        quickOpen?.close()
        root.workers.detachAll()
        feeds.removeAll()
        browsers.removeAll()
        tunnels.removeAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        save()
        discard(testing ? knownIDs : Array(windows.keys), terminate: testing)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { allowQuit() }
    func windowWillClose(_ notification: Notification) { shutdown() }
    func allowQuit() -> Bool {
        if sheet?.busy == true || !connecting.isEmpty || !changingRoles.isEmpty { NSSound.beep(); return false }
        guard art.panel?.allowClosingDraft() != false else {return false}
        for panel in NSApp.windows where panel.isVisible {
            if let notes = panel as? ProjectNotesPanel, !notes.allowClosingDraft() {return false}
            if let guide = panel as? AgentGuidePanel, !guide.allowClosingDraft() {return false}
        }
        guard editingTeam?.allowTeamQuit() != false else {return false}
        return window?.canvas?.allowClosingTools() ?? true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !stopped && !allowQuit() { return .terminateCancel }
        shutdown()
        return .terminateNow
    }
}
