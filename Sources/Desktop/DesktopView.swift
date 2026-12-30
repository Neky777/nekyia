import AppKit
import WorkspaceKit

final class MainWindow: NSWindow {
    var onFocus: (() -> Void)?
    var canvas: CanvasLab?
    private(set) var showingTitles = false
    private var pendingTitles: Task<Void,Never>?
    lazy var prismInput = PrismInput(window:self)
    private weak var lastTerminal:InputTerminal?

    // A system overlay, sheet or separate Settings window can leave AppKit
    // pointing at the window itself. Only resume the same still-mounted input.
    func restoreTerminalIfVacant() {
        guard isPrism, isKeyWindow, attachedSheet == nil,
              firstResponder == nil || firstResponder === self ||
              (firstResponder as? NSView).map({ $0.window !== self || $0.isHiddenOrHasHiddenAncestor }) == true,
              let root = contentView as? DesktopView, root.graph == nil,
              let host = root.stage.host, host.location != .overview, host.art.panel == nil,
              let term = lastTerminal, term.window === self, !term.isHiddenOrHasHiddenAncestor,
              let pane = term.pane, pane.term === term else {return}
        if let desk = canvas, desk.onDesk {
            guard desk.editingTool == nil, desk.focused == pane.id else {return}
        } else {
            guard host.current.focus == pane.id || root.workers.liveTerminal(pane.id) === pane else {return}
        }
        _ = makeFirstResponder(term)
    }

    func setTitles(_ on: Bool) {
        guard showingTitles != on else { return }
        showingTitles = on
        (contentView as? DesktopView)?.stage.host?.updatePaneTitles()
    }
    func endCommand() {
        pendingTitles?.cancel()
        pendingTitles = nil
        setTitles(false)
    }
    func commandFlags(_ flags:NSEvent.ModifierFlags) {
        guard isKeyWindow, attachedSheet == nil,
              flags.intersection([.command,.control,.option,.shift]) == [.command] else {
            endCommand()
            return
        }
        guard pendingTitles == nil, !showingTitles else { return }
        pendingTitles = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.milliseconds(130)) } catch { return }
            guard let self, self.isKeyWindow, self.attachedSheet == nil else { return }
            self.setTitles(true)
        }
    }
    // Match the physical key in both keyboard layouts before a terminal, a
    // search field or the desk can consume the event as Find / Group.
    private func graphShortcut(_ event:NSEvent) -> Bool {
        guard !isCanvasLab, attachedSheet == nil, event.type == .keyDown, event.keyCode == 5,
              event.modifierFlags.intersection([.command,.option,.control,.shift]) == [.command,.option],
              let root = contentView as? DesktopView, let host = root.stage.host,
              host.art.panel == nil else {return false}
        if !event.isARepeat {root.toggleGraph(host)}
        return true
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if isPrism && event.type == .keyDown {
            endCommand()
            if graphShortcut(event) {return true}
            if let hub = (contentView as? DesktopView)?.stage.host?.art, attachedSheet == nil {
                if hub.available && event.keyCode == 8 && event.modifierFlags.intersection([.command,.control,.option,.shift]) == [.option,.command] {
                    hub.toggle()
                    return true
                }
                if let panel = hub.panel {
                    if event.modifierFlags.contains(.command) && panel.prepareKeyboard(event) {return true}
                    return super.performKeyEquivalent(with:event)
                }
            }
#if PRISM_OPTICS
            if isOpticsLab, attachedSheet == nil, event.keyCode == 5,
               event.modifierFlags.intersection([.command,.option,.control,.shift]) == [.command],
               let host = (contentView as? DesktopView)?.stage.host, firstResponder is InputTerminal {
                if !event.isARepeat {OpticalControls.toggle(in:host)}
                return true
            }
#endif
            if attachedSheet == nil, let graph = (contentView as? DesktopView)?.graph, graph.handle(event) { return true }
            if attachedSheet == nil, canvas?.shortcut(event) == true { return true }
            if !isCanvasLab, attachedSheet == nil, QuickOpenPanel.isShortcut(event),
               let host = (contentView as? DesktopView)?.stage.host {
                host.openSearch()
                return true
            }
        }
        return super.performKeyEquivalent(with:event)
    }
    override func sendEvent(_ event: NSEvent) {
        if isPrism {
            if event.type == .keyDown, !event.modifierFlags.contains(.command),
               firstResponder === self || firstResponder == nil { restoreTerminalIfVacant() }
            if graphShortcut(event) {return}
            if let panel = (contentView as? DesktopView)?.stage.host?.art.panel {
                if attachedSheet == nil && panel.route(event) { return }
                super.sendEvent(event)
                return
            }
            if attachedSheet == nil, let graph = (contentView as? DesktopView)?.graph {
                if event.type == .keyDown, graph.handle(event) {return}
                if event.type == .keyDown, let term = firstResponder as? InputTerminal, term.insertLineBreak(for:event) {return}
                super.sendEvent(event)
                return
            }
            if attachedSheet == nil, canvas?.route(event) == true { return }
            if event.type == .flagsChanged { commandFlags(event.modifierFlags) }
            if event.type == .keyDown || attachedSheet != nil { endCommand() }
            if attachedSheet == nil, (canvas?.onDesk != true || event.type == .gesture), prismInput.route(event) { return }
            if event.type == .keyDown, attachedSheet == nil,
               let terminal = firstResponder as? InputTerminal, terminal.insertLineBreak(for: event) { return }
        }
        if event.type == .keyDown, event.keyCode == 53,
           let stage = (contentView as? DesktopView)?.stage, stage.isResizing {
            stage.clearDrag()
            return
        }
        super.sendEvent(event)
    }
    override func becomeKey() {
        super.becomeKey()
        restoreTerminalIfVacant()
        (contentView as? DesktopView)?.swarmChat?.visibleRead()
        (contentView as? DesktopView)?.sidebar.refreshHover()
    }
    override func resignKey() {
        canvas?.switcher.dismiss()
        canvas?.navigation = DeskNavigation()
        canvas?.cancelInput()
        canvas?.showRelations(false)
        (contentView as? DesktopView)?.sidebar.updateHover(at:nil)
        if isPrism { endCommand(); prismInput.cancel() }
        (contentView as? DesktopView)?.stage.clearDrag()
        super.resignKey()
    }
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let success = super.makeFirstResponder(responder)
        if success, let terminal = firstResponder as? InputTerminal {lastTerminal = terminal}
        if success { onFocus?() }
        return success
    }
}

final class DesktopView: Surface {
    let sidebar = Sidebar()
    func showAppearance() { stage.host?.preferences(section:.appearance) }
    func applyAppearance(_ next:Quartet) {
        guard let host = stage.host else {return}
        let old = Quartet.current
        guard next != old else {return}
        Quartet.current = next
        if !host.testing, let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data,forKey:Quartet.key)
        }
        if old.theme != next.theme { host.settingsPanel?.refresh() }
        else { host.settingsPanel?.refreshWorkspaceAppearance() }
        if old.theme != next.theme || old.contrast != next.contrast {
            stage.needsDisplay = true
            host.window.canvas?.refreshGridAppearance()
        }
        if old.theme != next.theme {
            shade(host.style)
            needsLayout = true
        }
        if old.colors != next.colors || old.theme != next.theme || old.reduceMotion != next.reduceMotion {
            overview.dashboard?.redraw()
            sidebar.refreshAppearance()
            for pane in host.windows.values {pane.applyLook(); pane.needsLayout = true}
            workers.refreshAppearance()
            refreshFocusLight()
        }
        if old.dim != next.dim {
            for pane in host.windows.values {pane.refreshDim()}
            workers.refreshDim()
        }
    }
    let navigation = Surface(20)
    let sidebarBackground = PaneBackground(20)
    let overview = Overview()
    let stage = Stage()
    let focusLight = PrismFocusLight()
    let bar = Surface()
    private let barBase = PrismBarBase()
#if PRISM_OPTICS
    private(set) var toolbarLens:OpticalLens?
    private var barPending=false
    var barFloats:Bool {
        isBarLab && toolbarLens != nil && !isOverview && !isEmpty && OpticalControls.enabled
    }
    // Wait for Stage or the desk to finish reparenting and laying out the real terminals.
    func scheduleBar() {
        guard isBarLab,!barPending else {return}
        barPending=true
        DispatchQueue.main.async { [weak self] in
            guard let self else {return}
            self.barPending=false
            guard let window=self.window as? MainWindow else {return}
            let base=window.canvas?.onDesk == true ? window.canvas?.bar.base : self.barBase
            let lens=self.barFloats ? self.toolbarLens : nil
            if lens==nil {
                self.toolbarLens?.removeFromSuperview()
                self.toolbarLens?.stop()
            }
            base?.mount(lens,rail:self.sidebarVisible ? PrismChrome.railWidth(self.bounds.width) : 0)
        }
    }
#endif
    private let trail = PrismTrail()
    let strip = QuartetStatus()
    var extraTools:[Tool] {
        if let lab = stage.host?.window.canvas,lab.onDesk {return lab.bar.extraTools}
        return projectTools
    }
    private var projectTools:[Tool] {
        buttons.filter {$0.symbolName != "plus" && ($0.symbolName != "arrange" || stage.board.order.count > 1)}
    }
    func moreMenu(_ host:Host) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for tool in extraTools {
            guard let label = tool.toolTip else {continue}
            let item = Item(label,selected:tool.held) { tool.invoke() }
            item.image = tool.image
            item.isEnabled = tool.isEnabled
            switch tool.symbolName {
            case "rectangle.stack.person.crop": item.submenu = host.workerMenu()
            case "pin": item.submenu = host.window.canvas?.pinMenu()
            case "eye.slash": item.submenu = host.hiddenMenu()
            default: break
            }
            menu.addItem(item)
        }
        if let desk = host.window.canvas, desk.onDesk, !host.examples {
            let workers = Item(L("Исполнители","Workers"),icon:"rectangle.stack.person.crop") {}
            workers.submenu = desk.workerMenu()
            menu.addItem(workers)
        } else if let project = host.teamProject, project.team != nil, !host.examples {
            menu.addItem(Item(L("Обзор команды","Team status"),icon:"person.3") { [weak self,weak host] in
                guard let host, let sender = self?.trail.actions, !sender.isHiddenOrHasHiddenAncestor,
                      let current = host.teamProject, current.id == project.id else {return}
                host.showTeamSummary(current,at:sender)
            })
        }
        if strip.canReview {
            menu.addItem(Item(L("Изменения Git","Review changes"),icon:"prism.git") { [weak self] in self?.strip.openReview() })
        }
        if menu.numberOfItems > 0 {menu.addItem(.separator())}
        menu.addItem(Item(L("Поиск и команды   ⌘K","Search and commands   ⌘K"),icon:"magnifyingglass") { [weak host] in host?.openSearch() })
        menu.addItem(Item(L("Настройки…   ⌘,","Settings…   ⌘,"),icon:"gearshape") { [weak host] in host?.preferences() })
        return menu
    }
    func followSession(_ host:Host,id:UUID?) {
        guard isPrism, !isCanvasLab, host.window.canvas?.onDesk != true else {return}
        if strip.superview !== bar {bar.addSubview(strip)}
        let project:Project?
        if case .project(let key) = host.location {project = host.workspace.project(key)}
        else {project = id.flatMap(host.workspace.owner)}
        strip.follow(host,id:isOverview ? nil : id,project:isOverview ? nil : project)
    }
    let empty = Surface()
    private let shadows = PanelShadows()
    private let actions = Surface()
    private let edge = Surface()
    let unread = Surface(3)
    private var barTools: NSView { isPrism ? actions : plate }
    private lazy var plate = glass(actions, radius: 17)
    private let mark = NSImageView()
    private let activitySky = PrismConstellation()
    let workers = WorkerWall()
    private let workerSplit = PaneDivider()
    private weak var graphButton:Tool?
    private(set) var graph:ProjectGraph?
    private var lastGraphMap:GraphMap?
    private var stageWasHidden = false
    func makeGraphButton(_ host:Host) -> Tool {
        let button = Tool("project.graph",L("Граф проекта   ⌥⌘G","Project graph   ⌥⌘G"),host.paint.text) { [weak self,weak host] in
            if let host {self?.toggleGraph(host)}
        }
        button.held = graph != nil
        return button
    }
    func toggleGraph(_ host:Host) {
        guard host.window.attachedSheet == nil, host.art.panel == nil else {return}
        if graph != nil {closeGraph(); return}
        guard !host.examples else {
            host.info(L("Для графа открой свой проект.","Open a project to see its graph."))
            return
        }
        let id:UUID?
        switch host.location {
        case .project(let project): id = project
        case .personal:
            if let desk = host.window.canvas, desk.onDesk {
                id = desk.focusedProjectID
            } else {
                id = host.current.focus.flatMap(host.workspace.owner)?.id
            }
        case .overview: id = nil
        }
        if let id {openGraph(host,id); return}
        // An empty desk and Overview have no implicit target. Never index
        // whichever repository happens to be listed first in the sidebar.
        let projects = host.navigationProjects
        guard !projects.isEmpty else {
            host.info(L("Сначала открой папку проекта через ⌘O.","Open a project folder with ⌘O first."))
            return
        }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title:L("Граф проекта","Project Graph")))
        for project in projects {
            let id = project.id
            menu.addItem(Item(project.title) { [weak self,weak host] in
                if let host {self?.openGraph(host,id)}
            })
        }
        menu.popUp(positioning:nil,at:CGPoint(x:bounds.midX,y:PrismChrome.height),in:self)
    }
    private func openGraph(_ host:Host,_ id:UUID) {
        guard graph == nil, host.window.attachedSheet == nil, host.art.panel == nil,
              let project = host.workspace.project(id), !stage.isResizing else {NSSound.beep();return}
        host.window.prismInput.cancel()
        host.window.canvas?.cancelInput()
        host.window.canvas?.switcher.dismiss()
        host.window.endCommand()
        host.teamPopover?.close()
        let cached = project.remote == nil && project.station == nil && lastGraphMap?.root == project.url ? lastGraphMap : nil
        let panel = ProjectGraph(host:host,project:project,initial:cached)
        graph = panel
        graphButton?.held = true
        host.window.canvas?.bar.graphButton?.held = true
        addSubview(panel)
        stageWasHidden = stage.isHidden
        stage.isHidden = true
        panel.mount()
        needsLayout = true
        layoutSubtreeIfNeeded()
        PrismMotion.appear(panel)
    }
    func closeGraph(restoreFocus:Bool = true) {
        guard let panel = graph else {return}
        graph = nil
        lastGraphMap = panel.map
        graphButton?.held = false
        (window as? MainWindow)?.canvas?.bar.graphButton?.held = false
        stage.isHidden = stageWasHidden
        panel.unmount(restoreFocus:restoreFocus)
        needsLayout = true
    }
    private weak var workerButton: Tool?
    private weak var chatButton: Tool?
    private(set) var swarmChat: SwarmChat?
    private let chatBadge = SwarmBadge()
    private let chatSplit = PaneDivider()
    private var chatWidth: CGFloat?
    private let splitter = PaneDivider()
    private(set) weak var browser: Browser?
    private weak var barHost: Host?
    private var barStyle: DesktopStyle?
    private var barMono = false
    private var toggle, grid: Tool!
    private var name, brand, note: NSTextField!
    private var open: NSButton!
    private struct Actions:Equatable {
        let overview, personal, empty, art, workers, web, hidden, sidebar:Bool
        let chat:UUID?
        let team:String?
        let lead:Bool
    }
    private var actionState:Actions?
    private var buttons = [Tool]()
    private var sidebarVisible = true
    private weak var hiddenRailShortcut:Tool?

    private func deskShortcut(_ host:Host) -> Tool {
        let button = Tool("rectangle.stack", L("Мой стол   ⌘2", "My Desk   ⌘2"), host.paint.text) { [weak host] in
            host?.show(.personal)
        }
        hiddenRailShortcut = button
        return button
    }

    func setSidebar(_ visible:Bool, host:Host) {
        guard visible != sidebarVisible else {return}
        layer?.sublayers?.filter { $0.name == PrismMotion.exitName }.forEach { $0.removeFromSuperlayer() }
        if !visible && host.art.panel == nil { PrismMotion.closeRail(navigation) }
        sidebarVisible = visible
        actionState = nil
        sidebar.updateHover(at:nil)
        navigation.isHidden = !visible
        if let button = hiddenRailShortcut {
            buttons.removeAll { $0 === button }
            button.removeFromSuperview()
        }
        if !visible && !isOverview {
            let shortcut = deskShortcut(host)
            shortcut.styleToolbar()
            buttons.insert(shortcut,at:max(0,buttons.count-1))
            actions.addSubview(shortcut)
        }
        if visible { sidebar.load(host, reopening:true) }
        refreshBarActivity(host)
        host.window.canvas?.refreshBar()
        host.window.canvas?.bar.needsLayout = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        if visible {
            PrismMotion.shift(navigation,dx:-navigation.frame.width,duration:0.16)
            sidebar.refreshHover()
        }
    }

    private var isOverview = false
    private var isEmpty = false

    override init(_ radius: CGFloat = 0) {
        super.init(radius)
        if isPrism {
            navigation.layer?.cornerRadius = 0
            navigation.add(sidebar,edge)
            if !isCanvasLab { navigation.layer?.backgroundColor = PrismChrome.rail.cgColor }
            edge.layer?.backgroundColor = PrismChrome.line.cgColor
            unread.layer?.backgroundColor = NSColor.white.cgColor
            unread.isHidden = true
            shadows.isHidden = true
        } else {
            navigation.add(sidebarBackground,sidebar)
        }
        add(shadows, stage, overview, empty, navigation, bar, splitter, workers, workerSplit)
        if isPrism && !isCanvasLab {addSubview(focusLight)}
        chatSplit.isHidden = true
        chatSplit.toolTip = L("Ширина чата роя", "Resize swarm chat")
        chatSplit.changed = { [weak self] point, _ in
            guard let self else { return }
            chatWidth = bounds.width - convert(point, from:nil).x - 4
            needsLayout = true
        }
        chatSplit.reset = { [weak self] in self?.chatWidth = nil; self?.needsLayout = true }
        addSubview(chatSplit)
        workerSplit.toolTip = L("Размер окон воркеров", "Resize worker panes")
        workerSplit.changed = { [weak self] point, _ in
            guard let self else { return }
            let pos = self.convert(point,from:nil)
            let desk = self.stage.frame.union(self.workers.frame)
            let fraction = self.workerSplit.vertical ? (desk.maxX-pos.x)/desk.width : (desk.maxY-pos.y)/desk.height
            self.workers.portion = min(0.67,max(0.25,fraction))
            self.needsLayout = true
        }
        workerSplit.reset = { [weak self] in self?.workers.portion = nil; self?.needsLayout = true }
        mark.image = NSImage(named:"Syzygy")
        mark.imageScaling = .scaleProportionallyUpOrDown
        splitter.toolTip = L("Потяни, чтобы изменить ширину браузера. Двойной щелчок делит область пополам.", "Drag to resize the browser. Double-click for an even split.")
        splitter.changed = { [weak self] point, finished in
            guard let self else { return }
            let space = self.stage.frame.minX
            let x = self.convert(point,from:nil).x
            let right = self.chatSplit.isHidden ? self.bounds.width : self.chatSplit.frame.minX
            self.browser?.resize((right - 13.5 - x) / max(1,right - space - 18), save:finished)
        }
        splitter.reset = { [weak self] in self?.browser?.resize(0.5) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }

    private let titleShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.58)
        shadow.shadowOffset = NSSize(width:0,height:-1)
        shadow.shadowBlurRadius = 3
        return shadow
    }()

    func shade(_ style:DesktopStyle, region:BackgroundRegion? = nil) {
        if isPrism {
            layer?.backgroundColor = PrismChrome.rail.cgColor
            navigation.layer?.backgroundColor = PrismChrome.rail.cgColor
            if !isCanvasLab {
                edge.isHidden = true
                Quartet.framePanel(stage)
            }
            return
        }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if region == nil || region == .window {
            let alpha = style.backgroundAlpha(for:.window,reduced:reduced)
            // One continuous window fill, independent of panel positions and sizes.
            // With a translucent window macOS can trace individual glyphs and
            // panel silhouettes when it builds the system shadow.
            if let window, window.hasShadow != (alpha == 1) { window.hasShadow = alpha == 1 }
            layer?.backgroundColor = Paint(style:style).solid.withAlphaComponent(alpha).cgColor
            for title in [brand,name,note] where (title?.shadow != nil) != (alpha < 0.45) {
                title?.shadow = alpha < 0.45 ? titleShadow : nil
            }
        }
        if region == nil || region == .sidebar {
            sidebarBackground.update(style,region:.sidebar)
        }
        guard region == nil else { return }
        let material: NSGlassEffectView.Style = reduced ? .regular : style.material.native
        if plate.style != material { plate.style = material }
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            plate.effectIsInteractive = !reduced && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        #endif
    }
    func updateShadows() {
        guard !isPrism else { return }
        var frames = [CGRect]()
        if !stage.isHidden, let host = stage.host {
            for id in stage.board.displayed {
                guard let pane = host.windows[id], !pane.isHidden, !pane.frame.isEmpty else { continue }
                frames.append(stage.convert(pane.frame,to:shadows))
            }
        }
        if !workers.isHidden {
            for pane in workers.visiblePanes where !pane.frame.isEmpty {
                let frame = pane.convert(pane.bounds,to:workers).intersection(workers.bounds)
                if !frame.isEmpty { frames.append(workers.convert(frame,to:shadows)) }
            }
        }
        let rail = navigation.isHidden || navigation.frame.isEmpty ? nil : navigation.convert(navigation.bounds,to:shadows)
        shadows.update(sidebar:rail, panes:frames)
    }
    private func updateBar(_ host:Host) {
        let whereTo = host.location
        let paint = host.paint
        let label = isOverview && host.examples ? L("Примеры", "Examples") :
            (stage.board.hidden.isEmpty ? "" : L("Скрыто · \(stage.board.hidden.count)", "Hidden · \(stage.board.hidden.count)"))
        if isPrism && !isCanvasLab, barHost === host, barStyle == host.style, barMono == Prism.monospaced {
            name.stringValue = host.name(whereTo)
            if case .project(let id) = whereTo { name.toolTip = host.workspace.project(id)?.path }
            else { name.toolTip = nil }
            note.stringValue = label
            open.isHidden = !isOverview
            trail.update(host,id:stage.board.focus)
            refreshBarActivity(host)
            return
        }
        barHost = host
        barStyle = host.style
        barMono = Prism.monospaced
        bar.clear()
        actionState = nil
        toggle = Tool("sidebar.left", L("Боковая панель   ⌘B", "Sidebar   ⌘B"), paint.text) { [weak host] in host?.toggleSidebar() }
        grid = Tool("square.grid.2x2", L("Обзор   ⌘1", "Overview   ⌘1"), paint.text) { [weak host] in host?.show(.overview) }
        grid.isHidden = sidebarVisible || isOverview
        name = caption(host.name(whereTo), 18, .semibold, paint.text)
        if case .project(let id) = whereTo { name.toolTip = host.workspace.project(id)?.path }
        brand = caption("NEKYIA", 13.5, .heavy, paint.text)
        brand.attributedStringValue = NSAttributedString(string: "NEKYIA", attributes: [.kern: 1.35,
            .font: NSFont.systemFont(ofSize: 13, weight: .heavy), .foregroundColor: paint.text])
        brand.isHidden = !sidebarVisible
        note = caption(label, 12, .medium, paint.secondary)
        open = NSButton(title: L("Открыть папку", "Open Folder"), target: host, action: #selector(Host.openFolder))
        open.bezelStyle = .rounded
        if !isPrism { open.image = glyph("folder", size: 13) }
        open.imagePosition = .imageLeading
        open.font = .systemFont(ofSize: 12, weight: .medium)
        open.toolTip = L("Выбрать папку проекта   ⌘O", "Choose project folder   ⌘O")
        open.isHidden = !isOverview
        mark.isHidden = !isOverview
        if isPrism && !isCanvasLab {bar.add(barBase,trail)}
        if isPrism && !isCanvasLab { bar.addSubview(activitySky) }
        bar.add(toggle, grid, brand, mark, name, note, open, barTools)
        if isPrism {
            grid.isHidden = true
            mark.isHidden = false
            brand.isHidden = false
            brand.attributedStringValue = NSAttributedString(string:"NEKYIA",attributes:[
                .font:NSFont.systemFont(ofSize:14.5,weight:.semibold),.kern:2.25,.foregroundColor:NSColor.white])
            name.textColor = paint.secondary
            if !isCanvasLab {
                PrismChrome.brand(brand)
                toggle.styleToolbar()
                name.textColor = PrismChrome.secondary
                trail.update(host,id:stage.board.focus)
            }
            updateTypography()
            bar.addSubview(unread)
            refreshBarActivity(host)
        }
    }

    func load(_ host: Host) {
        closeGraph(restoreFocus:false)
        let paint = host.paint
        let whereTo = host.location
        stage.host = host
#if PRISM_OPTICS
        if isBarLab,toolbarLens==nil {toolbarLens=OpticalLens(host:host,toolbar:true)}
#endif
        stage.clearDrag()
        stage.board = host.current
        isOverview = whereTo == .overview
        isEmpty = isOverview ? host.workspace.projects.isEmpty && !host.usesDashboard : stage.board.order.isEmpty
        sidebarVisible = host.workspace.sidebar
        navigation.isHidden = !sidebarVisible
        sidebar.load(host, board:stage.board)
        empty.clear()
        updateBar(host)
        followSession(host,id:stage.board.focus)
        shade(host.style)
        let next = host.browser.flatMap { $0.shown && !isOverview && !isEmpty && host.window.canvas?.onDesk != true ? $0 : nil }
        if browser !== next {
            browser?.removeFromSuperview()
            browser = next
            if let next { addSubview(next) }
        }
        splitter.color = paint.accent
        splitter.isHidden = next == nil
        if !host.swarmChats.isEmpty || swarmChat != nil {
            for (id, chat) in host.swarmChats where host.workspace.project(id).map(chat.matches) != true {
                chat.pause()
                host.swarmChats[id] = nil
            }
            if case .project(let id) = whereTo, !host.examples || host.testing { mountSwarm(host.swarmChats[id], loading:true) }
            else { mountSwarm(nil, loading:true) }
        }
        // My Desk supplies its own bar. Leave the last project controls
        // intact until the project bar is needed again.
        if host.window.canvas?.onDesk != true || !usesPrismSettings {
            loadActions(host)
        }
        stage.isHidden = isOverview || isEmpty
        overview.isHidden = !isOverview || isEmpty
        empty.isHidden = !isEmpty
        if isEmpty && usesPrismSettings {
            FlowInk.empty(empty,host:host,overview:isOverview,mark:mark.image)
        } else if isEmpty {
            let image = NSImageView(frame: CGRect(x: 180, y: 3, width: 60, height: 48))
            image.image = isOverview ? mark.image : glyph("pin",size:30,weight:.medium)
            if !isOverview { image.contentTintColor = paint.secondary }
            let msg = caption(isOverview ? L("Создай первый проект", "Create your first project") : L("Собери свой стол", "Set up your desk"), 19, .semibold, paint.text)
            let hint = caption(isOverview ? L("Начни с одного агента или открой существующую папку.", "Start with one agent or open an existing folder.") : L("Закрепляй окна разных проектов значком булавки.", "Pin panes from different projects to this desk."), 13, .regular, paint.secondary)
            for (i,t) in [msg,hint].enumerated() {
                t.frame = CGRect(x: 0, y: 59+29*i, width: 420, height: 25)
                t.alignment = .center
            }
            let button = NSButton(title: isOverview ? L("Новый проект", "New Project") : L("Перейти в обзор", "Go to Overview"), target: host,
                                  action: isOverview ? #selector(Host.newProject) : #selector(Host.showOverview))
            button.bezelStyle = .rounded
            button.frame = CGRect(x: 113, y: 128, width: 194, height: 32)
            empty.add(image, msg, hint, button)
        }
        if !overview.isHidden { overview.load(host) }
        refreshWorkers(host)
        needsLayout = true
        stage.needsLayout = true
    }
    func mountSwarm(_ chat: SwarmChat?, loading: Bool = false) {
        if swarmChat !== chat {
            swarmChat?.pause()
            swarmChat?.view.removeFromSuperview()
            swarmChat = chat
        }
        let shown = chat?.expanded == true
        chatSplit.isHidden = !shown
        if let chat {
            if shown {
                if chat.view.superview !== self { addSubview(chat.view) }
            } else { chat.view.removeFromSuperview() }
            chatSplit.color = barHost?.paint.accent ?? .white
        }
        if !loading, let host = barHost { loadActions(host) }
        needsLayout = true
        if !loading { layoutSubtreeIfNeeded() }
        chat?.resume()
        updateSwarmBadge()
        if shown {
            DispatchQueue.main.async { [weak self] in self?.swarmChat?.visibleRead() }
        }
    }

    func updateSwarmBadge() {
        guard let chatButton, let swarmChat else { return }
        chatButton.held = swarmChat.expanded
        let count = swarmChat.unread
        chatBadge.isHidden = count == 0
        chatBadge.stringValue = String(count)
        let width: CGFloat = count > 9 ? 18 : 14
        chatBadge.frame = CGRect(x:30-width,y:0,width:width,height:14)
        let label = L("Чат роя", "Swarm Chat") + (count > 0 ? L(" · непрочитанных \(count)", " · \(count) unread") : "")
        chatButton.toolTip = label
        chatButton.setAccessibilityLabel(label)
    }

    private func loadActions(_ host:Host) {
        let whereTo = host.location
        let paint = host.paint
        let owner = host.examples || isOverview ? nil : host.teamProject
        let state = Actions(overview:isOverview, personal:whereTo == .personal, empty:isEmpty,
                            art:!isEmpty && !isOverview && host.art.available,
                            workers:!isOverview && !host.workerProjects.isEmpty, web:browser != nil,
                            hidden:!stage.board.hidden.isEmpty, sidebar:sidebarVisible,
                            chat:swarmChat?.id, team:owner?.title, lead:whereTo != .personal && owner?.leaderID != nil)
        if usesPrismSettings && actionState == state { return }
        actionState = state
        actions.clear()
        buttons = []
        if isOverview {
            buttons.append(Tool(isPrism ? "plus" : "folder.badge.plus", L("Новый проект   ⌘N", "New Project   ⌘N"), paint.text) { [weak host] in host?.newProject() })
            buttons.append(Tool("slider.horizontal.3", L("Настройки   ⌘,", "Settings   ⌘,"), paint.text) { [weak host] in host?.preferences() })
        } else {
            if isPrism && !isCanvasLab && !state.personal && !host.examples {
                let button = makeGraphButton(host)
                graphButton = button
                buttons.append(button)
            }
            if state.art {
                buttons.append(host.art.button(desk:false))
            }
            if state.workers {
                let button = Tool("rectangle.stack.person.crop",L("Воркеры · скрыть или вернуть", "Workers · Hide or show"),paint.text) { [weak host,weak self] in
                    guard let host, let button = self?.workerButton else { return }
                    host.workerMenu().popUp(positioning:nil,at:.init(x:0,y:34),in:button.isHidden ? self?.trail.actions : button)
                }
                workerButton = button
                buttons.append(button)
            }
            if !isEmpty {
                let web = Tool("safari", L("Браузер   ⌥⌘B", "Browser   ⌥⌘B"), browser == nil ? paint.text : paint.accent) { [weak host] in host?.toggleBrowser() }
                if isPrism {web.held = browser != nil}
                buttons.append(web)
            }
            if state.chat != nil {
                let button = Tool("bubble.left.and.bubble.right", L("Чат роя", "Swarm Chat"), paint.text) { [weak self] in
                    self?.swarmChat?.toggle()
                }
                chatButton = button
                button.addSubview(chatBadge)
                buttons.append(button)
                updateSwarmBadge()
            }
            if let title = state.team {
                let active = state.lead
                let help = state.personal ? L("Команда активного окна", "Active pane’s team") : L("Команда · ", "Team · ") + title
                let button = Tool(active ? "person.3.fill" : "person.3", help, active ? paint.accent : paint.text) { [weak host] in
                    host?.openCurrentTeam()
                }
                buttons.append(button)
            }
            if !stage.board.order.isEmpty {
                buttons.append(Tool(isPrism ? "arrange" : "rectangle.3.group", L("Расставить все окна   ⌘0", "Arrange all panes   ⌘0"), paint.text) { [weak host] in host?.arrange() })
            }
            if state.hidden {
                buttons.append(Tool("eye.slash", L("Скрытые окна", "Hidden Panes"), paint.text) { [weak self,weak host] in
                    guard let self else { return }
                    host?.hiddenMenu().popUp(positioning: nil, at: .init(x: 12,y: 36), in: self.actions)
                })
            }
            if !sidebarVisible {
                buttons.append(deskShortcut(host))
            }
            buttons.append(Tool("plus", whereTo == .personal ? L("Выбрать окна в обзоре", "Choose Panes in Overview") : L("Агент или терминал   ⇧⌘T", "Agent or terminal   ⇧⌘T"), paint.text) { [weak host] in
                if whereTo == .personal { host?.show(.overview) } else { host?.chooseAgent() }
            })
        }
        if usesPrismSettings && !isOverview {actions.addSubview(trail.actions)}
        for button in buttons {
            if isPrism && !isCanvasLab {button.styleToolbar(primary:button === buttons.last)}
            actions.addSubview(button)
        }
    }
    func refreshFocusLight() {
        guard isPrism, !isCanvasLab, !isBarLab, !isOverview, let host = stage.host,
              let input = window?.firstResponder as? InputTerminal,
              let pane = input.pane, input.superview === pane,
              let view = stage.container(pane.id), !view.isHiddenOrHasHiddenAncestor,
              view.window === window, !view.bounds.isEmpty else {
            focusLight.isHidden = true
            return
        }
        let desk = host.window.canvas
        if desk?.onDesk == true && (desk?.editingTool != nil || desk?.gridID == nil) {
            focusLight.isHidden = true
            return
        }
        let frame = view.convert(view.bounds,to:self)
        focusLight.show(pane.id,at:CGPoint(x:frame.minX,y:frame.minY+14),tint:Quartet.tint(pane.kind))
    }
    func focusPath(_ id:UUID?, host:Host) {
        guard isPrism && !isCanvasLab && !isOverview else {return}
        if let lab = host.window.canvas,lab.onDesk {lab.refreshBar()}
        else {trail.update(host,id:id);followSession(host,id:id);needsLayout = true}
    }
    func updateTypography() {
        guard isPrism else { return }
        name?.font = Prism.font(13,.medium)
        refreshTypeface(in:trail)
        (window as? MainWindow)?.canvas?.bar.refreshFonts()
        note?.font = Prism.font(12)
        needsLayout = true
    }
    func refreshReplyDots(_ host: Host) {
        sidebar.updateReplies(host)
        refreshBarActivity(host)
    }
    private func refreshBarActivity(_ host: Host) {
        strip.updateActivity()
        if isPrism && !isCanvasLab {
            let busy = host.windows.values.contains { $0.activity == .working } ||
                host.feeds.values.contains { $0.jobs.contains(where: \.running) }
            activitySky.isHidden = true
            mark.toolTip = busy ? L("Агенты работают","Agents working") : "NEKYIA"
        }
        unread.isHidden = sidebarVisible || !host.hasReplies
    }
    func refreshWorkers(_ host: Host) {
        workers.sync(host)
        if isPrism && host.window.canvas?.onDesk != true && host.location == .personal {
            isEmpty = host.current.order.isEmpty && workers.count == 0
            stage.isHidden = isEmpty
            empty.isHidden = !isEmpty
        }
        workerButton?.held = workers.count > 0
        workerButton?.toolTip = workers.count > 0 ? L("Воркеры · видно \(workers.count)", "Workers · \(workers.count) visible") : L("Показать воркеров", "Show workers")
        workerSplit.color = host.paint.accent
        workerSplit.isHidden = workers.isHidden
        needsLayout = true
    }
    override func layout() {
        super.layout()
        guard toggle != nil else { return }
        let w = bounds.width, h = bounds.height
        let studio = isPrism && !isCanvasLab
        let rail = sidebarVisible ? PrismChrome.railWidth(w) : 0
        let left: CGFloat = studio ? rail : (sidebarVisible ? 222 : (isPrism ? 4 : 9))
        shadows.frame = bounds
        var barY:CGFloat = 0
#if PRISM_OPTICS
        // Match both the controls and the lens to the native button axis.
        if barFloats, let window, !window.styleMask.contains(.fullScreen),
           let close = window.standardWindowButton(.closeButton) {
            let offset = close.convert(close.bounds,to:self).midY - PrismChrome.height/2
            if abs(offset) <= PrismChrome.glassInset.height { barY = offset }
        }
#endif
        bar.frame = CGRect(x:0,y:barY,width:w,height:PrismChrome.height)
        if !studio {
            let toolsWidth = CGFloat(buttons.count)*34+4
            barTools.frame = CGRect(x: w-13-toolsWidth, y: 8, width: toolsWidth, height: 35)
            for (i,t) in buttons.enumerated() { t.frame = CGRect(x: 3+i*34, y: 2, width: 32,height: 31) }
            open.frame = CGRect(x: barTools.frame.minX-161, y: 9, width: 153, height: 33)
        }
        if studio {
            let top = PrismChrome.height
            let visible: [(Tool,CGFloat)]
            if !isOverview, let add = buttons.first(where:{$0.symbolName == "plus"}) {
                let candidates = projectTools.filter { $0.symbolName != "arrange" || w-rail > 960 }
                visible = trail.toolbar(candidates,add:add,available:w-max(rail,120)-230)
            } else {
                visible = buttons.map {($0,35)}
            }
            let tools = visible.reduce(CGFloat(0)) {$0+$1.1}
            let trailing:CGFloat = isBarLab ? PrismChrome.capCenter-17 : 12
            barTools.frame = CGRect(x:w-tools-trailing,y:11,width:tools,height:30)
            for button in buttons {
                button.isHidden = !visible.contains(where:{$0.0 === button})
                if button.isHidden {button.frame = CGRect(x:tools-32,y:0,width:30,height:30)}
            }
            var offset:CGFloat = 0
            for (b,width) in visible {
                b.frame = CGRect(x:offset+2,y:0,width:width-4,height:30)
                offset += width
            }
            barBase.place(width:w,rail:rail,separator:isOverview || strip.isHidden ? nil : barTools.frame.minX-9)
            navigation.frame = CGRect(x:0,y:top,width:PrismChrome.railWidth(w),height:max(0,h-top))
            sidebar.frame = navigation.bounds
            edge.frame = CGRect(x:rail-1,y:0,width:1,height:navigation.bounds.height)
            PrismChrome.place(mark,brand,in:bar)
            activitySky.frame = mark.frame.insetBy(dx:-13,dy:-3)
            activitySky.isHidden = true
            brand.isHidden = true
            mark.isHidden = !sidebarVisible
            let x = sidebarVisible ? rail-42 : window?.styleMask.contains(.fullScreen) == true ? 12 : 88
            toggle.frame = CGRect(x:x,y:11,width:30,height:30)
            unread.frame = CGRect(x:toggle.frame.maxX-4,y:11,width:6,height:6)
            open.frame = CGRect(x:barTools.frame.minX-161,y:10,width:153,height:33)
            open.imagePosition = .noImage
            let origin = sidebarVisible ? rail+25 : x+45
            var right = (isOverview ? open.frame.minX : barTools.frame.minX)-10
            if strip.superview === bar {
                right = strip.place(end:right-13,available:right-origin-218)-10
            }
            let noteWidth = note.stringValue.isEmpty ? 0 : min(ceil(note.intrinsicContentSize.width)+7,max(0,right-origin-102))
            let width = min(ceil(name.intrinsicContentSize.width)+6,max(0,(right-origin-noteWidth)*0.6))
            name.frame = CGRect(x:origin,y:16,width:width,height:20)
            note.frame = CGRect(x:right-noteWidth,y:17,width:noteWidth,height:18)
            trail.place(from:name.frame.maxX+6,to:right-noteWidth-8)
#if PRISM_OPTICS
            if isBarLab {barBase.setOpening(after:trail,before:right-noteWidth-8)}
#endif
        } else if isPrism {
            navigation.frame = CGRect(x:4,y:48,width:214,height:h-52)
            sidebar.frame = navigation.bounds
            let pixel = 1/max(1,window?.backingScaleFactor ?? 1)
            edge.frame = CGRect(x:214-pixel,y:4,width:pixel,height:h-60)
            let x: CGFloat = window?.styleMask.contains(.fullScreen) == true ? 16 : 88
            mark.frame = CGRect(x:x,y:5,width:36,height:36)
            brand.frame = CGRect(x:x+43,y:13,width:90,height:20)
            toggle.frame = CGRect(x:x+129,y:8,width:30,height:30)
            unread.frame = CGRect(x:toggle.frame.maxX-5,y:10,width:6,height:6)
            let origin = x+178
            let right = (isOverview ? open.frame.minX : barTools.frame.minX)-12
            let noteWidth = min(ceil(note.intrinsicContentSize.width)+8, max(0,right-origin-70))
            let width = min(ceil(name.intrinsicContentSize.width)+9,max(1,right-origin-noteWidth-10))
            name.frame = CGRect(x:origin,y:13,width:width,height:20)
            note.frame = CGRect(x:name.frame.maxX+4,y:14,width:noteWidth,height:18)
            open.imagePosition = .noImage
        } else {
            navigation.frame = CGRect(x: 8,y: 51,width: 205,height: h-60)
            sidebarBackground.frame = navigation.bounds
            sidebar.frame = navigation.bounds
            brand.frame = CGRect(x: 94, y: 17, width: 73, height: 19)
            toggle.frame = CGRect(x: sidebarVisible ? 176 : 89, y: 11, width: 32, height: 29)
            grid.frame = CGRect(x: 124, y: 11, width: 32, height: 29)
            let base = sidebarVisible ? left + (isOverview ? 17 : 9) : (isOverview ? 137 : 172)
            mark.frame = CGRect(x:base,y:10,width:30,height:30)
            let start = base + (isOverview ? 38 : 0)
            let limit = (isOverview ? open.frame.minX : barTools.frame.minX) - 19 - start - note.intrinsicContentSize.width
            name.frame = CGRect(x: start, y: 13, width: min(ceil(name.intrinsicContentSize.width)+9, limit), height: 25)
            note.frame = CGRect(x: name.frame.maxX+3, y: 18, width: ceil(note.intrinsicContentSize.width)+9, height: 18)
        }
        var desk = isPrism ? CGRect(x:left,y:48,width:w-left-4,height:h-52)
                            : CGRect(x:left, y:51, width:w-left-9, height:h-60)
        if studio {
            desk = CGRect(x:left,y:PrismChrome.height,width:w-left,height:h-PrismChrome.height)
            if !isBarLab {desk = desk.insetBy(dx:8,dy:8)}
        }
        if studio {
            overview.frame = desk
            Quartet.framePanel(overview)
        } else {
            overview.frame = CGRect(x:left,y:55,width:w-left-9,height:h-60)
        }
        if let graph {
            if graph.frame != desk {graph.frame = desk}
        }
        if let chat = swarmChat, chat.expanded {
            let reserve: CGFloat = browser == nil ? 238 : 432
            let width = min(max(300, desk.width-reserve-9), max(300,min(460,chatWidth ?? round(w*0.29))))
            chat.view.frame = CGRect(x:desk.maxX-width,y:desk.minY,width:width,height:desk.height)
            chatSplit.frame = CGRect(x:chat.view.frame.minX-9,y:desk.minY,width:9,height:desk.height)
            desk.size.width -= width+9
        }
        if let browser {
            let full = desk.width-9
            let bw = min(full-132, max(310, round(full*browser.fraction)))
            browser.frame = CGRect(x:desk.maxX-bw,y:desk.minY,width:bw,height:desk.height)
            splitter.frame = CGRect(x:browser.frame.minX-9,y:desk.minY,width:9,height:desk.height)
            desk.size.width = full-bw
        }
        if !workers.isHidden {
            workerSplit.vertical = desk.width >= 620
            if workerSplit.vertical {
                let width = min(desk.width-238,max(265,round(workers.width(in:desk.size))))
                workers.frame = CGRect(x:desk.maxX-width,y:desk.minY,width:width,height:desk.height)
                workerSplit.frame = CGRect(x:workers.frame.minX-9,y:desk.minY,width:9,height:desk.height)
                desk.size.width -= width+9
            } else {
                let height = min(desk.height-169,max(151,round(desk.height*(workers.portion ?? 0.42))))
                workers.frame = CGRect(x:desk.minX,y:desk.maxY-height,width:desk.width,height:height)
                workerSplit.frame = CGRect(x:desk.minX,y:workers.frame.minY-9,width:desk.width,height:9)
                desk.size.height -= height+9
            }
        }
#if PRISM_OPTICS
        if barFloats {
            desk.size.height += desk.minY
            desk.origin.y=0
        }
        if isBarLab {scheduleBar()}
#endif
        stage.frame = desk
        (window as? MainWindow)?.canvas?.position(over:desk, bar:bar.frame)
        refreshFocusLight()
        updateShadows()
        empty.frame = CGRect(x: stage.frame.midX-210,y: stage.frame.midY-90,width: 420,height: 180)
    }
}
