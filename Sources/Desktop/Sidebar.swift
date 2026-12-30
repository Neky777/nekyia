import AppKit

final class NavRow: Surface {
    // IDs select candidates. These are the remaining immutable inputs for reuse.
    fileprivate enum Configuration: Equatable {
        case project(path:String, remoteTitle:String?, icon:String, color:Int, count:Int, pinned:Bool)
        case session(project:UUID, icon:String, color:Int?)
    }
    fileprivate var configuration: Configuration?
    private let image = NSImageView()
    func applyName(_ value:String,onDesk:Bool) {
        if title.stringValue != value {
            title.stringValue = value
            title.setAccessibilityLabel(value)
            setAccessibilityLabel(value)
        }
        applyHint(value + (onDesk ? L(" · На столе"," · On desk") : ""))
    }
    fileprivate func applyHint(_ hint:String) {
        guard baseTip != hint else {return}
        baseTip = hint
        toolTip = activity == .idle ? hint : hint + " · " + activity.label
    }
    func turnDisclosure(opening:Bool) { PrismMotion.turn(image,opening:opening) }
    private let title: NSTextField
    private let detail: NSTextField
    private let paint: Paint
    private let pin = NSImageView()
    private let accent = Surface(1)
    fileprivate var agent:AgentKind? {didSet { if agent != oldValue {appearanceChanged()} }}
    fileprivate func showLead(_ value:Bool) {
        if pin.superview == nil {
            pin.image = glyph("crown.fill",size:10)
            pin.contentTintColor = PrismChrome.muted
            addSubview(pin)
        }
        if pin.isHidden == value { pin.isHidden = !value; needsLayout = true }
    }
    private let nested: Bool
    private let navigation: Bool
    private let expanded: Bool
    private var studio:Bool {isPrism && !isCanvasLab}
    private let fire: () -> Void
    private let inset: CGFloat
    let menuProvider: (() -> NSMenu?)?
    var disclosure: (() -> Void)? { didSet { appearanceChanged() } }
    private let dot = Surface(3)
    private var signal: PrismConstellation?
    private(set) var activity: AgentActivity = .idle
    private var baseTip:String?
    func display(_ state:AgentActivity, initial:Bool) {
        guard activity != state else {return}
        if baseTip == nil { baseTip = toolTip }
        activity = state
        hasReply = state == .reply
        let help = state == .idle ? nil : state.label
        setAccessibilityValue(help)
        toolTip = [baseTip,help].compactMap{$0}.joined(separator:" · ")
        if studio {
            if signal == nil && state != .idle && state != .reply {
                let item = PrismConstellation()
                addSubview(item)
                signal = item
            }
            signal?.show(state == .reply ? .idle : state,source:nil,transition:!initial)
            appearanceChanged()
        }
    }
    var hasReply: Bool {
        get { !dot.isHidden }
        set {
            dot.isHidden = !newValue
            setAccessibilityValue(newValue ? L("Новый ответ", "New reply") : nil)
            needsLayout = true
        }
    }
#if PRISM_OPTICS
    var lensSelected=false {didSet {if oldValue != lensSelected {appearanceChanged()}}}
#endif
    var active: Bool { didSet { if active != oldValue {appearanceChanged()} } }
    var drop = false { didSet { appearanceChanged() } }
    var over = false { didSet { if over != oldValue { appearanceChanged() } } }

    init(_ name: String, icon: String, tone: NSColor, counter: String = "", active: Bool,
         paint: Paint, nested: Bool = false, pinned: Bool = false, options: (() -> NSMenu?)? = nil, fire: @escaping () -> Void) {
        self.paint = paint
        self.fire = fire
        self.active = active
        self.menuProvider = options
        self.nested = nested
        navigation = icon == "square.grid.2x2" || icon == "rectangle.3.group"
        expanded = icon == "chevron.down"
        inset = nested ? 28 : 6
        title = caption(name, nested ? 12.5 : 13.5, nested ? .regular : .medium, paint.text)
        detail = caption(counter, 11.5, .regular, paint.secondary)
        super.init(isPrism ? 6 : 10)
        detail.alignment = .right
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        image.image = glyph(icon, size: isPrism && (icon == "chevron.down" || icon == "chevron.right") ? 10 : nested ? 12 : 15, weight: .medium)
        if studio {
            let size:CGFloat = navigation ? 14 : nested ? 10 : 9
            image.image = glyph(icon,size:size)
            detail.font = .monospacedSystemFont(ofSize:11,weight:.regular)
            detail.textColor = PrismChrome.muted
        }
        image.contentTintColor = tone
        add(image, title, detail)
        if studio && nested {addSubview(accent)}
        pin.isHidden = !pinned
        if pinned {
            pin.image = glyph("pin.fill",size:10)
            pin.contentTintColor = paint.secondary
            addSubview(pin)
        }
        dot.isHidden = true
        if isPrism {
            dot.layer?.backgroundColor = NSColor.white.cgColor
            addSubview(dot)
        }
        setAccessibilityElement(true)
        setAccessibilityLabel(pinned ? name + L(", закреплён", ", pinned") : name)
        setAccessibilityRole(.button)
        toolTip = name
        appearanceChanged()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
    override var mouseDownCanMoveWindow: Bool { false }
    fileprivate func refreshColor() {appearanceChanged()}
    private func appearanceChanged() {
        layer?.borderWidth = drop ? 1.5 : 0
        layer?.borderColor = paint.accent.cgColor
        if studio {
            PrismMotion.fill(self, active && (nested || navigation) ? PrismChrome.chosen : over ? PrismChrome.hover : .clear)
#if PRISM_OPTICS
            if active && nested && lensSelected {layer?.backgroundColor = nil}
#endif
            title.font = Prism.font(navigation ? 13.5 : 13, active ? .semibold : .medium)
            title.textColor = active || over ? PrismChrome.text : navigation ? PrismChrome.primary : NSColor(hex:0xa0a0a6)
            image.isHidden = !nested && !navigation && disclosure != nil && !over
            image.contentTintColor = agent.map(Quartet.tint) ?? (active || over ? PrismChrome.text : PrismChrome.secondary)
            accent.layer?.backgroundColor = image.contentTintColor?.cgColor
            accent.isHidden = !active
            return
        }
        layer?.backgroundColor = paint.text.withAlphaComponent(active ? 0.13 : over ? 0.07 : 0).cgColor
        if isPrism && inset > 6 { image.contentTintColor = active || over ? paint.text : paint.secondary }
        title.textColor = active || over || inset == 6 ? paint.text : paint.secondary
    }
    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        if studio {
            accent.frame = CGRect(x:0,y:floor((h-15)/2),width:2,height:15)
            let side:CGFloat = navigation ? 17 : nested ? 15 : 10
            let left:CGFloat = nested || navigation ? 10 : 5
            image.frame = CGRect(x:left,y:floor((h-side)/2),width:side,height:side)
            let start = image.frame.maxX + (navigation ? 11 : nested ? 9 : 9)
            let count = detail.stringValue.isEmpty ? 0 : ceil(detail.intrinsicContentSize.width)+8
            var end = w-8
            detail.frame = CGRect(x:end-count,y:floor((h-16)/2),width:count,height:16)
            if count > 0 {end -= count+6}
            if !pin.isHidden {
                pin.frame = CGRect(x:end-12,y:floor((h-12)/2),width:12,height:12)
                end -= 17
            }
            if hasReply {
                dot.frame = CGRect(x:end-8,y:floor((h-6)/2),width:6,height:6)
                end -= 14
            }
            if let signal,!signal.isHidden {
                let center = end-8
                signal.frame = CGRect(x:center-10,y:floor((h-20)/2),width:20,height:20)
                end -= 20
            }
            title.frame = CGRect(x:start-2,y:floor((h-18)/2),width:max(1,end-start+2),height:19)
            return
        }
        image.frame = NSRect(x: inset, y: 1, width: 24, height: h-2)
        let badge = (detail.stringValue.isEmpty ? 0 : detail.intrinsicContentSize.width + 7) + (hasReply ? 13 : 0)
        dot.frame = CGRect(x:w-badge-9,y:floor((h-6)/2),width:6,height:6)
        detail.frame = NSRect(x: w-badge-10, y: floor((h-15)/2), width: badge, height: 16)
        let pinWidth:CGFloat = pin.isHidden ? 0 : 16
        if !pin.isHidden { pin.frame = CGRect(x:w-badge-25,y:floor((h-14)/2),width:13,height:14) }
        title.frame = NSRect(x: inset+31, y: floor((h-18)/2), width: max(1,w-inset-badge-pinWidth-43), height: 19)
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    override func accessibilityPerformPress() -> Bool { fire(); return true }
    var moveToDesk: ((CGPoint,Bool) -> Void)?
    private var origin:CGPoint?
    private var pulling = false
    override func mouseDown(with event: NSEvent) {
        origin = event.locationInWindow
        pulling = false
    }
    override func mouseDragged(with event:NSEvent) {
        guard let origin,let moveToDesk else {return}
        let p = event.locationInWindow
        if !pulling && hypot(p.x-origin.x,p.y-origin.y) < 5 {return}
        pulling = true
        moveToDesk(p,false)
    }
    override func mouseUp(with event: NSEvent) {
        origin = nil
        if pulling {
            pulling = false
            moveToDesk?(event.locationInWindow,true)
            return
        }
        let p = convert(event.locationInWindow, from:nil)
        guard bounds.contains(p) else { return }
        if let disclosure, p.x < 34 { disclosure() } else { fire() }
    }
}

private final class BranchStem: Surface {
    var active = false { didSet { if active != oldValue {needsDisplay = true} } }
    override func draw(_ dirtyRect:NSRect) {
        PrismChrome.line.setFill()
        CGRect(x:0,y:0,width:1,height:bounds.height).fill()

    }
}

final class Sidebar: Surface {
    private let scroll = Scroller()
    private var expansion = [UUID:Bool]()
    private(set) var showingAll = false
    private(set) var more:NavRow?
    private var moreCount = 0
    func toggleMore() {
        guard let host else {return}
        showingAll.toggle()
        more = nil
        load(host,reopening:true)
        layoutSubtreeIfNeeded()
        if let more {PrismMotion.appear(more,duration:0.14)}
    }
    private var parents = [UUID:NavRow]()
    private var children = [UUID: NavRow]()
    private var stems = [ObjectIdentifier:BranchStem]()
    private var studio:Bool {isPrism && !isCanvasLab}
    private var items = [(NavRow, Bool)]()
    private var overview: NavRow!
    private(set) var personal: NavRow!
    private var section: NSTextField!
    private var sort: NSButton?
    private var search: Tool?
    private weak var host: Host?
    private var style: DesktopStyle?
    private var monospaced = false
    private var examples = false
    private var focusedID: UUID?
    private var plus: Tool!
    private(set) var gear: Tool!
    private let device = NSImageView()
    private var mac: NSTextField!
    private let servers = NSButton()
    @objc private func openServers() {
        host?.serversMenu().popUp(positioning:nil,at:NSPoint(x:servers.frame.minX,y:servers.frame.minY),in:self)
    }
    private let rule = Surface()
    private var offset: CGFloat?
    private var pendingReveal: UUID?
    private weak var hovered: NavRow?
#if PRISM_OPTICS
    private(set) lazy var lens = isOpticsLab && !isBarLab ? OpticalSelection(pipeline:"railLens") : nil
    private weak var lensRow:NavRow?
    func syncLens() {
        guard let lens else {return}
        let picked = OpticalControls.enabled && !isHiddenOrHasHiddenAncestor ?
            children.values.first(where: { $0.active && $0.frame.width>24 }) : nil
        if lensRow !== picked {
            lensRow?.lensSelected=false
            lensRow=picked
            lensRow?.lensSelected=true
        }
        lens.follow(picked,in:scroll.document)
    }
#endif

    override init(_ radius:CGFloat = 0) {
        super.init(radius)
        // A clip view can scroll rows out from under a stationary pointer
        // without delivering mouseExited to the old row. Only one row owns hover.
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.inVisibleRect,
            .mouseEnteredAndExited,.mouseMoved],owner:self))
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(refreshHover),
            name:NSView.boundsDidChangeNotification,object:scroll.contentView)
    }
    required init?(coder:NSCoder) { fatalError() }

    func updateHover(at point:NSPoint?) {
        var row: NavRow?
        if let point, let parent = superview, window?.isKeyWindow == true,
           !isHiddenOrHasHiddenAncestor, visibleRect.contains(convert(point,from:nil)) {
            row = hitTest(parent.convert(point,from:nil)) as? NavRow
        }
        guard row !== hovered else { return }
        hovered?.over = false
        hovered = row
        row?.over = true
    }
    @objc func refreshHover() { updateHover(at:window?.mouseLocationOutsideOfEventStream) }
    override func mouseEntered(with event:NSEvent) { refreshHover() }
    override func mouseMoved(with event:NSEvent) { updateHover(at:event.locationInWindow) }
    override func mouseExited(with event:NSEvent) { updateHover(at:nil) }

    func reveal(_ project: UUID, session: UUID? = nil) {
        expansion[project] = true
        pendingReveal = session ?? project
    }
    @objc private func showSort() {
        guard let sort, let host else { return }
        host.projectSortMenu().popUp(positioning:nil,at:CGPoint(x:sort.frame.minX,y:sort.frame.maxY),in:self)
        refreshHover()
    }

    private func buildChrome(_ host:Host) {
        self.host = host
        style = host.style
        monospaced = Prism.monospaced
        examples = host.examples
        updateHover(at:nil)
        clear()
        children.removeAll()
        parents.removeAll()
        let paint = host.paint
        let state = host.workspace
        overview = NavRow(L("Обзор", "Overview"), icon: "square.grid.2x2", tone: paint.text, counter: "⌘1",
            active: host.location == .overview, paint: paint) { [weak host] in host?.show(.overview) }
        personal = NavRow(state.desk.displayName, icon: "rectangle.3.group", tone: paint.text, counter: "⌘2",
            active: host.location == .personal, paint: paint, options: { [weak host] in host?.deskMenu() }) { [weak host] in
                if isPrism, let host, host.location == .personal { host.presentDesks() }
                else { host?.show(.personal) }
            }
        section = caption(host.examples ? L("Примеры", "Examples") : L("Проекты", "Projects"), 12, .semibold, paint.secondary)
        plus = Tool("plus", L("Новый проект   ⌘N", "New Project   ⌘N"), paint.secondary) { [weak host] in host?.newProject() }
        gear = Tool("gearshape", L("Настройки   ⌘,", "Settings   ⌘,"), paint.secondary, size: 15) { [weak host] in
            host?.preferences()
        }
        mac = caption(L("Этот Mac", "This Mac"), 13, .medium, paint.text)
        device.image = glyph("laptopcomputer", size: 15)
        device.contentTintColor = paint.secondary
        rule.layer?.backgroundColor = paint.line.cgColor
        if studio {
            section.textColor = PrismChrome.muted
            section.font = Prism.font(12,.medium)
            mac.textColor = PrismChrome.primary
            rule.layer?.backgroundColor = PrismChrome.hair.cgColor
            device.image = glyph("laptopcomputer",size:13)
            gear.image = glyph("gearshape",size:13)
            plus.image = glyph("plus",size:11)
        }
        servers.isBordered = false
        servers.title = ""
        servers.image = glyph("chevron.down",size:10)
        servers.imagePosition = .imageTrailing
        servers.alignment = .right
        servers.contentTintColor = paint.secondary
        servers.target = self
        servers.action = #selector(openServers)
        servers.toolTip = L("Выбрать сервер", "Switch server")
        add(overview, personal, section, plus, scroll, mac, device, rule, gear, servers)
        if isPrism {
            let button = NSButton(title:"", target:self, action:#selector(showSort))
            button.isBordered = false
            button.image = glyph("chevron.down",size:9,weight:.medium)
            button.imagePosition = .imageTrailing
            button.alignment = .right
            button.contentTintColor = paint.secondary
            button.toolTip = L("Сортировка проектов", "Sort Projects")
            button.setAccessibilityLabel(L("Сортировка проектов", "Sort Projects"))
            sort = button
            let find = Tool("magnifyingglass",L("Поиск   ⌘K", "Search   ⌘K"),paint.secondary,size:13) { [weak host] in host?.openSearch() }
            if studio {find.image = glyph("magnifyingglass",size:11)}
            search = find
            add(button,find)
        }
    }

    func load(_ host: Host, fromTop: Bool = false, board: Board? = nil, reopening: Bool = false) {
        let current = board ?? host.current
        // Reopening must retain focus(nil) from worker panes and canvas tools.
        if !reopening { focusedID = current.focus }
        if fromTop { offset = 0 }
        guard host.workspace.sidebar else {
            // Host.drag reads personal even with the rail closed.
            if personal == nil { buildChrome(host) }
            offset = offset ?? scroll.contentView.bounds.minY
            updateHover(at:nil)
            return
        }
        if self.host !== host || style != host.style || monospaced != Prism.monospaced || examples != host.examples {
            offset = offset ?? scroll.contentView.bounds.minY
            buildChrome(host)
        }
        let paint = host.paint
        let endpoint = host.currentServer
        if mac.stringValue != endpoint.name || mac.tag != (endpoint.remote ? 1 : 0) {
            mac.stringValue = endpoint.name
            mac.tag = endpoint.remote ? 1 : 0
            device.image = glyph(endpoint.remote ? "server.rack" : "laptopcomputer",size:studio ? 13 : 15)
        }
        servers.setAccessibilityLabel(endpoint.name + " · " + L("Серверы","Servers"))
        let pins = Set(host.workspace.pins)
        let draggable = host.window.canvas?.onDesk == true
        overview.active = host.location == .overview
        personal.active = host.location == .personal
        personal.applyName(host.workspace.desk.displayName,onDesk:false)
        if personal.drop { personal.drop = false }

        let oldParents = parents, oldChildren = children, oldStems = stems, oldItems = items
        parents = [:]
        children = [:]
        stems = [:]
        items = []
        let projects = host.navigationProjects
        let compact = studio && !host.examples && (host.workspace.projectSort ?? .recent) == .recent
        var recent = 0, folded = 0
        for (index,p) in projects.enumerated() {
            let project = p.id
            let selected = host.location == .project(project)
            let pinned = host.location == .personal && p.sessions.contains { pins.contains($0.id) }
            if compact && p.pinnedAt == nil {
                recent += 1
                if recent > 5 && !selected && !pinned && pendingReveal != project &&
                    !p.sessions.contains(where:{$0.id == pendingReveal}) {
                    folded += 1
                    if !showingAll {continue}
                }
            }
            let expanded = expansion[project] ?? (selected || pinned)
            let icon = isPrism ? (expanded ? "chevron.down" : "chevron.right") : host.icon(p)
            // Local names depend only on the path. Avoid constructing a file
            // URL for every unchanged row when switching desks.
            let remoteTitle = p.remote != nil || p.station != nil ? p.title : nil
            let projectPinned = isPrism && p.pinnedAt != nil
            let key = NavRow.Configuration.project(path:p.path, remoteTitle:remoteTitle, icon:icon, color:p.color,
                count:p.sessions.count, pinned:projectPinned)
            let row: NavRow
            if let existing = oldParents[project], existing.configuration == key {
                row = existing
                row.active = selected
            } else {
                row = NavRow(remoteTitle ?? p.title, icon:icon, tone:isPrism ? paint.secondary : paint.color(p.color),
                    counter:"\(p.sessions.count)", active:selected, paint:paint, pinned:projectPinned,
                    options:{ [weak host] in host?.projectMenu(project) }) { [weak self, weak host] in
                    if isPrism { self?.expansion[project] = true }
                    host?.show(.project(project))
                }
                row.configuration = key
                if isPrism {
                    row.disclosure = { [weak host, weak self] in
                        guard let host else { return }
                        self?.disclose(project,opening:!expanded,host:host)
                    }
                }
            }
            row.applyHint(p.path + (index < 7 ? "    ⌘\(index+3)" : ""))
            parents[project] = row
            items.append((row, false))
            if isPrism ? expanded : (selected || host.location == .personal) {
                for s in p.sessions {
                    let id = s.id
                    let onDesk = pins.contains(id)
                    if !isPrism && !selected && !onDesk { continue }
                    let hidden = current.hidden.contains(id)
                    let pin = isPrism ? "pin" : "pin.fill"
                    let symbol = !studio && p.leaderID == id ? "crown.fill" : hidden ? "eye.slash" : onDesk && !studio ? pin : s.kind.symbol
                    let color = onDesk && !isPrism ? p.color : nil
                    let key = NavRow.Configuration.session(project:project,icon:symbol,color:color)
                    let child: NavRow
                    if let existing = oldChildren[id], existing.configuration == key {
                        child = existing
                        child.active = id == focusedID
                    } else {
                        child = NavRow(s.displayName, icon:symbol, tone:color.map {paint.color($0)} ?? paint.secondary,
                            active:id == focusedID, paint:paint, nested:true,
                            options:{ [weak host] in host?.sessionMenu(id) }) { [weak host] in
                            guard let host else {return}
                            let pinned = host.workspace.pins.contains(id)
                            if let lab = host.window.canvas, lab.onDesk, pinned {
                                lab.focus(id)
                                lab.reveal(id)
                            } else if isPrism && host.location != .project(project) && !(pinned && host.location == .personal) {
                                host.show(.project(project), focus:id)
                            } else { host.modify { $0.select(id) } }
                        }
                        child.configuration = key
                    }
                    if draggable && child.moveToDesk == nil {
                        child.moveToDesk = { [weak host] location,done in
                            guard let canvas = host?.window.canvas, canvas.onDesk else {return}
                            canvas.drop(id,at:canvas.convert(location,from:nil),finish:done)
                        }
                    } else if !draggable {
                        child.moveToDesk = nil
                    }
                    child.applyName(s.displayName,onDesk:studio && onDesk)
                    if studio {
                        child.agent = s.kind
                        child.showLead(p.leaderID == id)
                        let identity = ObjectIdentifier(child)
                        let stem = oldStems[identity] ?? BranchStem()
                        stem.active = child.active
                        stems[identity] = stem
                    }
                    children[id] = child
                    items.append((child,true))
                }
            }
        }
        if folded > 0 {
            if more == nil || folded != moreCount {
                moreCount = folded
                more = NavRow(showingAll ? L("Свернуть","Show less") : L("Ещё","More"),
                              icon:"ellipsis",tone:paint.secondary,
                              counter:showingAll ? "" : String(folded),active:false,paint:paint) { [weak self] in
                    self?.toggleMore()
                }
            }
            if let more {items.append((more,false))}
        } else {more = nil}
        let changed = !items.elementsEqual(oldItems,by:{ $0.0 === $1.0 })
        if changed {
            offset = offset ?? scroll.contentView.bounds.minY
            var views: [NSView] = items.compactMap { stems[ObjectIdentifier($0.0)] }
            views.append(contentsOf:items.map { $0.0 })
#if PRISM_OPTICS
            if let lens, lens.superview === scroll.document { views.append(lens) }
#endif
            scroll.document.subviews = views
        }
        if isPrism { updateReplies(host,initial:true) }
        if reopening || changed || offset != nil || pendingReveal != nil {
            needsLayout = true
        } else {
            refreshHover()
#if PRISM_OPTICS
            syncLens()
#endif
        }
    }
    private func disclose(_ id:UUID, opening:Bool, host:Host) {
        let old = parents.merging(children,uniquingKeysWith:{p,_ in p}).mapValues { $0.frame.minY }
        expansion[id] = opening
        load(host)
        layoutSubtreeIfNeeded()
        guard PrismMotion.enabled else {return}
        parents[id]?.turnDisclosure(opening:opening)
        // The keyed shifts replace any earlier motion on retained rows.
        for (key,row) in parents.merging(children,uniquingKeysWith:{p,_ in p}) {
            guard row.frame.intersects(scroll.documentVisibleRect) else {continue}
            if let y = old[key] {
                let dy = min(14,max(-14,y-row.frame.minY))
                PrismMotion.shift(row,dy:dy)
                if let stem = stems[ObjectIdentifier(row)] { PrismMotion.shift(stem,dy:dy) }
            } else {
                PrismMotion.appear(row,duration:0.14)
            }
        }
    }

    func projectRow(_ id:UUID) -> NavRow? { isPrism ? parents[id] : nil }
    func sessionRow(_ id:UUID) -> NavRow? { children[id] }
    func updateReplies(_ host:Host, initial:Bool = false) {
        guard host.workspace.sidebar else {return}
        for project in host.workspace.projects {
            var folded = [AgentActivity]()
            let workers = studio && host.feeds[project.id]?.jobs.contains(where: \.running) == true
            for s in project.sessions {
                let leader = s.id == project.leaderID
                let state = AgentActivity.badge(studio ? host.windows[s.id]?.activity ?? .idle : .idle,
                    runningTeam:leader && workers, unread:leader && host.unreadReplies.contains(s.id))
                if let row = children[s.id] { row.display(state,initial:initial) }
                else { folded.append(state) }
            }
            projectRow(project.id)?.display(AgentActivity.aggregate(folded),initial:initial)
        }
    }
    func refreshAppearance() {
        for (row,_) in items {row.refreshColor()}
    }
    func focus(_ id: UUID?) {
        let previous = focusedID
        focusedID = id
        guard host?.workspace.sidebar == true else {return}
        if previous != id {
            if let previous, let row = children[previous] {
                row.active = false
                stems[ObjectIdentifier(row)]?.active = false
            }
            if let id, let row = children[id] {
                row.active = true
                stems[ObjectIdentifier(row)]?.active = true
            }
        }
#if PRISM_OPTICS
        syncLens()
#endif
    }
    override func layout() {
        super.layout()
        guard overview != nil, host?.workspace.sidebar == true else { return }
        let w = bounds.width, h = bounds.height
        overview.frame = studio ? CGRect(x:10,y:8,width:w-20,height:30)
                                : CGRect(x:9,y:12,width:w-18,height:36)
        personal.frame = overview.frame.offsetBy(dx: 0, dy: studio ? 31 : 38)
        let labelWidth = ceil(section.intrinsicContentSize.width)
        if studio {
            let top:CGFloat = h < 700 ? 80 : 88
            section.frame = CGRect(x:19,y:top+4,width:labelWidth+4,height:18)
            sort?.frame = CGRect(x:16,y:top-2,width:labelWidth+23,height:30)
            search?.frame = CGRect(x:w-64,y:top,width:26,height:26)
            plus.frame = CGRect(x:w-37,y:top,width:26,height:26)
            scroll.frame = CGRect(x:5,y:top+32,width:w-10,height:max(1,h-top-89))
        } else {
            section.frame = CGRect(x: 20, y: 108, width: w-60, height: 19)
            sort?.frame = CGRect(x:section.frame.minX-3,y:101,width:labelWidth+23,height:30)
            search?.frame = CGRect(x:w-69,y:101,width:29,height:30)
            plus.frame = CGRect(x: w-40, y: 101, width: 30, height: 30)
            scroll.frame = CGRect(x: 5, y: 135, width: w-10, height: max(1,h-193))
        }
        let viewport = scroll.contentSize
        var y: CGFloat = 0
        var inGroup = false
        for (row,child) in items {
            if studio {
                if !child && inGroup {y += 6}
                let x:CGFloat = child ? 24 : 5
                let rh:CGFloat = 29
                row.frame = CGRect(x:x,y:y,width:viewport.width-x-6,height:rh)
                if let stem = stems[ObjectIdentifier(row)] {
                    stem.frame = CGRect(x:15,y:y+(inGroup ? -1 : 2),width:2,height:inGroup ? rh+1 : rh-2)
                }
                y += rh + 1
                inGroup = child
                continue
            }
            let rh: CGFloat = child ? 30 : 35
            row.frame = CGRect(x: 4, y: y, width: viewport.width-8, height: rh)
            y += rh + (child ? 1 : 3)
        }
        scroll.document.frame.size = NSSize(width: viewport.width, height: max(y,viewport.height))
        if let offset {
            self.offset = nil
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(offset,max(0,y-scroll.contentSize.height))))
        }
        if let id = pendingReveal {
            pendingReveal = nil
            if let row = parents[id] ?? children[id] {
                scroll.document.scrollToVisible(row.frame)
            }
        }
        if studio {
            rule.isHidden = true
            device.frame = CGRect(x:20,y:h-36,width:18,height:18)
            mac.frame = CGRect(x:45,y:h-36,width:w-97,height:20)
            gear.frame = CGRect(x:w-43,y:h-42,width:30,height:30)
        } else {
            rule.frame = CGRect(x: 17, y: h-53, width: w-34, height: 1)
            device.frame = CGRect(x: 17, y: h-40, width: 22, height: 22)
            mac.frame = CGRect(x: 48, y: h-38, width: w-89, height: 20)
            gear.frame = CGRect(x: w-43, y: h-44, width: 30, height: 30)
        }
        servers.frame = CGRect(x:12,y:gear.frame.minY,width:max(0,w-66),height:30)
        mac.frame.size.width = max(0,servers.frame.maxX - mac.frame.minX - 18)
        refreshHover()
#if PRISM_OPTICS
        syncLens()
#endif
    }
}
