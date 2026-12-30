import AppKit
import LabTerm
import WorkspaceKit
import os

// At most one outstanding wake-up per PTY. No polling when the overview is idle.
final class RedrawGate: Sendable {
    private enum State { case idle, previewOnly, queued }
    private let state = OSAllocatedUnfairLock(initialState: State.idle)
    @MainActor private var receipt:UInt64 = 0

    // A confirmed reply supersedes any older observation, even one waiting
    // for a hidden parser. Keep the preview wake and never discard PTY bytes.
    @MainActor func answerArrived() {
        receipt &+= 1
        state.withLock { if $0 == .queued { $0 = .previewOnly } }
    }

#if ICHOR
    @MainActor func sample(_ mailbox:IchorMailbox, read:@escaping @MainActor @Sendable () -> Void) {
        mailbox.sampleActivity { [weak self, receipt] in
            if self?.receipt == receipt { read() }
        }
    }
#endif

    func submit(_ work: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard state.withLock({ current in
            let wake = current == .idle
            current = .queued
            return wake
        }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [self] in
            let sample = state.withLock { current in
                defer { current = .idle }
                return current == .queued
            }
            work(sample)
        }
    }
}

final class Grip: Surface {
    var drag: ((NSPoint?) -> Void)?
    var ink = NSColor.secondaryLabelColor
    override func draw(_ dirtyRect: NSRect) {
        ink.setFill()
        for y in [-5, 0, 5] {
            for x in [-3, 2] {
                NSBezierPath(ovalIn: NSRect(x: bounds.midX + CGFloat(x) - 1,
                    y: bounds.midY + CGFloat(y) - 1, width: 2, height: 2)).fill()
            }
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { NSCursor.closedHand.push() }
    override func mouseDragged(with event: NSEvent) { drag?(event.locationInWindow) }
    override func mouseUp(with event: NSEvent) { NSCursor.pop(); drag?(nil) }
}

final class SessionView: Surface, TerminalViewDelegate {
    let id: UUID
    let kind: AgentKind
    let term = InputTerminal(frame: NSRect(x: 0, y: 0, width: 700, height: 420))
    let backdrop = PaneBackground()
    private let header = Surface()
    private final class TintOverlay:Surface {
        override func hitTest(_ point:NSPoint) -> NSView? {nil}
    }
    private var dimOverlay:TintOverlay?
    private var inactive = false
    func refreshDim(inactive value:Bool? = nil) {
        guard compactChrome else {return}
        if let value {inactive = value}
        let opacity = inactive ? CGFloat(Quartet.current.dim)/100 : 0
        if opacity == 0 && dimOverlay == nil {return}
        if dimOverlay == nil {
            let overlay = TintOverlay()
            overlay.frame = bounds
            overlay.autoresizingMask = [.width,.height]
            overlay.setAccessibilityElement(false)
            addSubview(overlay)
            dimOverlay = overlay
        }
        if let dimOverlay { PrismMotion.fill(dimOverlay,NSColor(white:0,alpha:opacity)) }
    }
    private let agentMark = NSImageView()
    private var screenTheme: Quartet.Theme?
    let crown = NSImageView()
    var captionVisible: Bool { !name.isHidden && !header.isHidden }
    var captionText: String { name.stringValue }
    private let dropShade = Surface()
    private var trackingHeader: NSTrackingArea?
    private var hovered = false
    private let grip = Grip()
    private let marker = Surface(3)
    private let name = caption("", 12.5, .medium, .labelColor)
    private var gate = RedrawGate()
    private struct ToolState: Equatable {
        let pinned:Bool
        let zoom:Bool? // nil when this layout has no expand control.
        let restart:String?
    }
    private var toolState:ToolState?
    private var tools = [Tool]()
    private let resumeButton = FlowButton(L("Продолжить", "Resume"),.secondary)
    private let resumeHint = NSTextField(wrappingLabelWithString:"")
    private var waitingForHistory = false
    private var tint = NSColor.secondaryLabelColor
    private(set) var started = false
    private(set) var failed = false
    private(set) var reportedCodexMarker: String?
    private let folder: URL
    private let specimen: Specimen?
    private weak var host: Host?
    private var reducedTransparency: Bool?
    private var theme: DesktopStyle?
    private var channel: SessionChannel?
    private var mobileInput: MobileInput?
#if ICHOR
    private(set) var mirror: IchorMirror?
#endif
    private(set) var opening = false
    private var generation = UUID()
    private let remote: RemoteTarget?
    private let worker: Bool
    private(set) var shellPid: Int32 = 0
    private(set) var reconnected = false
    private var lastSize: TerminalSize?
    var available: Bool { channel != nil }
    private var observesActivity: Bool { isPrism && !isCanvasLab && !worker && kind != .zsh }
    var watching = false { didSet { channel?.watching = watching || observesActivity } }
    private(set) var activity = AgentActivity.idle
    private var settle: Task<Void, Never>?
    private var lostConnection = false
    private var footer = AgentFooter()

    private func setActivity(_ value: AgentActivity) {
        settle?.cancel()
        settle = nil
        guard value != activity else { return }
        let old = activity
        activity = value
        host?.agentDidChange(self, from:old)
    }

    func answerArrived() {
        guard observesActivity else { return }
        gate.answerArrived()
        settle?.cancel()
        settle = nil
        if activity == .working || activity == .waiting { setActivity(.idle) }
    }

    private func classifiedFooter() -> AgentActivity {
        footer.classify(term.activeFooter, kind:kind)
    }

    private func readActivity() {
        guard observesActivity, available else { return }
#if ICHOR
        if let channel, let mailbox = channel.display {
            gate.sample(mailbox) { [weak self, weak channel] in
                guard let self, let channel, self.channel === channel else { return }
                self.applyFooter()
            }
            return
        }
#endif
        applyFooter()
    }

    private func applyFooter() {
        let signal = classifiedFooter()
        // An erase + repaint can straddle two PTY reads. Require one
        // settled frame before dropping an established activity indicator.
        if signal != .idle || activity == .idle { setActivity(signal); return }
        guard settle == nil else { return }
        settle = Task { @MainActor [weak self] in
            try? await Task.sleep(for:.milliseconds(320))
            guard !Task.isCancelled, let self, self.available else { return }
            self.setActivity(self.classifiedFooter())
        }
    }

    var needsCodexRestartChoice: Bool {
        guard !worker, remote == nil, kind == .codex,
              let session = host?.workspace.session(id) else { return false }
        return session.history == nil && session.codexMarker == nil && !SessionSocket(id: id).exists
    }

    func codexRestartMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(Item(L("Продолжить существующую беседу…", "Resume Existing Conversation…"), icon: "clock") { [weak self] in
            self?.start(picker: true)
        })
        menu.addItem(Item(L("Начать новую беседу", "Start New Conversation"), icon: "plus") { [weak self] in
            self?.start(explicit: true)
        })
        return menu
    }

    // A disconnected remote process may still be working. Only the separate
    // launch action may create a process if its original holder is gone.
    var reconnectsToRemote: Bool { remote?.isStation == true || (remote != nil && lostConnection) }

    func restartFromArrow() {
        if reconnectsToRemote { start(explicit: true, attachOnly: true); return }
        guard needsCodexRestartChoice else { start(explicit: true); return }
        guard host?.window.attachedSheet == nil else { return }
        codexRestartMenu().popUp(positioning: nil, at: NSPoint(x: max(0, bounds.width - 70), y: 34), in: self)
    }

    init(_ session: Session, folder: URL, host: Host, workerID: UUID? = nil, target: RemoteTarget? = nil) {
        worker = workerID != nil
        id = workerID ?? session.id
        kind = session.kind
        remote = target ?? host.workspace.owner(session.id)?.remote
        self.folder = folder
        specimen = session.specimen
        self.host = host
        super.init(15)
        layer?.masksToBounds = true
        if isPrism && !isCanvasLab {add(backdrop,term,header)} else {add(backdrop,header,term)}
        header.add(grip, marker, name)
        if isPrism {
            layer?.cornerRadius = 0
            layer?.backgroundColor = PrismChrome.labelFill.cgColor
            if compactChrome {
                agentMark.image = glyph(kind.symbol,size:12)
                agentMark.contentTintColor = Quartet.tint(kind)
                header.addSubview(agentMark)
            }
            backdrop.isHidden = true
            marker.isHidden = true
            grip.isHidden = true
            allowedTouchTypes.insert(.indirect)
            term.allowedTouchTypes.insert(.indirect)
            header.allowedTouchTypes.insert(.indirect)
            crown.image = glyph("crown.fill",size:11.5,weight:.medium)
            crown.setAccessibilityLabel(L("Оркестратор", "Orchestrator"))
            header.addSubview(crown)
            dropShade.layer?.backgroundColor = NSColor(white:1,alpha:0.08).cgColor
            dropShade.isHidden = true
            addSubview(dropShade)
        }
        resumeButton.target = self
        resumeButton.action = #selector(resumeImported)
        resumeButton.bezelStyle = .rounded
        resumeButton.isHidden = true
        resumeHint.isHidden = true
        resumeHint.alignment = .center
        resumeHint.font = .systemFont(ofSize:13)
        resumeHint.textColor = .secondaryLabelColor
        resumeHint.maximumNumberOfLines = 3
        add(resumeButton,resumeHint)
        term.pane = self
        term.enableDrop()
        term.terminalDelegate = self
        term.resolvesLinksAgainstShellDirectory = true
        term.changeScrollback(host.options.scrollback)
        term.highlightsAllSearchMatches = true
        grip.toolTip = L("Перетянуть в другое окно или на «Мой стол»", "Drag to another pane or to My Desk")
        grip.drag = { [weak self] point in
            guard let self else { return }
            self.host?.drag(self.id, point: point)
        }
        isHidden = !worker
        if worker {
            backdrop.isHidden = true
            header.isHidden = true
        }
        applyLook()
        if let specimen {
            let dims = term.terminalDimensions
            term.feed(text: specimen.art(columns: dims.cols, rows: dims.rows, accent: host.style.accent))
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func shade(_ style: DesktopStyle) {
        if isPrism { return }
        backdrop.update(style)
        theme?.windowTransparency = style.windowTransparency
        theme?.sidebarTransparency = style.sidebarTransparency
        theme?.terminalTransparency = style.terminalTransparency
        theme?.material = style.material
        theme?.glass = style.glass
    }

    func updateAgentInk() {
        let selected: UInt8 = isPrism && kind.supportsTeam ? (host?.agentInkMode ?? 0) : 0
        // The low bits retain the palette (1 Soft, 2 Mono). Bit 2 only
        // normalizes Codex backgrounds. Original remains completely untouched.
        let mode: UInt8 = selected != 0 && kind == .codex ? selected | 4 : selected
        guard term.agentInkMode != mode else {return}
        term.agentInkMode = mode
#if ICHOR
        if let host { mirror?.applyInk(host.paint) }
#endif
        term.requestRedraw()
    }

    func applyLook() {
        updateAgentInk()
        guard let host else { return }
        let paint = host.paint
        let dim = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let motion: TerminalMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Quartet.current.reduceMotion ? .direct : host.motion
        if term.motionMode != motion { term.motionMode = motion }
        if compactChrome { agentMark.contentTintColor = Quartet.tint(kind) }
        guard dim != reducedTransparency || theme != host.style || screenTheme != Quartet.current.theme else { return }
        screenTheme = Quartet.current.theme
        if compactChrome {layer?.backgroundColor = PrismChrome.labelFill.cgColor}
        reducedTransparency = dim
        let previous = theme
        theme = host.style
        if previous?.fontSize != host.style.fontSize || previous?.font != host.style.font {
            term.font = host.style.terminalFont
            needsLayout = true
        }
        if !started, let specimen, previous != nil {
            let grid = term.terminalDimensions
            term.feed(text: "\u{1b}c" + specimen.art(columns: grid.cols, rows: grid.rows, accent: host.style.accent))
        }
        shade(host.style)
        header.layer?.backgroundColor = isPrism ? PrismChrome.labelFill.cgColor : paint.text.withAlphaComponent(0.036).cgColor
        name.textColor = paint.text
        term.nativeForegroundColor = compactChrome ? NSColor(hex:0xd8d8dc) : paint.text
        term.nativeBackgroundColor = isPrism ? PrismChrome.labelFill : paint.solid.withAlphaComponent(0)
        term.installColors(paint.ansi)
#if ICHOR
        mirror?.applyInk(paint)
        mirror?.fit()
#endif
        term.caretColor = paint.accent
        if isPrism { term.caretTextColor = .black; term.selectedTextForegroundColor = .white }
        term.selectedTextBackgroundColor = paint.accent.withAlphaComponent(0.32)
        term.requestRedraw()
    }

    func configure(board:Board? = nil) {
        guard let host, let project = host.workspace.owner(id),
              let session = project.sessions.first(where: { $0.id == id }) else { return }
        if observesActivity, channel == nil {
            setActivity(lostConnection ? .offline : failed ? .failed : .idle)
        }
        let board = board ?? host.current
        let paint = host.paint
        let former = session.history?.wasLeader == true && project.team?.leader != id
        let leadSetup = former && session.kind != .codex
        waitingForHistory = session.history != nil && !started && !SessionSocket(id:id).exists
        resumeButton.isHidden = !waitingForHistory
        resumeHint.isHidden = !waitingForHistory
        term.isHidden = waitingForHistory
#if ICHOR
        mirror?.fit()
#endif
        if waitingForHistory {
            resumeButton.title = leadSetup ? L("Выбрать команду", "Choose Team") : L("Продолжить", "Resume")
            resumeHint.stringValue = leadSetup ? L("Оркестратор · ", "Orchestrator · ") + session.kind.title :
                (former ? L("Codex · без команды", "Codex · No team") : L("История · ", "History · ") + session.kind.title)
            resumeButton.toolTip = L("Проверить, что беседа закрыта в NEKYIA 1, и продолжить с прежним ID", "Verify the conversation is closed in NEKYIA 1 and resume with the same ID")
        }
        tint = paint.color(project.color)
        let lead = project.leaderID == id
        if isPrism {
            let title = compactChrome ? session.displayName : kind == .zsh && session.title.hasPrefix("zsh") ? session.title : kind.title
            if name.stringValue != title {
                name.stringValue = title
                name.setAccessibilityLabel(title)
            }
            updateNameHint(project:project,session:session)
            setAccessibilityLabel((lead ? L("Оркестратор, ", "Orchestrator, ") : "") + title + ", " + project.title)
            updateTitleVisibility()
        } else {
            let context = host.location == .personal ? project.title + "   /   " : ""
            name.stringValue = context + (lead ? L("Оркестратор · ", "Orchestrator · ") : "") + session.displayName + (opening ? L(" · подключение…", " · connecting…") : started && !available ? (remote == nil ? L(" · завершён", " · ended") : L(" · нет связи", " · disconnected")) : "")
            let role = nameRole(project)
            name.toolTip = session.kind.title + " · " + (role ?? session.kind.detail) + "\n" + project.path
            grip.ink = paint.secondary
            grip.needsDisplay = true
            configureTools(host, board)
        }
        highlight(board.focus == id)
        needsLayout = true
    }

    private func configureTools(_ host:Host, _ board:Board) {
        let pinned = host.workspace.pins.contains(id)
        let expandable = !isCanvasLab && host.window.canvas?.onDesk != true && board.visible.count > 1
        let zoom = board.zoom == id
        let restartHelp:String?
        if exited {
            restartHelp = reconnectsToRemote ? L("Подключить тот же терминал снова", "Reconnect to the same terminal") :
                kind == .zsh ? L("Запустить новый zsh", "Start new zsh") :
                needsCodexRestartChoice ? L("Продолжить беседу Codex или начать новую", "Resume a Codex conversation or start a new one") :
                L("Продолжить в \(kind.title)", "Resume in \(kind.title)")
        } else { restartHelp = nil }
        let state = ToolState(pinned:pinned, zoom:expandable ? zoom : nil, restart:restartHelp)
        // Prism's inks are fixed. Preview still follows the current palette.
        if isPrism && toolState == state { return }
        toolState = state
        let paint = host.paint
        tools.forEach { $0.removeFromSuperview() }
        let token = id
        let menu = Tool("ellipsis", L("Действия с окном", "Pane actions"), paint.secondary) { [weak self] in
            guard let self else { return }
            self.host?.sessionMenu(self.id).popUp(positioning: nil, at: NSPoint(x: self.bounds.width-50, y: 34), in: self)
        }
        tools = [menu]
        if expandable {
            let expand = Tool(zoom ? "arrow.down.forward.and.arrow.up.backward" : "arrow.up.left.and.arrow.down.right",
                              zoom ? L("Вернуть раскладку", "Restore layout") : L("Развернуть   ⌘↩", "Expand   ⌘↩"), paint.secondary, size: 12) { [weak host] in
                host?.modify { $0.expand(token) }
            }
            tools.append(expand)
        }
        let pin = Tool(pinned ? "pin.fill" : "pin", pinned ? L("Открепить от моего стола", "Unpin from my desk") : L("На мой стол", "Add to My Desk"),
                       pinned ? tint : paint.secondary, size: 13) { [weak host] in host?.togglePin(token) }
        tools.append(pin)
        if let restartHelp {
            tools.append(Tool("arrow.clockwise", restartHelp, paint.text) { [weak self] in self?.restartFromArrow() })
        }
        tools.forEach { header.addSubview($0) }
    }
    private func nameRole(_ project:Project) -> String? {
        if let station = project.station { return "Server AI · " + station.permission.title }
        guard project.leaderID == id, let team = project.team else {return nil}
        return team.roster.lead.label(team.mode.title)
    }
    func updateNameHint(project:Project,session:Session) {
        let hint = [project.title,session.displayName,nameRole(project)].compactMap { $0 }.joined(separator:" · ")
        if name.toolTip != hint { name.toolTip = hint }
        if header.toolTip != hint { header.toolTip = hint }
    }
    private var underToolbar:Bool {
#if PRISM_OPTICS
        return isBarLab && frame.minY == 0 && host?.root.barFloats == true
#else
        return false
#endif
    }
    private var compactChrome:Bool { isPrism && !isCanvasLab && !isBarLab }
    private var exited:Bool { started && !available && !opening }
    private var headerHeight:CGFloat { compactChrome ? PrismChrome.labelHeight : 26 }
    override func updateTrackingAreas() {
        if let trackingHeader { removeTrackingArea(trackingHeader) }
        super.updateTrackingAreas()
        guard isPrism, !worker else { return }
        let area = NSTrackingArea(rect:CGRect(x:0,y:underToolbar ? PrismChrome.height : 0,width:bounds.width,height:headerHeight),
                                  options:[.activeInKeyWindow,.mouseEnteredAndExited], owner:self)
        addTrackingArea(area)
        trackingHeader = area
    }
    override func mouseEntered(with event:NSEvent) {
        if isPrism { hovered = true; if !compactChrome || !header.isHidden {updateTitleVisibility()} }
        else { super.mouseEntered(with:event) }
    }
    override func mouseExited(with event:NSEvent) {
        if isPrism { hovered = false; if !compactChrome || !header.isHidden {updateTitleVisibility()} }
        else { super.mouseExited(with:event) }
    }
    func updateTitleVisibility() {
        guard isPrism, !worker, let host else { return }
        name.font = Prism.font(12.5,.medium)
        agentMark.contentTintColor = Quartet.tint(kind)
        let wasHidden = name.isHidden
        name.isHidden = !host.titlesVisible && !(compactChrome ? exited : hovered)
        if compactChrome { header.isHidden = name.isHidden }
        // Derive this from the same inputs as layoutPrism. The Bar preview
        // updates header.isHidden only during the subsequent layout pass.
        if hovered || (compactChrome && exited) {
            configureTools(host, host.current)
        }
        if wasHidden && !name.isHidden { PrismMotion.appear(header,from:0.6) }
        crown.isHidden = name.isHidden || host.workspace.owner(id)?.leaderID != id
        needsLayout = true
    }
    private func layoutPrism() {
        let w = bounds.width, h = bounds.height
        dropShade.frame = bounds
        let inset = PrismChrome.inset(for:w)
        let row = headerHeight
        let covered=underToolbar
        header.frame = CGRect(x:0,y:covered ? PrismChrome.height : 0,width:w,height:row)
        if isBarLab {header.isHidden=covered && name.isHidden && !hovered}
        header.layer?.backgroundColor = compactChrome ? PrismChrome.labelFill.cgColor : PrismChrome.rail.cgColor
        var right = w-6
        for (index,button) in tools.enumerated() {
            button.isHidden = !(hovered || (compactChrome && exited)) || (index > 0 && right < 120)
            if !button.isHidden {
                right -= row
                button.frame = CGRect(x:right,y:0,width:row,height:row)
            }
        }
        let start = inset + (compactChrome ? 23 : 0)
        agentMark.frame = CGRect(x:inset,y:floor((row-15)/2)+3,width:15,height:15)
        let width = min(ceil(name.intrinsicContentSize.width)+4,max(0,right-start-(crown.isHidden ? 4 : 26)))
        name.frame = CGRect(x:start-2,y:floor((row-18)/2)+(compactChrome ? 3 : 0),width:width,height:18)
        crown.frame = CGRect(x:name.frame.maxX+4,y:floor((row-17)/2)+(compactChrome ? 3 : 0),width:17,height:17)
        let cell = max(1,term.motionCellHeight)
        // Temporary titles overlay the terminal. Only persistent chrome consumes PTY rows.
        let reservesRow = !compactChrome || host?.persistentTitles == true || exited
        let reserved:CGFloat = covered || !reservesRow ? 0 : row
        let padding:CGFloat = compactChrome && !reservesRow ? 20 : 6
        let height = max(cell,floor((h-reserved-padding)/cell)*cell)
        let y = covered ? 0 : reserved + max(0,floor((h-reserved-height)/2))
        let viewport = CGRect(x:inset,y:y,width:max(20,w-2*inset),height:height)
        if term.frame != viewport {
            term.frame = viewport
            sendSize()
#if PRISM_OPTICS
            if isBarLab {host?.root.scheduleBar()}
#endif
        }
        if waitingForHistory {
            let width = min(170,max(40,w-12))
            resumeHint.isHidden = h<115
            resumeHint.frame = CGRect(x:6,y:h/2-22,width:w-12,height:20)
            resumeButton.frame = CGRect(x:(w-width)/2,y:h/2+(h<115 ? -10 : 4),width:width,height:32)
        }
    }
    func highlight(_ selected: Bool, target: Bool = false) {
        guard let paint = host?.paint else { return }
        if isPrism {
            refreshDim(inactive:!selected && !target)
            dropShade.isHidden = !target
            name.textColor = selected ? paint.text : paint.secondary
            crown.contentTintColor = name.textColor
            return
        }
        marker.layer?.backgroundColor = (failed ? NSColor.systemOrange : selected ? tint : paint.secondary).cgColor
        layer?.borderWidth = target ? 2 : 1
        layer?.borderColor = (target ? tint : selected ? tint.withAlphaComponent(0.54) : paint.line).cgColor
        name.textColor = selected ? paint.text : paint.secondary
    }

    override func layout() {
        super.layout()
        // The design split borrows only the terminal view, never its PTY.
        guard term.superview === self else { return }
        // A preview that has never been opened has a zero-size container.
        // Keep its initial terminal grid until there is actual space for it.
        let w = bounds.width
        guard w >= 60, bounds.height >= 64 else { return }
        if worker {
            if isPrism {dropShade.frame = bounds}
            let cell = max(1, term.motionCellHeight)
            let inset = compactChrome ? PrismChrome.inset(for:w) : 12
            let padding: CGFloat = compactChrome && host?.persistentTitles == false ? 20 : 8
            let height = max(cell, floor((bounds.height - padding) / cell) * cell)
            let rect = CGRect(x:inset, y:floor((bounds.height-height)/2),width:w-(compactChrome ? 2*inset : 19),height:height)
            if term.frame != rect { term.frame = rect; sendSize() }
            return
        }
        if isPrism { layoutPrism(); return }
        backdrop.frame = bounds
        header.frame = CGRect(x: 0, y: 0, width: w, height: 36)
        grip.frame = CGRect(x: 3, y: 1, width: 26, height: 34)
        marker.frame = CGRect(x: 33, y: 15, width: 6, height: 6)
        var right = w - 5
        for (i, tool) in tools.enumerated() {
            tool.isHidden = right < 148 && i > 0 && i != tools.count - 1
            if !tool.isHidden {
                right -= 29
                tool.frame = CGRect(x: right, y: 4, width: 28, height: 28)
            }
        }
        name.frame = CGRect(x: 48, y: 9, width: max(1, right - 50), height: 19)
        let height = max(16, bounds.height - 48)
        let cell = max(1, term.motionCellHeight)
        let spare = height.truncatingRemainder(dividingBy: cell)
        if waitingForHistory {
            let width = min(170,max(40,w-12))
            let short = bounds.height < 130
            let middle = 36+(bounds.height-36)/2
            resumeButton.frame = NSRect(x:(w-width)/2,y:middle-(short ? 16 : 5),width:width,height:32)
            resumeHint.isHidden = short
            resumeHint.frame = NSRect(x:6,y:middle-28,width:w-12,height:21)
        }
        let viewport = CGRect(x: 12, y: 42 + floor(spare/2), width: max(20, w - 19), height: height - spare)
        if term.frame != viewport { term.frame = viewport; sendSize() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        term.takeMouseFocus()
        if event.clickCount == 2 && !worker { host?.modify { $0.expand(self.id) } }
    }
    override func menu(for event: NSEvent) -> NSMenu? { host?.sessionMenu(id) }
    override var mouseDownCanMoveWindow: Bool { false }

    private var size: TerminalSize {
        let grid = term.terminalDimensions
        let pixels = term.convertToBacking(term.bounds).size
        return TerminalSize(rows: grid.rows, columns: grid.cols, width: Int(pixels.width), height: Int(pixels.height))
    }
    @objc func resumeImported() {
        guard let host,let project = host.workspace.owner(id),let session = host.workspace.session(id),
              let ref = session.history else { return }
        do { try HistoryStore(host.runtime.environment).check(session,cwd:folder.path,preparing:false) }
        catch { host.info(error.localizedDescription);return }
        if let issue = HistoryStore.folderIssue(folder.path) {
            guard issue == .permission, host.window.attachedSheet == nil else {
                host.info(L("Исходная папка проекта недоступна.\n\(folder.path)\nБеседа сохранена.", "The original project folder is unavailable.\n\(folder.path)\nThe conversation has been saved."))
                return
            }
            let chooser = NSOpenPanel()
            chooser.canChooseFiles = false
            chooser.canChooseDirectories = true
            chooser.canCreateDirectories = false
            chooser.directoryURL = folder.deletingLastPathComponent()
            chooser.message = L("Выбери исходную папку «\(folder.lastPathComponent)», чтобы открыть эту беседу.", "Select the original folder “\(folder.lastPathComponent)” to open this conversation.")
            chooser.prompt = L("Открыть", "Open")
            chooser.beginSheetModal(for:host.window) { [weak self,weak host] result in
                guard result == .OK,let self,let host,host.windows[self.id] === self,let url = chooser.url else { return }
                guard url.resolvingSymlinksInPath().standardizedFileURL.path == self.folder.resolvingSymlinksInPath().standardizedFileURL.path,
                      HistoryStore.folderIssue(self.folder.path) == nil else {
                    host.info(L("Не удалось подтвердить доступ к исходной папке.\n\(self.folder.path)", "Couldn’t verify access to the original folder.\n\(self.folder.path)"))
                    return
                }
                self.resumeImported()
            }
            return
        }
        if ref.wasLeader && session.kind != .codex && project.team?.leader != id {
            host.teamSettings(project.id,prefer:id)
        } else { start(explicit:true) }
    }
    func start(picker: Bool = false, explicit:Bool = false, attachOnly:Bool = false) {
        guard !opening, channel == nil, let host, !host.changingRoles.contains(id), let session = host.workspace.session(id) else { return }
        if session.history != nil && !explicit && !SessionSocket(id:id).exists { configure();return }
        started = true
        failed = false
        lostConnection = false
        reportedCodexMarker = nil
        footer = AgentFooter()
        shellPid = 0
        do {
            let initial = size
            if let remote {
                guard let project = host.workspace.owner(id), project.remote?.host == remote.host else { throw SSHIssue() }
                let epoch = UUID()
                generation = epoch
                opening = true
                configure()
                Task { @MainActor [weak self] in
                    do {
                        let (stream, restored) = try await Task.detached(priority:.userInitiated) {
                            if let station = project.station {
                                guard project.validStation, !picker else { throw SSHIssue(L("Неверная привязка оркестратора.", "Invalid orchestrator assignment.")) }
                                return (try station.attach(initial),true)
                            }
                            if attachOnly {
                                let (reply,stream) = try RemoteSSH(remote).call("attach",["id":session.id.uuidString],initial:Data([0x41]+initial.bytes))
                                guard reply["attached"] as? Bool == true else {throw SSHIssue(L("Прежняя сессия недоступна.", "The previous session is unavailable."))}
                                return (stream,true)
                            }
                            return try RemoteSSH(remote).open(project,session,size:initial,picker:picker)
                        }.value
                        guard let self, self.generation == epoch else { try? stream.close(); return }
                        self.opening = false
                        self.connect(stream, restored:restored, initial:initial)
                        self.sendSize()
                        self.host?.feeds[project.id]?.reconnect()
                    } catch {
                        guard let self, self.generation == epoch else { return }
                        self.opening = false
                        self.failed = true
                        self.lostConnection = true
                        self.term.feed(text:"\r\n\(error.localizedDescription)\r\n")
                    }
                    self?.configure()
                }
                return
            }
            let (stream, restored) = try SessionSocket(id: id).openChannel(size: initial) {
                guard !attachOnly else { throw SessionSocket.Issue.unavailable }
                if let ref = session.history {
                    guard explicit, !picker else { throw ProjectCreation.Issue(L("Открой историю через «Продолжить».", "Open History using “Resume”.")) }
                    guard !ref.wasLeader || session.kind == .codex || host.workspace.owner(id)?.team?.leader == id else {
                        throw ProjectCreation.Issue(L("Для оркестратора нужно выбрать команду.", "Select a team for the orchestrator."))
                    }
                    try HistoryStore(host.runtime.environment).check(session,cwd:folder.path,preparing:true)
                }
                if host.isExample(folder) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                guard FileManager.default.isReadableFile(atPath: folder.path),
                      FileManager.default.isExecutableFile(atPath: folder.path),
                      (try folder.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else {
                    throw CocoaError(.fileReadNoPermission)
                }
                guard let project = host.workspace.owner(id) else { throw CocoaError(.fileNoSuchFile) }
                let launch = try host.runtime.launch(session, project: project, helper: Host.teamHelper, picker: picker)
                var env = host.runtime.environment
                if kind != .daimon { host.art.configure(project, &env) }
                env["NEKYIA_DAIMON_TITLE"] = kind == .daimon ? "1" : nil
                env["NEKYIA_AGENT_GUIDE"] = isPrism && kind.supportsTeam && !host.testing ? AgentGuide.read() : nil
                if kind.supportsTeam {
                    if isPrism, let helper = Host.teamHelper {
                        env["NEKYIA_PROJECT_HOST"] = helper.path
                        env["NEKYIA_STATE"] = host.runtime.reports(project.id).path
                        let coordinateOnly = project.team?.leader == session.id && project.team?.mode == .coordinate
                        env["NEKYIA_NOTE_ACCESS"] = AgentAccess.current == .ask || coordinateOnly ? "read" : "write"
                        env["NEKYIA_ROOT"] = project.path
                        env["NEKYIA_ACTOR"] = session.id.uuidString.lowercased()
                    }
                    for name in ["NO_COLOR","CODEX_CI","CLICOLOR_FORCE","FORCE_COLOR"] { env[name] = nil }
                }
                env["NEKYIA_SOLO_AGENT"] = kind.supportsTeam && !kind.supportsStandby && project.teamLeaderID != id ? kind.rawValue : nil
                if host.testing && kind == .zsh { env["HOME"] = folder.path }
                if isPrism && host.isExample(folder) && kind == .zsh {
                    let number = session.title.split(separator:" ").last.flatMap { Int($0) } ?? 1
                    env["PROMPT"] = "%F{244}" + String(format:"%02d",number) + "%f  %B›%b "
                    env["HISTFILE"] = "/dev/null"
                }
                var args = host.testing && specimen != nil ? ["-fic", "exec /bin/cat"] : launch.arguments
                if host.testing, kind == .opencode { args.append("--standalone") }
                let process = Process()
                process.arguments = [launch.executable] + args
                process.environment = env
                process.currentDirectoryURL = folder
                return process
            }
            connect(stream,restored:restored,initial:initial)
        } catch {
            failed = true
            if session.history != nil { started = false;host.info(error.localizedDescription) }
            term.feed(text: "\r\n\(folder.lastPathComponent) · \(error.localizedDescription)\r\n")
        }
        configure()
    }

    // A worker is already running. A missing socket must never start a
    // replacement, pick a history entry, or launch another copy of the task.
    var stationJob:(StationLink,String)?
    func attachWorker() {
        guard worker, !opening, channel == nil else { return }
        if remote != nil && host?.wakeRecovery.sleeping == true { return }
        started = true
        failed = false
        opening = true
        let epoch = UUID()
        generation = epoch
        let initial = size, remote = remote, id = id, stationJob = stationJob
        Task { @MainActor [weak self] in
            do {
                let stream = try await Task.detached(priority:.userInitiated) {
                    if let (link,job) = stationJob { return try link.attach(initial,worker:job) }
                    if let remote {
                        let (reply, stream) = try RemoteSSH(remote).call("attach",["id":id.uuidString],
                            initial:Data([0x41] + initial.bytes))
                        guard reply["attached"] as? Bool == true else { throw SSHIssue() }
                        return stream
                    }
                    return try SessionSocket(id:id).attach(size:initial)
                }.value
                guard let self, self.generation == epoch else { try? stream.close(); return }
                self.opening = false
                self.connect(stream,restored:true,initial:initial)
                self.sendSize()
            } catch {
                guard let self, self.generation == epoch else { return }
                self.opening = false
                self.failed = true
                self.term.feed(text:L("\r\nТерминал недоступен. Нажми ↻ для подключения.\r\n", "\r\nTerminal unavailable. Click ↻ to connect.\r\n"))
                self.superview?.needsLayout = true
            }
        }
    }

    private func connect(_ stream: FileHandle, restored: Bool, initial: TerminalSize) {
        guard let host else { return }
        reconnected = restored
        lostConnection = false
        if observesActivity { setActivity(.idle) }
#if PRISM_OPTICS
        if isBarLab {host.root.scheduleBar()}
#endif
        var prelude = ""
        if !restored {
            prelude = "\u{1b}c"
            if isPrism && host.isExample(folder) && kind == .zsh, let session = host.workspace.session(id) {
                prelude += Prism.greeting(session.title)
            }
            if let specimen { prelude += specimen.art(columns: initial.columns, rows: initial.rows, accent: host.style.accent) }
        }
        let pipe = SessionChannel(stream)
#if ICHOR
        mirror?.stop(detaching: true)
        mirror = nil
        if isPrism, !host.rendererRecovery, !isCanvasLab,
           let display = IchorMirror(term, history: host.options.scrollback) {
            mirror = display
            display.applyInk(host.paint)
            pipe.display = display.mailbox
            display.setEnabled(host.usesIchor)
            if !prelude.isEmpty {
                display.mailbox.submit(Array(prelude.utf8)[...])
                prelude = ""
            }
        }
        // A new Metal surface starts a render thread. A hidden fallback
        // continues parsing and starts its renderer when the pane returns.
        if mirror?.active != true { term.startSwiftTermMetal(on: .visible) }
#else
        if !term.isUsingMetalRenderer { try? term.setUseMetal(true) }
#endif
        if !prelude.isEmpty { term.feed(text: prelude) }
        lastSize = initial
        mobileInput = nil
        channel = pipe
        gate = RedrawGate()
        pipe.watching = watching || observesActivity
        pipe.start(feed: term.feedSender, redraw: { [weak self, weak pipe, gate] in
            gate.submit { [weak self, weak pipe] sample in
                guard let self, let pipe, self.channel === pipe else { return }
                if sample { self.readActivity() }
                if self.watching { self.host?.refreshPreview(self.id) }
            }
        }, pid: { [weak self, weak pipe] pid in
            guard let self, let pipe, self.channel === pipe else { return }
            self.shellPid = pid
        }, ended: { [weak self, weak pipe] code in
            guard let self, let pipe, self.channel === pipe else { return }
            self.mobileInput = nil
            self.channel = nil
#if ICHOR
            self.mirror?.stop(detaching: true)
            self.mirror = nil
#endif
            self.lostConnection = code == nil
            self.failed = code != 0
            if self.worker { self.superview?.needsLayout = true }
            if code == nil {
                self.term.feed(text: L("\r\nСвязь с терминалом прервалась. Нажми ↻ для подключения.\r\n", "\r\nTerminal disconnected. Click ↻ to reconnect.\r\n"))
            }
            self.configure()
            self.host?.refreshPreview(self.id)
        })
    }

    // A normal exit (including a nonzero exit code) is final. A dropped
    // transport can only reattach to the original session, never launch one.
    func recoverAfterWake() -> Bool {
        guard remote != nil, !available else { return true }
        if opening { return false }
        guard lostConnection else { return true }
        if worker { attachWorker() }
        else { start(attachOnly:true) }
        return false
    }

    func disconnect() {
#if ICHOR
        mirror?.stop(detaching: true)
        mirror = nil
#endif
        lostConnection = remote != nil && started
        // A worker hidden by zoom may not become visible until long after
        // the wake retries. Its next visible layout must attach it once.
        if worker && remote != nil { started = false }
        generation = UUID()
        opening = false
        mobileInput = nil
        channel?.detach()
        channel = nil
        configure()
    }
    func detach() {
#if ICHOR
        mirror?.stop(detaching: true)
        mirror = nil
        term.cancelSwiftTermStart()
#endif
        settle?.cancel()
        settle = nil
        generation = UUID()
        opening = false
        watching = false
        footer = AgentFooter()
        mobileInput = nil
        channel?.detach()
        channel = nil
        term.terminalDelegate = nil
        try? term.setUseMetal(false)
        removeFromSuperview()
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if mobileInput?.observe(data) == false { mobileInput = nil }
        channel?.send(data)
    }
    func handlesClick(_ link: String) -> Bool {
        WebAddress.parse(link) != nil || (remote != nil && RemoteSSH.imagePath(link) != nil)
    }
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        if request.link.hasPrefix(SkillProposal.prefix) {
            guard isPrism, let host, let project = host.art.owner(self),
                  let url = SkillProposal.github(request.link) else {return}
            host.reviewSkill(url,project:project.id)
            return
        }
        if let target = ArtLink.target(request.link) {
            host?.art.open(from:self, id:target)
            return
        }
        if let remote, let host, worker || host.current.displayed.contains(id),
           let image = RemoteSSH.imagePath(request.link) {
            host.download(image,from:remote)
            return
        }
        if let url = WebAddress.parse(request.link, fromField: !request.isExplicit),
           request.isAllowedByDefaultPolicy(url.absoluteString), let host, worker || host.current.displayed.contains(id) {
            host.openTerminalLink(url, remote:remote) { request.openDefault($0.absoluteString) }
        } else if remote == nil || WebAddress.parse(request.link,fromField:false) != nil {
            request.openDefault()
        }
    }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        if let string = String(data: content, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(string, forType: .string)
        }
    }
    func clipboardRead(source: TerminalView) -> Data? { NSPasteboard.general.string(forType: .string)?.data(using: .utf8) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { sendSize() }
    func sendSize() {
#if ICHOR
        mirror?.fit()
#endif
        guard let channel else { return }
        let next = size
        guard lastSize != next else { return }
        lastSize = next
        channel.resize(next)
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sendSize()
    }
    func setTerminalTitle(source: TerminalView, title: String) {
        if !worker, remote == nil, kind == .daimon { host?.rememberDaimon(title, id: id) }
        if !worker, remote?.isStation != true, kind == .codex, let marker = CodexHistory.marker(title), reportedCodexMarker != marker {
            reportedCodexMarker = marker
            host?.rememberCodex(marker, id: id)
        }
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}

extension SessionView {
    func restoreHighlight() { highlight(host?.current.focus == id) }
    func chooseFiles(_ suggested: [URL] = []) {
        guard let host, available, host.window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("Прикрепить", "Attach")
        if let first = suggested.first {
            panel.directoryURL = first.deletingLastPathComponent()
            panel.message = L("macOS не дала доступ к файлу. Выбери его здесь, чтобы разрешить чтение.", "macOS denied file access. Select the file here to allow reading.")
        }
        panel.beginSheetModal(for:host.window) { [weak self] result in
            guard let self, result == .OK, self.available else { return }
            do { try self.attach(panel.urls) }
            catch { self.attachmentIssue(error) }
        }
    }
    func attachmentIssue(_ error: Error, files: [URL] = []) {
        if !files.isEmpty, (error as? CocoaError)?.code == .fileReadNoPermission {
            chooseFiles(files)
        } else if (error as? CocoaError)?.code == .fileReadTooLarge {
            host?.info(L("Для вложений больше 256 МБ передай путь к файлу из папки проекта.", "For attachments over 256 MB, share the file path from the project folder."))
        } else { host?.info(L("Не удалось прикрепить файл. ", "Couldn’t attach file. ") + error.localizedDescription) }
    }
    func attach(_ urls: [URL]) throws {
        if kind == .zsh && remote == nil {
            guard urls.allSatisfy({ $0.isFileURL && $0.path.rangeOfCharacter(from:.controlCharacters) == nil }) else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            window?.makeFirstResponder(term)
            term.pasteTerminalString(urls.map(AttachmentBatch.shellPath).joined(separator:" "))
            return
        }
        receive(try AttachmentBatch(files:urls))
    }
    func receive(_ batch: AttachmentBatch) {
        guard let channel, let host, let home = host.runtime.environment["HOME"] else { return }
        let remote = self.remote
        let directory = AttachmentBatch.directory(home:home,id:id)
        window?.makeFirstResponder(term)
        Task { @MainActor [weak self,weak channel] in
            do {
                let urls = try await Task.detached(priority:.userInitiated) {
                    let local = try batch.store(in:directory)
                    guard let remote else { return local }
                    defer { if let first = local.first { try? FileManager.default.removeItem(at:first.deletingLastPathComponent()) } }
                    if remote.isStation { return try local.map { try StationLink.upload($0,target:remote.host) } }
                    let ssh = try RemoteSSH(remote)
                    return try local.map { try ssh.upload($0) }
                }.value
                guard let self, let channel, self.channel === channel else { return }
                for (i,url) in urls.enumerated() {
                    if i > 0 { self.term.send(txt:" ") }
                    self.term.pasteTerminalString(self.kind == .zsh ? AttachmentBatch.shellPath(url) : url.path)
                }
            } catch { self?.attachmentIssue(error) }
        }
    }
}

@MainActor
extension SessionView {
    // A hidden pane may have one coalesced burst queued. Parse it on its
    // existing path without showing the surface, scrolling or resizing it.
    private func mobileChannel() -> SessionChannel? {
        guard let channel, started, !failed, !opening, !lostConnection, !waitingForHistory,
              shellPid > 1, !worker, let host, host.windows[id] === self,
              !host.changingRoles.contains(id), let project = host.workspace.owner(id),
              project.remote?.host == remote?.host, project.url.path == folder.path,
              project.sessions.first(where: { $0.id == id })?.kind == kind else { return nil }
#if ICHOR
        channel.display?.drain()
#endif
        return self.channel === channel ? channel : nil
    }

    func mobileRows() -> [String] {
        guard mobileChannel() != nil else { return [] }
#if ICHOR
        if let native = term.native {
            // IchorView exposes live rows as plain text, without SGR attributes.
            return native.liveRows.suffix(MobileTerminal.maxRows).map(MobileTerminal.line)
        }
#endif
        guard let screen = term.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else { return [] }
        return screen.rows.suffix(MobileTerminal.maxRows).map(MobileTerminal.line)
    }

    private func mobileWriter() -> SessionChannel? {
        guard kind != .zsh, let pipe = mobileChannel(), !term.hasMarkedText(),
              MobileTerminal.ready(term.activeFooter, kind: kind, activity: activity),
              pipe.mobileReady else { return nil }
        return pipe
    }

    var mobileCanWrite: Bool {
        guard let pipe = channel, kind != .zsh else { return false }
        if mobileInput == nil { mobileInput = MobileInput() }
        return mobileInput?.offer(mobileWriter() === pipe) == true
    }

    func mobileStopWriting() { mobileInput = nil }

    func mobileSend(_ text: String) -> Bool {
        guard let bytes = MobileTerminal.input(text), let pipe = channel, let input = mobileInput,
              mobileWriter() === pipe, mobileInput === input, input.consume() else { return false }
        input.submitted()
        pipe.send(bytes[...])
        return true
    }
}
