import AppKit
import WorkspaceKit

// Geometry and optical weights shared by the desk, project and artwork windows.
enum PrismChrome {
    static let height: CGFloat = 52
    static let glassInset = CGSize(width:5,height:4)
    static let capCenter = glassInset.width + height/2 - glassInset.height
    @MainActor static var rail:NSColor { Quartet.current.theme.chrome }
    @MainActor static var bar:NSColor { rail }
    static let line = NSColor(hex:0x29292c)
    static let hair = NSColor(hex:0x272729)
    static let chosen = NSColor(hex:0x242427)
    static let hover = NSColor(hex:0x202023)
    static let control = NSColor(hex:0x131315)
    static let pressed = NSColor(hex:0x242426)
    static let radius:CGFloat = 6
    static let labelHeight:CGFloat = 36
    @MainActor static var labelFill:NSColor { Quartet.current.theme.screen }
    static func inset(for width:CGFloat) -> CGFloat { width < 380 ? 12 : 16 }
    static let text = NSColor(hex:0xf5f5f6)
    static let primary = NSColor(hex:0xc8c8cd)
    static let secondary = NSColor(hex:0xa6a6ab)
    static let muted = NSColor(hex:0x929296)
    static let quiet = secondary
    static func railWidth(_ w:CGFloat) -> CGFloat { min(240,max(202,floor((w-970)*0.38)+202)) }

    @MainActor static func drawGrid(_ cuts:[(Geometry.Divider,CGRect)], in bounds:CGRect) {
        NSColor(white:1,alpha:CGFloat(Quartet.current.contrast)/100).setFill()
        for (axis,r) in cuts {
            let extended = r.insetBy(dx:-Geometry.gutter/2,dy:-Geometry.gutter/2).intersection(bounds)
            switch axis {
            case .column: CGRect(x:r.midX,y:extended.minY,width:1,height:extended.height).fill()
            case .row: CGRect(x:extended.minX,y:r.midY,width:extended.width,height:1).fill()
            }
        }
        NSColor(hex:0xb0b0b5).setFill()
        for joint in crossings(cuts) { star(at:joint.center).fill() }
    }

    // T-junctions stay interactive but only a four-way crossing carries the mark.
    static func crossings(_ cuts:[(Geometry.Divider,CGRect)]) -> [Board.Joint] {
        Board.joints(cuts).filter { joint in
            var up = false, down = false, left = false, right = false
            for (axis,rect) in cuts {
                guard joint.handles.contains(axis) else {continue}
                switch axis {
                case .column:
                    if rect.minY < joint.center.y {up = true}
                    if rect.maxY > joint.center.y {down = true}
                case .row:
                    if rect.minX < joint.center.x {left = true}
                    if rect.maxX > joint.center.x {right = true}
                }
            }
            return up && down && left && right
        }
    }

    @MainActor static func star(at center:CGPoint) -> NSBezierPath {
        let x = center.x + 0.5, y = center.y + 0.5
        let path = NSBezierPath()
        path.move(to:CGPoint(x:x,y:y-3))
        // Keep the shoulders legible at 1× while the tips meet the two hairlines.
        for (a,b) in [(3.0,0.0),(0.0,3.0),(-3.0,0.0),(0.0,-3.0)] {
            path.curve(to:CGPoint(x:x+a,y:y+b),
                       controlPoint1:CGPoint(x:x+b*0.42,y:y-a*0.42),
                       controlPoint2:CGPoint(x:x+a*0.42,y:y+b*0.42))
        }
        return path
    }
    @MainActor static func brand(_ label:NSTextField) {
        label.attributedStringValue = NSAttributedString(string:"NEKYIA", attributes:[
            .font:NSFont.systemFont(ofSize:12,weight:.bold), .kern:2.2, .foregroundColor:text])
    }
    @MainActor static func place(_ mark:NSImageView,_ brand:NSTextField,in bar:NSView) {
        let x = max(83,floor(railWidth(bar.bounds.width)/2)-18)
        mark.frame = CGRect(x:x,y:8,width:36,height:36)
        brand.isHidden = true
        brand.frame = CGRect(x:x+36,y:18,width:83,height:19)
    }
}

@MainActor
final class PrismListRow: NSTableRowView {
    private let fill: NSColor?
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(fill: NSColor? = nil) {
        self.fill = fill
        super.init(frame: .zero)
    }

    override init(frame frameRect: NSRect) {
        self.fill = nil
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func mark(_ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1),
                     xRadius: PrismChrome.radius, yRadius: PrismChrome.radius).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard hovered, !isSelected else { return }
        mark(PrismChrome.hover)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        mark(fill ?? PrismChrome.chosen)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        super.updateTrackingAreas()
        tracking = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(tracking!)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }
}

// A single, click-through marker at the focused pane's top left seam.
final class PrismFocusLight: Surface {
    private var paneID:UUID?
    override init(_ radius:CGFloat = 0) {
        super.init()
        isHidden = true
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder) {fatalError()}
    override func hitTest(_ point:NSPoint) -> NSView? {nil}
    func show(_ id:UUID, at point:CGPoint, tint:NSColor) {
        layer?.backgroundColor = tint.cgColor
        layer?.cornerRadius = 1
        let next = CGRect(x:point.x,y:point.y,width:2,height:15)
        if frame != next {frame = next}
        let changed = isHidden || paneID != id
        isHidden = false
        paneID = id
        if changed {PrismMotion.appear(self,from:0.24,duration:0.14)}
    }
}

final class PrismBarBase: Surface {
    private let left = Surface(), edge = Surface(), divider = Surface()
    init() {
        super.init()
        layer?.backgroundColor = PrismChrome.bar.cgColor
        left.layer?.backgroundColor = PrismChrome.rail.cgColor
        edge.layer?.backgroundColor = PrismChrome.line.cgColor
        divider.layer?.backgroundColor = PrismChrome.line.cgColor
        add(left,edge,divider)
    }
    required init?(coder:NSCoder) {fatalError()}
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
#if PRISM_OPTICS
    private(set) var opening = CGPoint.zero
    func setOpening(after trail:PrismTrail,before tools:CGFloat) {
        let x=trail.frame.minX+(trail.isHidden ? 0 : trail.inkWidth)
        let next=CGPoint(x:x,y:tools)
        guard next != opening else {return}
        opening=next
        (subviews.first {$0 is OpticalLens} as? OpticalLens)?.redraw()
    }
    func mount(_ lens:OpticalLens?,rail:CGFloat) {
        let floating=lens != nil
        layer?.backgroundColor=floating ? nil : PrismChrome.bar.cgColor
        left.isHidden=floating
        edge.isHidden=floating || rail==0
        divider.layer?.backgroundColor = floating ? NSColor.white.withAlphaComponent(0.14).cgColor : PrismChrome.line.cgColor
        guard let lens else {return}
        if lens.superview !== self {addSubview(lens,positioned:.below,relativeTo:divider)}
        let rect=bounds.insetBy(dx:PrismChrome.glassInset.width,dy:PrismChrome.glassInset.height)
        if lens.frame != rect {lens.frame=rect}
        lens.updateSources()
    }
#endif
    func place(width:CGFloat, rail:CGFloat, separator:CGFloat? = nil) {
        layer?.backgroundColor = PrismChrome.bar.cgColor
        left.layer?.backgroundColor = PrismChrome.rail.cgColor
        let h = PrismChrome.height
        frame = CGRect(x:0,y:0,width:width,height:h)
        left.frame = CGRect(x:0,y:0,width:rail,height:h)
        edge.isHidden = true
        edge.frame = CGRect(x:rail-1,y:0,width:1,height:h)
        divider.isHidden = separator == nil
        if let separator {divider.frame = CGRect(x:separator,y:18,width:1,height:16)}
    }
}

// The title follows focus. Keep the menu anchored at the trailing edge even for a long title.
final class PrismTrail: Surface {
    private let parent = caption("",13,.regular,PrismChrome.muted)
    private let child = caption("",13,.medium,PrismChrome.text)
    private let crown = NSImageView()
    private let slash = caption("/",12,.regular,NSColor(hex:0x575759))
    private let split = caption("/",12,.regular,NSColor(hex:0x575759))
    private var lead = false
    private weak var host:Host?
    private var targetID:UUID?
    lazy var actions: Tool = Tool("ellipsis", L("Инструменты и действия", "Tools and actions"), PrismChrome.secondary, size:13) { [weak self] in
        self?.showMenu()
    }
    // Same visible destinations on the project and multi-project desk.
    // Collapse as a group so a narrow window still has a named entry point.
    func toolbar(_ candidates:[Tool], add:Tool, available:CGFloat) -> [(Tool,CGFloat)] {
        func width(_ text:String) -> CGFloat {
            ceil((text as NSString).size(withAttributes:[.font:Prism.font(12.5,.medium)]).width)+22
        }
        let named = candidates.compactMap { button -> (Tool,CGFloat)? in
            guard let text = button.workspaceLabel else {return nil}
            button.labelForToolbar(text)
            return (button,width(text))
        }
        let compact = named.reduce(CGFloat(70)) { $0+$1.1 } > available
        let more = L("Инструменты","Tools")
        actions.labelForToolbar(compact ? more : nil)
        return (compact ? [] : named) + [(add,35),(actions,compact ? width(more) : 35)]
    }
    private func showMenu() {
        guard let host else {return}
        let menu = host.root.moreMenu(host)
        if let pane = paneMenu() {
            menu.addItem(.separator())
            let item = NSMenuItem(title:L("Действия с окном","Pane actions"),action:nil,keyEquivalent:"")
            item.submenu = pane
            menu.addItem(item)
        }
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:actions.bounds.height+3),in:actions)
    }
    private func paneMenu() -> NSMenu? {
        guard let host, let id = targetID else {return nil}
        let menu:NSMenu
        if host.workspace.session(id) != nil {
            menu = host.sessionMenu(id)
        } else if let lab = host.window.canvas, lab.onDesk, lab.objects[id] != nil {
            menu = lab.terminalMenu(id)
        } else if let worker = host.root.workers.actions(for:id) {
            menu = worker
        } else { return nil }
        return menu
    }
    override init(_ radius:CGFloat = 0) {
        super.init()
        crown.image = glyph("crown",size:10)
        crown.contentTintColor = PrismChrome.secondary
        layer?.masksToBounds = true
        actions.styleToolbar()
        add(slash,parent,split,crown,child)
    }
    required init?(coder:NSCoder) {fatalError()}
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    func update(_ host:Host, id:UUID?, desk:CanvasLab? = nil) {
        self.host = host
        var project = "", name = "", isLead = false
        if let id {
            if let p = host.workspace.owner(id), let s = host.workspace.session(id) {
                project = p.title
                name = s.displayName
                isLead = p.leaderID == id
            } else if let object = desk?.objects[id] {
                project = host.workspace.project(object.project)?.title ?? ""
                name = object.path.map { ($0 as NSString).lastPathComponent } ?? object.kind.title
            } else if let owner = host.root.workers.liveIDs.first(where:{$0.id == id}) {
                project = host.workspace.project(owner.project)?.title ?? ""
                name = host.root.workers.swarmTitle(id) ?? host.root.workers.liveTerminal(id)?.kind.title ?? L("Исполнитель", "Worker")
            }
        }
        if desk == nil { project = ""; isLead = false }
        guard targetID != id || parent.stringValue != project || child.stringValue != name || lead != isLead else {return}
        targetID = id
        parent.stringValue = project
        child.stringValue = name
        lead = isLead
        needsLayout = true
    }
#if PRISM_OPTICS
    var inkWidth:CGFloat {
        layoutSubtreeIfNeeded()
        return child.frame.maxX
    }
#endif
    func place(from x:CGFloat,to end:CGFloat) {
        let w = max(0,end-x)
        isHidden = w < 94 || child.stringValue.isEmpty
        frame = CGRect(x:x,y:0,width:w,height:PrismChrome.height)
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        let showParent = !parent.stringValue.isEmpty && w >= 202
        parent.isHidden = !showParent
        split.isHidden = !showParent
        slash.frame = CGRect(x:0,y:17,width:10,height:18)
        var x:CGFloat = 18
        if showParent {
            parent.frame = CGRect(x:x,y:17,width:min(floor(w*0.42),ceil(parent.intrinsicContentSize.width)+7),height:18)
            split.frame = slash.frame.offsetBy(dx:parent.frame.maxX+10,dy:0)
            x = split.frame.minX + 18
        }
        crown.isHidden = !lead
        if lead {crown.frame = CGRect(x:x,y:19,width:14,height:14);x += 18}
        let remaining = max(0,w-x)
        child.frame = CGRect(x:x,y:17,width:min(remaining,ceil(child.intrinsicContentSize.width)+6),height:18)
    }
}
