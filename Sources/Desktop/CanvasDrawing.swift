import AppKit

private func gray(_ value:CGFloat) -> NSColor { NSColor(white:value,alpha:1) }

final class CanvasBar: Surface {
    private let brand = caption("NEKYIA",14,.semibold,.white)
    private let mark = NSImageView()
    private let scale = caption("70%",12,.medium,gray(0.86))
    private let title = caption("",13,.medium,.white)
    private let hint = caption("",11.5,.regular,gray(0.57))
    private var controls = [Tool]()
    private var desk = true
    private var artButton: Tool?
    private(set) var graphButton: Tool?
    let base = PrismBarBase()
    private let trail = PrismTrail()
    var extraTools:[Tool] {
        guard controls.count >= 8 else {return []}
        return [graphButton,artButton,webButton,controls[7],controls[3]].compactMap {$0}.filter {lab?.host.examples != true || $0 !== graphButton}
    }
    private var webButton: Tool?
    private weak var lab: CanvasLab?
    func refreshFonts() {
        title.font = Prism.font(13.5,.semibold)
        hint.font = Prism.font(11.5)
        refreshTypeface(in:trail)
        needsLayout = true
    }
    func install(_ lab:CanvasLab) {
        mark.image = NSImage(named:"Syzygy")
        mark.imageScaling = .scaleProportionallyUpOrDown
        brand.attributedStringValue = NSAttributedString(string:"NEKYIA",attributes:[
            .font:NSFont.systemFont(ofSize:14.5,weight:.semibold),.kern:2.25,.foregroundColor:NSColor.white])
        scale.alignment = .center
        hint.alignment = .center
        let tint = gray(0.78)
        let out = Tool("plus",L("Отдалить   ⌘−", "Zoom out   ⌘−"),tint) { [weak lab] in lab?.step(inward:false) }
        let minus = NSImage(size:CGSize(width:17,height:17),flipped:false) { _ in
            NSColor.black.setFill()
            NSRect(x:2,y:8,width:13,height:1.5).fill()
            return true
        }
        minus.isTemplate = true
        out.image = minus
        controls = [out,
            Tool("plus",L("Приблизить   ⌘+", "Zoom in   ⌘+"),tint) { [weak lab] in lab?.step(inward:true) },
            Tool("square.grid.2x2",isCanvasLab ? L("Вместить весь стол   ⌘0", "Fit desk   ⌘0") : L("Все столы   ⌘0", "All desks   ⌘0"),tint) { [weak lab] in lab?.fit() },
            Tool("pin",L("Выбрать терминалы для стола", "Choose terminals for this desk"),tint) { [weak self,weak lab] in
                if let self { lab?.pinMenu().popUp(positioning:nil,at:CGPoint(x:0,y:32),in:self.controls[3].isHidden ? self.trail.actions : self.controls[3]) }
            },
            Tool("gearshape",L("Настройки   ⌘,", "Settings   ⌘,"),tint) { [weak lab] in lab?.preferences() },
            Tool(isCanvasLab ? "rectangle.3.group" : "sidebar.left",isCanvasLab ? L("Мой стол   ⌘2", "My Desk   ⌘2") : L("Боковая панель   ⌘B", "Sidebar   ⌘B"),tint) { [weak lab] in
                if isCanvasLab {lab?.show(.personal)} else {lab?.host.toggleSidebar()}
            },
            Tool("chevron.down",isCanvasLab ? L("Показать проекты", "Show projects") : L("Управление столами", "Manage desks"),tint) { [weak self,weak lab] in
#if PRISM_OPTICS
                if isOpticsLab { lab?.host.showOptics(.desks); return }
#endif
                if let self { lab?.projectsMenu().popUp(positioning:nil,at:CGPoint(x:-102,y:32),in:self.controls[6]) }
            },
            Tool(isCanvasLab ? "rectangle.stack.person.crop" : "person.3",L("Команда и исполнители   ⌥", "Team and workers   ⌥"),tint) { [weak self,weak lab] in
                guard let self, let lab else {return}
                if lab.deskMode, lab.focusedProjectID != nil, !lab.host.examples {
                    lab.host.openCurrentTeam()
                } else {
                    let anchor = self.controls[7].isHidden ? self.trail.actions : self.controls[7]
                    lab.workerMenu().popUp(positioning:nil,at:CGPoint(x:0,y:32),in:anchor)
                }
            }]
        if !isCanvasLab {
            controls[4] = Tool("plus",L("Добавить файл, Git Diff, браузер или агента", "Add files, Git Diff, a browser or an agent"),tint) { [weak self,weak lab] in
#if PRISM_OPTICS
                if isOpticsLab { lab?.host.showOptics(.tools); return }
#endif
                if let self {lab?.addMenu().popUp(positioning:nil,at:CGPoint(x:0,y:32),in:self.controls[4])}
            }
        }
        self.lab = lab
        if lab.deskMode {
            let web = Tool("safari",L("Браузер   ⌥⌘B", "Browser   ⌥⌘B"),tint) { [weak lab] in lab?.host.toggleBrowser() }
            webButton = web
            controls[6].image = glyph("chevron.down",size:10)
            controls[7].toolTip = L("Команда","Team")
            controls[7].setAccessibilityLabel(controls[7].toolTip)
            add(base,trail,web,trail.actions)
            let graph = lab.host.root.makeGraphButton(lab.host)
            graph.styleToolbar()
            graph.isHidden = lab.host.examples
            graphButton = graph
            addSubview(graph)
            PrismChrome.brand(brand)
            refreshFonts()
            controls.forEach { $0.styleToolbar(primary:$0 === controls[4]) }
            web.styleToolbar()
        }
        add(mark,brand,title,hint,scale)
        controls.forEach { addSubview($0) }
        if lab.host.art.available {
            let button = lab.host.art.button(desk:true)
            if lab.deskMode {button.styleToolbar()}
            artButton = button
            addSubview(button)
        }
    }
    func update(_ lab:CanvasLab) {
        let value = "\(Int(((lab.gridID == nil ? lab.space.camera.scale : 1)*100).rounded()))%"
        if scale.stringValue != value { scale.stringValue = value }
        let label = lab.host.name(lab.host.location)
        if title.stringValue != label { title.stringValue = label; needsLayout = true }
        if desk != lab.onDesk { desk = lab.onDesk; needsLayout = true }
        for i in 0...2 { controls[i].isHidden = !desk }
        if lab.deskMode {controls[0].isHidden = true;controls[1].isHidden = true}
        scale.isHidden = !desk || lab.deskMode
        controls[1].isEnabled = lab.gridID == nil
        controls[5].held = isCanvasLab ? desk : false
        controls[5].contentTintColor = lab.host.hasReplies && !lab.host.workspace.sidebar ? .white : gray(0.78)
        if lab.deskMode {
            let id = lab.editingTool ?? lab.activePane ?? lab.activeID
            trail.update(lab.host,id:id,desk:lab)
            if lab.onDesk {
                let strip = lab.host.root.strip
                if strip.superview !== self {addSubview(strip)}
                strip.follow(lab.host,id:id,project:lab.focusedProjectID.flatMap(lab.host.workspace.project))
            }
            webButton?.isEnabled = lab.projectID != nil
            webButton?.held = lab.objects.values.contains { $0.kind == .web && $0.project == lab.projectID }
            if id == lab.editingTool, id != nil {lab.host.root.sidebar.focus(nil)}
            needsLayout = true
        }
        let text:String
        if !desk { text = L("⌘D   Закрепить или убрать со стола", "⌘D   Pin to or remove from desk") }
        else if lab.showLinks {text = L("Оркестраторы и исполнители", "Orchestrators and workers")}
        else if lab.deskMode {text = lab.expandedPane == nil ? "" : L("⌘↩   Вернуть сетку", "⌘↩   Restore grid")}
        else if lab.gridID != nil { text = L("⌘↩   Вернуться на холст", "⌘↩   Back to canvas") }
        else if lab.space.canGroup { text = L("\(lab.space.selection.count) выбрано    ⌘G   Сгруппировать", "\(lab.space.selection.count) selected    ⌘G   Group") }
        else if lab.space.canUngroup { text = L("⌘↩   Войти в группу     ⇧⌘G   Разгруппировать", "⌘↩   Enter group     ⇧⌘G   Ungroup") }
        else { text = isCanvasLab ? L("Выдели окна рамкой и нажми ⌘G", "Drag to select panes and press ⌘G") : "" }
        if hint.stringValue != text { hint.stringValue = text; needsLayout = true }
    }
    override func layout() {
        super.layout()
        guard controls.count == 8 else { return }
        if let lab, lab.deskMode {
            let w = bounds.width
            let rail = lab.host.workspace.sidebar ? PrismChrome.railWidth(w) : 0
            PrismChrome.place(mark,brand,in:self)
            mark.isHidden = rail == 0
            brand.isHidden = true
            let x:CGFloat = rail > 0 ? rail-42 : window?.styleMask.contains(.fullScreen) == true ? 12 : 88
            controls[5].frame = CGRect(x:x,y:11,width:30,height:30)
            let length = min(180,ceil(title.intrinsicContentSize.width)+6)
            title.frame = CGRect(x:rail > 0 ? rail+25 : x+45,y:16,width:length,height:20)
            controls[6].frame = CGRect(x:title.frame.maxX,y:11,width:22,height:30)
            let start = controls[6].frame.maxX+12
            let tools = [(controls[2],CGFloat(36))] + trail.toolbar(
                extraTools,
                add:controls[4], available:w-start-202)
            for other in extraTools {
                other.isHidden = !tools.contains(where:{$0.0 === other})
            }
            var right = w-(isBarLab ? PrismChrome.capCenter-15 : 14)
            for (button,width) in tools.reversed() {
                right -= width
                button.frame = CGRect(x:right+2,y:11,width:width-4,height:30)
            }
            base.place(width:w,rail:rail,separator:right-6)
            if lab.host.root.strip.superview === self {
                right = lab.host.root.strip.place(end:right-17,available:right-start-197)
            }
            let help = ceil(hint.intrinsicContentSize.width)+8
            hint.isHidden = hint.stringValue.isEmpty || right-start-help < 220
            hint.frame = CGRect(x:right-help-12,y:17,width:help,height:18)
            let end=hint.isHidden ? right-8 : hint.frame.minX-12
            trail.place(from:start,to:end)
#if PRISM_OPTICS
            if isBarLab {base.setOpening(after:trail,before:end)}
#endif
            return
        }
        let x:CGFloat = window?.styleMask.contains(.fullScreen) == true ? 16 : 88
        let w = bounds.width
        mark.frame = CGRect(x:x,y:5,width:36,height:36)
        brand.frame = CGRect(x:x+43,y:13,width:90,height:20)
        title.frame = CGRect(x:x+181,y:14,width:min(140,ceil(title.intrinsicContentSize.width)+4),height:20)
        let left = title.frame.maxX+33, right = w-299
        let width = min(376,max(0,right-left))
        hint.isHidden = width < ceil(hint.intrinsicContentSize.width)+10
        hint.frame = CGRect(x:(left+right-width)/2,y:15,width:width,height:18)
        scale.frame = CGRect(x:w-254,y:15,width:51,height:20)
        artButton?.frame = CGRect(x:w-207,y:8,width:31,height:31)
        let origins = [w-285,w-203,w-168,w-85,w-49,x+137,title.frame.maxX,w-121]
        for (button,origin) in zip(controls,origins) {
            button.frame = CGRect(x:origin,y:8,width:31,height:31)
        }
    }
}

// Only this viewport scales. AppKit converts both rendering and pointer
// coordinates through the same bounds, including IME, links and text selection.
private final class CanvasGrid: Surface {
    var board = Board()
    override func draw(_ dirtyRect:NSRect) {
        if !isCanvasLab {
            PrismChrome.drawGrid(board.dividers(bounds.size),in:bounds)
            return
        }
        gray(0.25).setFill()
        for (axis,cut) in board.dividers(bounds.size) {
            switch axis {
            case .column: CGRect(x:cut.midX,y:cut.minY+4,width:1,height:max(1,cut.height-8)).fill()
            case .row: CGRect(x:cut.minX+4,y:cut.midY,width:max(1,cut.width-8),height:1).fill()
            }
        }
    }
}

final class CanvasTileView: Surface {
    private let grid = CanvasGrid()
    func refreshGridAppearance() {
        grid.layer?.backgroundColor = PrismChrome.labelFill.cgColor
        grid.needsDisplay = true
    }
    private let label = caption("",12,.medium,.white)
    private let status = caption("",11,.medium,gray(0.53))
    private let marker = Surface(2.5)
    private let crown = NSImageView()
    private var picked = false
    override init(_ radius:CGFloat = 0) {
        super.init()
        grid.autoresizesSubviews = false
        grid.layer?.masksToBounds = true
        grid.layer?.backgroundColor = PrismChrome.labelFill.cgColor
        marker.layer?.backgroundColor = NSColor.white.cgColor
        status.alignment = .right
        add(grid,label,status,marker,crown)
        setAccessibilityRole(.group)
    }
    required init?(coder:NSCoder) { fatalError() }
    func settle(_ board:Board, from old:[UUID:CGRect], lab:CanvasLab) {
        PrismMotion.rearrange(in:grid,board:board,previous:old) { id in
            lab.host.root.stage.container(id) ?? lab.toolFrames[id] ?? lab.panels[id]
        }
    }
    func place(_ tile:CanvasTile, at rect:CGRect,lab:CanvasLab) {
        let box = CGRect(x:rect.minX-4,y:rect.minY-27,width:rect.width+8,height:rect.height+31)
        if frame != box { frame = box; needsDisplay = true }
        let next = lab.gridID != tile.id && lab.space.selection.contains(tile.id)
        if next != picked { picked = next; needsDisplay = true }
        let ids = tile.board.order
        let name = ids.count == 1 ? lab.title(ids[0]) : (tile.name ?? L("Группа", "Group")) + "   /   \(ids.count)"
        if label.stringValue != name { label.stringValue = name; setAccessibilityLabel(name) }
        label.textColor = gray(picked ? 0.98 : 0.65)
        let selected = (lab.activePane ?? lab.editingTool).map {ids.contains($0)} == true
        marker.isHidden = !selected
        let lead = ids.count == 1 && lab.host.workspace.owner(ids[0])?.leaderID == ids[0]
        if lead { crown.image = glyph("crown",size:12); crown.contentTintColor = .white }
        crown.isHidden = !lead
        crown.frame = CGRect(x:selected ? 19 : 6,y:4,width:16,height:16)
        let place:CGFloat = (selected ? 20 : 5) + (lead ? 20 : 0)
        marker.frame = CGRect(x:6,y:10,width:5,height:5)
        label.frame = CGRect(x:place,y:3,width:max(0,rect.width-place-35),height:19)
        status.frame = CGRect(x:rect.width-27,y:4,width:30,height:18)
        status.stringValue = "···"
        status.isHidden = rect.width < 106
        label.isHidden = rect.width < 85
        let area = CGRect(x:4,y:27,width:rect.width,height:rect.height)
        if grid.frame != area { grid.frame = area }
        if grid.bounds.size != tile.rect.size { grid.bounds = CGRect(origin:.zero,size:tile.rect.size) }
        if grid.board != tile.board { grid.board = tile.board; grid.needsDisplay = true }
        if lab.deskMode && grid.subviews.count > ids.count {
            let visible = Set(ids.compactMap {lab.host.root.stage.container($0) ?? lab.toolFrames[$0] ?? lab.panels[$0]})
            for view in grid.subviews where !visible.contains(view) {view.isHidden = true}
        }
        for (id,frame) in tile.board.frames(tile.rect.size) {
            guard let pane = lab.host.root.stage.container(id) ?? lab.toolFrame(id),
                  !(pane.superview is GraphLeadContainer) else { continue }
            if pane.superview !== grid { grid.addSubview(pane) }
            if pane.isHidden { pane.isHidden = false }
            var target=frame
#if PRISM_OPTICS
            if isBarLab,lab.host.root.barFloats,lab.panels[id] != nil,frame.minY==0 {
                target.origin.y=PrismChrome.height
                target.size.height=max(1,frame.height-PrismChrome.height)
            }
#endif
            if pane.frame != target { pane.frame = target }
        }
    }
    override func draw(_ dirtyRect:NSRect) {
        let p = 1/max(1,window?.backingScaleFactor ?? 1)
        let area = CGRect(x:4,y:27,width:bounds.width-8,height:bounds.height-31)
        gray(0.035).setFill()
        CGRect(x:4,y:0,width:area.width,height:27).fill()
        gray(picked ? 0.70 : 0.23).setFill()
        CGRect(x:4,y:area.minY-p,width:area.width,height:p).fill()
        guard picked else { return }
        for x in [area.minX,area.maxX] {
            for y in [area.minY,area.maxY] {
                CGRect(x:x-2,y:y-2,width:4,height:4).fill()
            }
        }
    }
}

final class CanvasOverlay: Surface {
    var badges = [CanvasBadge]()
    var strokes = [CanvasGuide]()
    var links = [CanvasGuide]()
    var unseen = Set<UUID>()
    var lastIDs = Set<UUID>()
    var box:CGRect? { didSet { needsDisplay = true } }
    var empty = false
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect:NSRect) {
        if empty {
            let message = L("Перетащи терминал из проекта или нажми на булавку.", "Drag a terminal from a project or click the pin.")
            let font = Prism.font(13)
            let width = message.size(withAttributes:[.font:font]).width
            message.draw(at:CGPoint(x:bounds.midX-width/2,y:bounds.midY),
                         withAttributes:[.font:font,.foregroundColor:gray(0.67)])
        }
        drawDetails()
        guard let box else { return }
        NSColor.white.withAlphaComponent(0.08).setFill()
        box.fill()
        gray(0.84).setStroke()
        let path = NSBezierPath(rect:box)
        path.lineWidth = 0.8
        path.stroke()
    }
}
