import AppKit

private final class WorkerPane: Surface {
    let key: String
    private let fallbackID = UUID()
    var layoutID:UUID { session?.id ?? fallbackID }
    private let project: UUID
    var projectID:UUID { project }
    private weak var host: Host?
    private weak var wall: WorkerWall?
    private let heading = caption("",12.5,.semibold,.labelColor)
    private let activity = caption("",11.5,.medium,.secondaryLabelColor)
    private var swarmActivity: String?
    private(set) var swarmTitle: String?
    private let status = caption("",11.5,.medium,.secondaryLabelColor)
    private let dot = Surface(3)
    private let scroll = NSScrollView()
    private let text = NSTextView()
    private let header = Surface()
    let backdrop = PaneBackground()
    private var buttons = [Tool]()
    private weak var reconnect:Tool?
    private var oldStyle: DesktopStyle?
    private var reducedTransparency = false
    private var expanded = false
    private var trackingHeader: NSTrackingArea?
    private var hovered = false
    private var compactChrome:Bool { isPrism && !isCanvasLab && !isBarLab }
    private var row: TeamReport?
    private(set) var session: SessionView?
    init(job: TeamReport, owner: UUID, host: Host, wall: WorkerWall) {
        self.host = host
        self.wall = wall
        key = job.id
        project = owner
        super.init(15)
        layer?.masksToBounds = true
        layer?.borderWidth = isPrism ? 0 : 1
        if isPrism {
            layer?.cornerRadius = 0
            backdrop.isHidden = true
            dot.isHidden = true
        }
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width:9,height:10)
        text.isAutomaticLinkDetectionEnabled = false
        scroll.documentView = text
        activity.isHidden = true
        activity.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        header.add(heading,activity,dot)
        add(backdrop,header,scroll,status)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ job: TeamReport, expanded: Bool) {
        guard let host, let owner = host.workspace.project(project) else { return }
        let paint = host.paint
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let styleChanged = oldStyle != host.style || reducedTransparency != reduced
        reducedTransparency = reduced
        let rebuild = styleChanged || row?.live != job.live || self.expanded != expanded || job.workerID != row?.workerID || job.thread != row?.thread
        oldStyle = host.style
        row = job
        self.expanded = expanded
        if session?.id != job.workerID {
            detach()
            if let id = job.workerID {
                let pane = SessionView(Session(job.profile.title,agent:job.profile),folder:owner.url,
                                       host:host,workerID:id,target:owner.remote)
                if let link = owner.station { pane.stationJob = (link,job.id) }
                session = pane
                addSubview(pane,positioned:.below,relativeTo:header)
            }
        }
        session?.applyLook()
        scroll.isHidden = session != nil
        status.isHidden = session != nil
        if rebuild {
            buttons.forEach { $0.removeFromSuperview() }
            buttons.removeAll()
            if !isCanvasLab {
                buttons.append(Tool("eye.slash",L("Скрыть воркера", "Hide worker"),paint.secondary,size:13) { [weak self] in
                    guard let self else { return }
                    self.host?.feeds[self.project]?.setHidden(true,job:self.key)
                })
            }
            buttons.append(Tool(expanded ? "arrow.down.forward.and.arrow.up.backward" : "arrow.up.left.and.arrow.down.right",
                     expanded ? L("Вернуть воркеров", "Show all workers") : L("Развернуть воркера", "Expand worker"),paint.secondary,size:12) { [weak self] in
                    guard let self else { return }
                    if let canvas = self.host?.window.canvas, canvas.onDesk {
                        if canvas.deskMode { canvas.togglePane(self.layoutID) }
                        else { canvas.focus(self.layoutID); canvas.frameSelection() }
                    } else { self.wall?.zoom(self.key,host:self.host) }
                })
            if isPrism, let worker = job.workerID {
                buttons.append(Tool("pin",L("Добавить на мой стол или убрать с него", "Add to or remove from My Desk"),paint.secondary,size:12) { [weak host, project] in
                    host?.toggleWorkerPin(worker,project:project)
                })
            }
            if job.live {
                if session != nil {
                    let retry = Tool("arrow.clockwise",L("Подключить тот же терминал снова", "Reconnect to the same terminal"),paint.secondary,size:12) { [weak self] in
                        self?.session?.attachWorker()
                    }
                    reconnect = retry
                    buttons.append(retry)
                }
                buttons.append(Tool("stop.fill",L("Завершить сеанс и освободить место в команде", "End the session and free a team slot"),paint.secondary,size:11) { [weak self] in
                    guard let self, let host = self.host, let row = self.row, row.live else { return }
                    do { try host.stopWorker(row,in:self.project); self.buttons.last?.isEnabled = false }
                    catch { host.info(L("Не удалось остановить задание.", "Couldn't stop the task.")) }
                })
            } else if owner.remote == nil && job.thread != nil && job.profile == .codex {
                buttons.append(Tool("terminal",L("Продолжить эту сессию в самостоятельном Codex", "Continue this session in standalone Codex"),paint.text,size:13) { [weak self] in
                    guard let self, let row = self.row else { return }
                    self.host?.resumeWorker(row,in:self.project)
                })
            }
            buttons.forEach { header.addSubview($0) }
            if !isPrism { backdrop.update(host.style) }
            layer?.borderColor = paint.line.cgColor
            header.layer?.backgroundColor = compactChrome ? PrismChrome.labelFill.cgColor :
                isPrism ? NSColor.black.cgColor : paint.text.withAlphaComponent(0.036).cgColor
            heading.textColor = paint.text
            status.textColor = paint.secondary
            text.textColor = paint.text
            text.font = host.style.terminalFont
        }
        activity.textColor = paint.secondary
        refreshSwarm(force: true)
        let error = ["failed","interrupted"].contains(job.status)
        let tone = error ? NSColor.systemOrange : job.running ? paint.color(owner.color) : paint.secondary
        dot.layer?.backgroundColor = tone.cgColor
        let projectName = host.location == .personal ? owner.title + "   ·   " : ""
        let amount = job.usage.flatMap { usage -> String? in
            let (n,overflow) = usage.input.addingReportingOverflow(usage.output)
            return overflow ? nil : L("   ·   \(n) ток.", "   ·   \(n) tokens")
        } ?? ""
        status.stringValue = "\(projectName)\(job.profileTitle)   ·   \(job.stateLabel)\(amount)"
        status.toolTip = job.profileTitle + "\n" + (job.branch ?? owner.path)
        if session == nil && text.string != job.text {
            let follow = text.visibleRect.maxY >= text.bounds.maxY-18 || text.string.isEmpty
            text.string = job.text
            if follow { text.scrollRangeToVisible(NSRange(location:job.running ? text.string.utf16.count : 0,length:0)) }
        }
        needsLayout = true
    }

    // Channel snapshots and worker reports arrive independently. A chat
    // update should only touch the header, never reattach or rebuild a PTY.
    func refreshSwarm(force: Bool = false) {
        guard let host, let job = row, let owner = host.workspace.project(project) else { return }
        var nextTitle: String?
        var nextActivity: String?
        if let chat = host.swarmChats[project], chat.matches(owner),
           let member = chat.snapshot.liveMember(job, run: chat.snapshot.id) {
            nextTitle = member.name.map { $0 + " · " + job.profile.title } ?? job.profile.title
            nextActivity = chat.activity(for: member, job: job)
        }
        guard force || swarmTitle != nextTitle || swarmActivity != nextActivity else { return }
        let renamed = swarmTitle != nextTitle
        swarmTitle = nextTitle
        swarmActivity = nextActivity
        if force || renamed {
            let title = job.title.flatMap { $0.isEmpty ? nil : $0 } ?? job.profile.title
            if let swarmTitle {
                heading.stringValue = swarmTitle
            } else if isPrism {
                heading.stringValue = isCanvasLab ? L("Тестовый исполнитель · zsh", "Test Worker · zsh") : job.profile.title
            } else {
                heading.stringValue = session == nil ? title : job.profileTitle + (title == job.profile.title ? "" : "   ·   " + title)
            }
            heading.toolTip = [owner.title,job.profileTitle,swarmTitle ?? title,job.stateLabel,job.branch].compactMap { $0 }.joined(separator:"\n")
            heading.setAccessibilityLabel(heading.stringValue)
            updateTitleVisibility()
            if renamed, let session, window?.firstResponder === session.term {
                host.root.focusPath(session.id, host: host)
            }
        }
        needsLayout = true
    }

    func actions() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for button in buttons where button !== reconnect || session?.failed == true {
            guard let label = button.toolTip else { continue }
            let item = Item(label) { [weak button] in
                guard let button, button.isEnabled else { return }
                button.sendAction(button.action,to:button.target)
            }
            item.image = button.image
            item.isEnabled = button.isEnabled
            menu.addItem(item)
        }
        return menu
    }
    func updateTitleVisibility() {
        guard isPrism, let host else { return }
        heading.font = Prism.font(12.5,.medium)
        heading.isHidden = swarmTitle == nil && !host.titlesVisible
        needsLayout = true
    }
    override func updateTrackingAreas() {
        if let trackingHeader { removeTrackingArea(trackingHeader) }
        super.updateTrackingAreas()
        guard isPrism else { return }
        let area = NSTrackingArea(rect:CGRect(x:0,y:0,width:bounds.width,height:34),
                                  options:[.activeInKeyWindow,.mouseEnteredAndExited],owner:self)
        addTrackingArea(area)
        trackingHeader = area
    }
    override func mouseEntered(with event:NSEvent) { hovered = true; needsLayout = true }
    override func mouseExited(with event:NSEvent) { hovered = false; needsLayout = true }

    func detach() {
        session?.detach()
        session = nil
    }
    func refreshAppearance() {
        session?.applyLook()
        if compactChrome {header.layer?.backgroundColor = PrismChrome.labelFill.cgColor}
    }
    func focus(_ focused: Bool) {
        session?.refreshDim(inactive:!focused)
        guard let host else { return }
        layer?.borderColor = (focused ? host.paint.accent.withAlphaComponent(0.65) : host.paint.line).cgColor
        heading.textColor = focused ? host.paint.text : host.paint.secondary
    }
    override func mouseDown(with event: NSEvent) {
        guard let session else { return }
        window?.makeFirstResponder(session.term)
        if event.clickCount == 2 { wall?.zoom(key,host:host) }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        backdrop.frame = bounds
        let row:CGFloat = compactChrome ? PrismChrome.labelHeight : isPrism ? 26 : 36
        let overlay = compactChrome && swarmTitle == nil && session != nil && host?.persistentTitles == false && session?.failed != true
        let top:CGFloat = overlay ? 0 : row
        let wasHidden = header.isHidden
        header.isHidden = overlay && heading.isHidden
        if wasHidden && !header.isHidden { PrismMotion.appear(header,from:0.6) }
        header.frame = CGRect(x:0,y:0,width:w,height:row)
        dot.frame = CGRect(x:13,y:15,width:6,height:6)
        var right = w-4
        for b in buttons {
            b.isHidden = (isPrism && !hovered && !(compactChrome && session?.failed == true)) || (b === reconnect && session?.failed != true)
            if b.isHidden { continue }
            right -= 29
            b.frame = CGRect(x:right,y:isPrism ? 0 : 4,width:28,height:isPrism ? row : 28)
        }
        let inset = compactChrome ? PrismChrome.inset(for:w) : isPrism ? 12 : 27
        var showActivity = false
        if let swarmActivity, let session {
            let closed = session.started && !session.opening && !session.available
            let label = closed ? L("Нет связи", "Disconnected") : swarmActivity
            if activity.stringValue != label {
                activity.stringValue = label
                activity.setAccessibilityLabel(label)
                activity.toolTip = label.contains(":") ? L("Время с начала задания", "Elapsed job time") : label
            }
            // Preserve the first name when hover actions crowd the header.
            let font = activity.font ?? NSFont.systemFont(ofSize: 11.5)
            let measured = (label as NSString).size(withAttributes: [.font: font]).width
            let width = min(ceil(measured) + 6, right - inset - 78)
            if width >= 52 {
                right -= width + 6
                activity.frame = CGRect(x:right,y:floor((row-17)/2),width:width,height:17)
                showActivity = true
                right -= 4
            }
        }
        activity.isHidden = !showActivity
        heading.frame = CGRect(x:inset,y:floor((row-19)/2),width:max(1,right-inset-4),height:19)
        if let session {
            session.frame = CGRect(x:1,y:top,width:max(1,w-2),height:max(1,h-top-1))
            if !session.started && w > 64 && h > 106 && !isHidden {
                session.layoutSubtreeIfNeeded()
                session.attachWorker()
            }
            return
        }
        scroll.frame = CGRect(x:1,y:top,width:w-2,height:max(10,h-top-28))
        text.setFrameSize(NSSize(width:scroll.contentSize.width,height:max(scroll.contentSize.height,text.frame.height)))
        status.frame = CGRect(x:14,y:h-23,width:max(1,w-28),height:17)
    }
}

private final class WorkerGrid: Surface {
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        guard isPrism else { return }
        let pixel = 1/max(1,window?.backingScaleFactor ?? 1)
        NSColor(white:0.23,alpha:1).setFill()
        for pane in subviews where !pane.isHidden {
            let rect = pane.frame
            if rect.minX > 0 { CGRect(x:rect.minX-4,y:rect.minY+4,width:pixel,height:max(0,rect.height-8)).fill() }
            if rect.minY > 0 { CGRect(x:rect.minX+4,y:rect.minY-4,width:max(0,rect.width-8),height:pixel).fill() }
        }
    }
}

// Prefer fitting the whole live team. Below a readable cell size the grid
// keeps its scroll view, including when the user narrows the split by hand.
struct WorkerGridLayout {
    static func suggestedWidth(count:Int, desk:CGSize) -> CGFloat {
        let normal = desk.width * 0.42
        let rows = max(1,Int((desk.height + 8) / 190))
        guard count > rows else { return normal }
        let columns = (count + rows - 1) / rows
        return max(normal, min(desk.width * 0.66, CGFloat(columns) * 316 - 8))
    }

    let columns: Int
    let rows: Int
    let pitch: CGFloat
    init(count:Int, size:CGSize, live:Bool, prism:Bool) {
        precondition(count > 0)
        let normal = max(1,Int(size.width / (live ? 350 : count > 4 ? 219 : 305)))
        if prism && live {
            let comfortableRows = max(1,Int((size.height + 8) / 190))
            let fitColumns = max(1,Int((size.width + 8) / 232))
            let desired = (count + comfortableRows - 1) / comfortableRows
            columns = min(count, max(normal, min(fitColumns,desired)))
        } else {
            columns = min(count, normal)
        }
        rows = (count + columns - 1) / columns
        let minimum: CGFloat = live ? (prism ? 146 : 296) : 132
        pitch = max(minimum,(size.height + 8)/CGFloat(rows))
    }
}

final class WorkerWall: Surface {
    private let viewport = NSScrollView()
    private let grid = WorkerGrid()
    private var panes: [WorkerPane] = []
    private var selected: String?
    private var preferred: String?
    private var reveal: String?
    private var projects = [UUID]()
    var portion: CGFloat?
    func width(in desk: CGSize) -> CGFloat {
        if let portion { return desk.width * portion }
        guard isPrism else { return desk.width * 0.42 }
        let live = panes.filter { !$0.isHidden && $0.session != nil }.count
        return WorkerGridLayout.suggestedWidth(count:live,desk:desk)
    }
    override init(_ radius:CGFloat = 0) {
        super.init(radius)
        viewport.drawsBackground = false
        viewport.hasVerticalScroller = true
        viewport.scrollerStyle = .overlay
        viewport.autohidesScrollers = true
        viewport.documentView = grid
        addSubview(viewport)
        viewport.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(scrolled),
            name:NSView.boundsDidChangeNotification,object:viewport.contentView)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func scrolled() { (superview as? DesktopView)?.updateShadows() }
    var count: Int { panes.count }
    func terminal(_ id: String) -> SessionView? { panes.first { $0.key == id }?.session }
    func swarmTitle(_ id: UUID) -> String? { panes.first { $0.session?.id == id }?.swarmTitle }
    func refreshSwarm(_ project: UUID) {
        for pane in panes where pane.projectID == project { pane.refreshSwarm() }
    }
    var liveIDs:[(id:UUID,project:UUID)] { panes.compactMap { p in p.session.map { ($0.id,p.projectID) } } }
    func actions(for id:UUID) -> NSMenu? { panes.first { $0.session?.id == id }?.actions() }
    func container(_ id:UUID) -> NSView? { panes.first { $0.layoutID == id } }
    func liveTerminal(_ id:UUID) -> SessionView? { panes.first { $0.layoutID == id }?.session }
    func suspend(_ remote:Set<UUID>) {
        for pane in panes where remote.contains(pane.projectID) {
            guard let session = pane.session, session.opening || session.available else { continue }
            session.disconnect()
        }
    }
    func rejoin(_ remote:Set<UUID>) {
        for pane in panes where remote.contains(pane.projectID) && !pane.isHidden { pane.session?.attachWorker() }
    }
    private var focused: WorkerPane? {
        guard let term = window?.firstResponder as? InputTerminal else { return nil }
        return panes.first { !$0.isHidden && $0.session?.term === term }
    }
    func zoomFocused(_ host:Host) -> Bool {
        guard let focused else { return false }
        zoom(focused.key,host:host)
        return true
    }
    func highlightFocus() {
        let active = focused
        for pane in panes { pane.focus(pane === active) }
    }
    func detachAll() { for pane in panes { pane.detach() } }
    func contains(_ key: String) -> Bool { panes.contains { $0.key == key && !$0.isHidden } }
    func onScreen(_ key: String) -> Bool {
        panes.contains { $0.key == key && !$0.isHidden && (isPrism ? !$0.visibleRect.isEmpty : grid.visibleRect.intersects($0.frame)) }
    }
    func prefer(_ key: String) { preferred = key; reveal = key; selected = nil }
    func zoom(_ key: String, host: Host?) {
        selected = selected == key ? nil : key
        reveal = key
        if let host { host.root.refreshWorkers(host) }
    }
    func sync(_ host: Host) {
        let previousFocus = focused
        let ids = host.workerProjects
        if ids != projects { selected = nil; preferred = nil; reveal = nil; projects = ids }
        var candidates: [(UUID,TeamReport)] = []
        for id in ids {
            guard let feed = host.feeds[id] else { continue }
            for row in feed.jobs where !feed.hidden.contains(row.id) {
                if isPrism && host.location == .personal {
                    if let worker = row.workerID {
                        guard host.onDesk(worker,project:id) else { continue }
                    } else if host.window.canvas?.onDesk == true || !host.options.automaticWorkers { continue }
                }
                if row.interactive == true && row.status == "running" && row.terminal == nil { continue }
                if row.interactive == true && ["done","cancelled"].contains(row.status) {
                    if row.id == preferred && panes.contains(where: { $0.key == row.id && $0.session != nil }) {
                        preferred = nil
                    }
                    if row.id != preferred { continue }
                }
                if row.live || row.started >= host.startedAt || row.id == preferred || panes.contains(where: { $0.key == row.id }) {
                    candidates.append((id,row))
                }
            }
        }
        // Old reports must not push a terminal below the viewport. A report
        // explicitly opened from the menu can still sit beside a live CLI.
        if candidates.contains(where: { $0.1.workerID != nil }) {
            candidates.removeAll { !$0.1.live && $0.1.id != preferred }
        }
        candidates.sort {
            if $0.1.id == preferred || $1.1.id == preferred { return $0.1.id == preferred }
            if $0.1.live != $1.1.live { return $0.1.live }
            return $0.1.started > $1.1.started
        }
        let limit = max(4,candidates.filter { $0.1.live || $0.1.id == preferred }.count)
        let shown = candidates.prefix(limit).sorted {
            if $0.1.live != $1.1.live { return $0.1.live }
            return $0.1.started < $1.1.started
        }
        if reveal == nil && !panes.contains(where: { $0.session != nil }) {
            reveal = shown.first(where: { $0.1.workerID != nil })?.1.id
        }
        if !shown.contains(where: { $0.1.id == selected }) { selected = nil }
        var updated = [WorkerPane]()
        for (id,row) in shown {
            let pane = panes.first { $0.projectID == id && $0.key == row.id } ?? WorkerPane(job:row,owner:id,host:host,wall:self)
            if pane.superview == nil {
                let container:NSView = isPrism ? host.root.stage : grid
                container.addSubview(pane)
                enter(pane,from:CGPoint(x:6,y:0))
            }
            pane.isHidden = selected != nil && row.id != selected
            pane.update(row,expanded:selected == row.id)
            updated.append(pane)
        }
        for pane in panes where !updated.contains(pane) { pane.detach(); pane.removeFromSuperview() }
        panes = updated
        host.root.swarmChat?.refreshWorkerLinks()
        if previousFocus != nil, focused == nil, let id = host.current.focus {
            _ = host.window.makeFirstResponder(host.windows[id]?.term)
        }
        highlightFocus()
        isHidden = isPrism || panes.isEmpty
        if host.window.canvas?.onDesk == true {
            host.window.canvas?.sync()
        } else if isPrism {
            host.root.stage.syncLive(host,workers:panes.map(\.layoutID),zoom:panes.first(where:{$0.key == selected})?.layoutID)
        }
        needsLayout = true
    }
    func refreshDim() { for pane in panes {pane.session?.refreshDim()} }
    func refreshAppearance() { for pane in panes {pane.refreshAppearance()} }
    func updateAgentInk() { for pane in panes { pane.session?.updateAgentInk() } }
    func updateTitleVisibility() { for pane in panes { pane.updateTitleVisibility() } }
    func shade(_ style:DesktopStyle) { if !isPrism { for pane in panes { pane.backdrop.update(style) } } }
    var visiblePanes:[NSView] { panes.filter { !$0.isHidden && (isPrism ? !$0.visibleRect.isEmpty : grid.visibleRect.intersects($0.frame)) } }
    override func layout() {
        super.layout()
        guard !isHidden, bounds.width > 0, bounds.height > 0 else { return }
        defer { (superview as? DesktopView)?.updateShadows() }
        if isPrism { grid.needsDisplay = true }
        let displayed = panes.filter { !$0.isHidden }
        guard !displayed.isEmpty else { return }
        viewport.frame = bounds
        let live = displayed.contains { $0.session != nil }
        let layout = WorkerGridLayout(count:displayed.count,size:bounds.size,live:live,prism:isPrism)
        let cols = layout.columns, height = layout.pitch
        grid.frame.size = CGSize(width:bounds.width,height:height*CGFloat(layout.rows)-8)
        for (i,pane) in displayed.enumerated() {
            let r = i/cols
            let width = (bounds.width+8)/CGFloat(min(cols,displayed.count-r*cols))
            let x = round(CGFloat(i%cols)*width), y = round(CGFloat(r)*height)
            pane.frame = CGRect(x:x,y:y,width:max(1,round(CGFloat(i%cols+1)*width)-x-8),
                                height:max(1,round(CGFloat(r+1)*height)-y-8))
        }
        if let key = reveal {
            reveal = nil
            if let pane = displayed.first(where: { $0.key == key }) {
                grid.scrollToVisible(pane.frame)
            }
        }
    }
}
