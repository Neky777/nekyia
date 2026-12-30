import AppKit

/// Match the bridge's profile identity and admission rules. The model that
/// answered may differ from the one requested when reserving the slot.
struct TeamCapacity {
    let busy, free: Int
    private var byProfile = [String:Int]()

    private static func key(_ kind:AgentKind, _ options:ModelChoice) -> String {
        kind.rawValue + (options.model.map { ":" + $0 } ?? "") + (options.effort.map { "#" + $0 } ?? "")
    }

    init(_ roster:TeamRoster, reports:[TeamReport]) {
        let running = reports.filter(\.running)
        busy = running.count
        free = max(0,roster.limit - busy)
        for job in running {
            let key = job.slot ?? Self.key(job.profile,ModelChoice(model:job.requestedModel,effort:job.effort))
            byProfile[key,default:0] += 1
        }
    }

    func load(_ slot:TeamSlot) -> (busy:Int, free:Int) {
        let used = byProfile[Self.key(slot.kind,slot.options)] ?? 0
        return (used,min(free,max(0,slot.quantity-used)))
    }
}

@MainActor
private final class TeamSummaryLink: NSButton {
    private var hovered = false
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = PrismChrome.radius
        layer?.cornerCurve = .continuous
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateInk() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateInk() }
    override var isHighlighted: Bool { didSet { updateInk() } }
    private func updateInk() {
        let fill = isHighlighted ? PrismChrome.pressed : hovered ? PrismChrome.hover : .clear
        PrismMotion.fill(self,fill)
    }
}

/// An inspector for the selected project. Selecting a worker always reveals
/// its live terminal in the existing layout.
@MainActor
final class TeamSummary: Surface {
    private weak var host: Host?
    let projectID: UUID
    private let list = Scroller()
    private var actions = [() -> Void]()

    init(_ host: Host, project: Project) {
        self.host = host
        projectID = project.id
        super.init()
        frame.size = NSSize(width:400,height:280)
        layer?.backgroundColor = NSColor.black.cgColor
        add(list)
        reload()
    }
    required init?(coder:NSCoder) { fatalError() }

    func reload() {
        guard let host, let project = host.workspace.project(projectID),
              let team = project.team, let lead = host.workspace.session(team.leader) else {return}
        let feed = host.feeds[projectID]
        let state = feed?.availability ?? ReportAvailability(phase:.disconnected)
        let reports = state.phase == .current ? (feed?.jobs ?? []) : []
        let jobs = reports.filter(\.live).sorted { $0.taskRank < $1.taskRank }
        let capacity = state.phase == .current ? TeamCapacity(team.roster,reports:jobs) : nil
        let paint = host.paint
        let ink = usesPrismSettings ? PrismChrome.text : paint.text
        let secondary = usesPrismSettings ? PrismChrome.secondary : SettingsInk.secondary
        let quietInk = usesPrismSettings ? PrismChrome.muted : SettingsInk.secondary
        let ruleInk = usesPrismSettings ? PrismChrome.hair : SettingsInk.line
        let previous = list.contentView.bounds.origin
        let body = list.document
        body.clear()
        actions.removeAll()
        var y:CGFloat = 10
        func text(_ title:String, _ size:CGFloat = 12, weight:NSFont.Weight = .medium,
                  dim:Bool = true, trailing:String? = nil) {
            let line = caption(title,size,weight, dim ? secondary : ink)
            line.frame = NSRect(x:18,y:y+5,width:360,height:21)
            line.toolTip = title
            body.add(line)
            if let trailing {
                let value = caption(trailing,12,.regular,quietInk)
                value.alignment = .right
                let width = ceil(value.intrinsicContentSize.width) + 4
                value.frame = NSRect(x:378-width,y:y+5,width:width,height:21)
                line.frame.size.width -= width + 10
                if !dim { line.lineBreakMode = .byTruncatingMiddle }
                value.toolTip = L("По загруженным заданиям с учётом общего лимита. После ответа место свободно.",
                                  "Based on loaded tasks and the shared limit. A reply frees the slot.")
                body.add(value)
            }
            y += 27
        }
        func link(_ title:String, _ symbol:String, _ action:@escaping ()->Void) {
            let button = TeamSummaryLink(frame: NSRect(x:18,y:y,width:364,height:32))
            button.title = "   " + title
            button.tag = actions.count
            actions.append(action)
            button.isBordered = false
            button.image = glyph(symbol,size:16)
            button.imageScaling = .scaleNone
            button.contentTintColor = ink
            button.alignment = .left
            button.font = Prism.font(13,.medium)
            button.lineBreakMode = .byTruncatingTail
            button.imagePosition = .imageLeading
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.target = self
            button.action = #selector(choose(_:))
            body.add(button)
            y += 32
        }
        func rule() {
            let separator = Surface()
            separator.frame = NSRect(x:18,y:y+9,width:364,height:1)
            separator.layer?.backgroundColor = ruleInk.cgColor
            body.add(separator)
            y += 19
        }
        let id = projectID
        text(project.title,15,weight:.semibold,dim:false)
        let name = lead.displayName == lead.kind.title ? lead.kind.title : "\(lead.displayName) · \(lead.kind.title)"
        link(team.roster.lead.label(name),"crown.fill") { [weak host] in
            host?.navigate(to:.session(team.leader))
        }
        text(team.mode == .develop ? L("Может писать код", "Can Edit Code") : L("Только управление", "Coordinate Only"))
        rule()
        link(L("Рой…", "Swarm…"),"sparkles") { [weak host] in host?.openSwarm(id) }
        let blocked = reports.filter(\.needsHelp)
        let target = jobs.first(where: \.needsHelp)?.id ?? blocked.first?.id
        let tasks = L("Задания и отчёты", "Tasks & Reports")
        let attention = blocked.isEmpty ? "" : L("  ·  Требуют внимания \(blocked.count)", "  ·  Needs attention \(blocked.count)")
        link(tasks + attention,"list.bullet") { [weak host] in
            host?.teamSettings(id)
            host?.teamPanel?.showReports(job:target)
        }
        for job in jobs {
            if job.workerID != nil {
                link(job.taskLabel,"terminal") { [weak host] in host?.navigate(to:.worker(id,job.id)) }
            } else {
                link(job.taskLabel,"list.bullet") { [weak host] in
                    host?.teamSettings(id)
                    host?.teamPanel?.showReports(job:job.id)
                }
            }
        }
        rule()
        func usage(_ busy:Int, _ free:Int) -> String {
            L("Занято \(busy)  ·  Свободно \(free)", "Busy \(busy)  ·  Free \(free)")
        }
        let limit = team.roster.limit
        text(L("Исполнители  ·  мест \(limit)", "Workers  ·  Capacity \(limit)"),
             trailing:capacity.map { usage($0.busy,$0.free) })
        for slot in team.roster.slots {
            let load = capacity?.load(slot)
            text("\(slot.quantity) × " + slot.options.label(slot.kind.title),13,dim:false,
                 trailing:load.map { usage($0.busy,$0.free) })
        }
        if let notice = state.notice(remote:project.remote != nil) {
            rule()
            text(notice)
            if state.phase == .disconnected {
                link(project.remote == nil ? L("Повторить","Retry") : L("Подключиться","Reconnect"),
                     "arrow.clockwise") { [weak host] in host?.connectReports(id) }
            }
        }
        rule()
        link(L("Состав и права", "Roster & Permissions"),"slider.horizontal.3") { [weak host] in host?.teamSettings(id) }
        link(L("План и инструменты", "Plan & Tools"),"list.bullet.clipboard") { [weak host] in
            host?.teamSettings(id)
            host?.teamPanel?.showPlan()
        }
        let height = min(438,y + 12)
        frame.size.height = height
        list.frame = bounds
        body.frame = NSRect(x:0,y:0,width:400,height:y+12)
        list.contentView.scroll(to:previous)
        if let popup = host.teamPopover, popup.contentViewController?.view === self {
            popup.contentSize = frame.size
        }
    }
    @objc private func choose(_ button:NSButton) {
        guard actions.indices.contains(button.tag) else { return }
        let action = actions[button.tag]
        host?.teamPopover?.close()
        action()
    }
}

extension Host {
    func showTeamSummary(_ project:Project, at sender:NSView) {
        if let popup = teamPopover, popup.isShown { popup.close(); return }
        let view = TeamSummary(self,project:project)
        let vc = NSViewController()
        vc.view = view
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named:.darkAqua)
        popover.contentViewController = vc
        popover.contentSize = view.frame.size
        teamPopover = popover
        popover.show(relativeTo:sender.bounds,of:sender,preferredEdge:.minY)
    }
}
