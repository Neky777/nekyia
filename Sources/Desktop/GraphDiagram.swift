import AppKit

@MainActor
enum GraphInk {
    static let gold = NSColor(hex:0xe5c587)
    static let surface = NSColor(hex:0x0d0d0e)
    static let stroke = NSColor(hex:0x303033)
    static let warning = NSColor(hex:0xef9383)

    static func label(_ text:String, _ rect:CGRect, _ size:CGFloat, _ weight:NSFont.Weight,
                      _ color:NSColor, center:Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = center ? .center : .left
        style.lineBreakMode = .byTruncatingMiddle
        (text as NSString).draw(in:rect, withAttributes:[.font:Prism.font(size,weight),
            .foregroundColor:color, .paragraphStyle:style])
    }
    static func dot(_ point:CGPoint, radius:CGFloat, color:NSColor) {
        color.setFill()
        NSBezierPath(ovalIn:CGRect(x:point.x-radius,y:point.y-radius,width:radius*2,height:radius*2)).fill()
    }
}

/// Real buttons keep keyboard and VoiceOver navigation independent of the
/// connecting lines. One graph layer is mounted at a time.
private final class GraphTile:NSButton {
    let node: GraphNode
    var chosen = false { didSet { if chosen != oldValue { needsDisplay = true } } }
    private var hover = false
    var select:((String,Bool,Bool)->Void)?
    var hovering:((String?)->Void)?
    override var isFlipped:Bool { true }

    init(_ node:GraphNode) {
        self.node = node
        super.init(frame:.zero)
        title = ""
        isBordered = false
        wantsLayer = true
        toolTip = node.tooltip.isEmpty ? node.name : node.tooltip
        setAccessibilityLabel(node.name + ", " + node.subtitle)
        target = self
        action = #selector(activateNode)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.inVisibleRect,.mouseEnteredAndExited,.activeInKeyWindow],owner:self))
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func activateNode() {
        let event = NSApp.currentEvent
        let more = event?.modifierFlags.intersection([.command,.shift]).isEmpty == false
        let mouse = event?.type == .leftMouseUp || event?.type == .leftMouseDown
        let drill = mouse && node.expandable && ((event?.clickCount ?? 0) > 1 ||
            convert(event!.locationInWindow,from:nil).x > bounds.width - 30)
        select?(node.id,more,drill)
    }
    override func mouseEntered(with event:NSEvent) {
        hover = true; needsDisplay = true; hovering?(node.id)
    }
    override func mouseExited(with event:NSEvent) {
        hover = false; needsDisplay = true; hovering?(nil)
    }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.pointingHand) }
    override func draw(_ dirtyRect:NSRect) {
        let strong = chosen || hover || isHighlighted
        let accent = node.blocked ? GraphInk.warning : (strong || node.active ? GraphInk.gold : PrismChrome.primary)
        let base = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:12,yRadius:12)
        (chosen ? NSColor(hex:0x1d1911) : hover ? PrismChrome.chosen : GraphInk.surface).setFill()
        base.fill()
        (strong ? GraphInk.gold.withAlphaComponent(chosen ? 0.86 : 0.45) : GraphInk.stroke).setStroke()
        base.lineWidth = 1
        base.stroke()

        let key:String
        switch node.kind {
        case .folder: key = "folder"
        case .file: key = "doc.text"
        case .agent: key = node.symbol ?? "person.2"
        case .task: key = "list.bullet"
        }
        let compact = bounds.width < 140
        let left:CGFloat = compact ? 12 : 44
        let right:CGFloat = node.expandable || node.active || node.blocked ? 26 : 10
        let width = max(12,bounds.width-left-right)
        if !compact {
            let at = CGRect(x:14,y:bounds.midY-9,width:18,height:18)
            if let icon = glyph(key,size:15) {
                let image = NSImage(size:at.size)
                image.lockFocus()
                icon.draw(in:CGRect(origin:.zero,size:at.size))
                accent.setFill()
                CGRect(origin:.zero,size:at.size).fill(using:.sourceAtop)
                image.unlockFocus()
                image.draw(in:at)
            }
        }
        GraphInk.label(node.name,CGRect(x:left,y:bounds.midY-18,width:width,height:18),13,.semibold,PrismChrome.text)
        GraphInk.label(node.subtitle,CGRect(x:left,y:bounds.midY+2,width:width,height:16),11.5,.regular,
                       node.blocked || node.active ? accent : PrismChrome.secondary)
        if node.active || node.blocked {
            GraphInk.dot(CGPoint(x:bounds.width-16,y:bounds.midY),radius:3,color:accent)
        } else if node.expandable {
            let p = NSBezierPath()
            let x = bounds.width-17, y = bounds.midY
            p.move(to:.init(x:x-1,y:y-3)); p.line(to:.init(x:x+2,y:y)); p.line(to:.init(x:x-1,y:y+3))
            p.lineWidth = 1.3; p.lineCapStyle = .round
            (strong ? accent : PrismChrome.muted).setStroke(); p.stroke()
        }
    }
}

final class GraphDiagram:Surface {
    private var tiles = [GraphTile]()
    private var lines = [(String,String,NSBezierPath)]()
    private var hub:CGPoint?
    private var hubWidth:CGFloat = 0
    private var hovered:String?
    private var title = "", subtitle = ""
    private var radial = true
    private var nodes = [GraphNode]()
    var selection = Set<String>() {
        didSet {
            guard selection != oldValue else {return}
            for tile in tiles { tile.chosen = selection.contains(tile.node.id) }
            needsDisplay = true
        }
    }
    var pick:((String,Bool,Bool)->Void)?
    var clearSelection:(()->Void)?
    override var mouseDownCanMoveWindow:Bool { false }
    override func mouseDown(with event:NSEvent) { clearSelection?() }
    func show(_ next:[GraphNode], radial:Bool, title:String, subtitle:String) {
        guard nodes != next || self.radial != radial || self.title != title || self.subtitle != subtitle else {return}
        self.nodes = next; self.radial = radial; self.title = title; self.subtitle = subtitle
        hovered = nil
        clear()
        tiles = nodes.map { node in
            let button = GraphTile(node)
            button.chosen = selection.contains(node.id)
            button.select = { [weak self] in self?.pick?($0,$1,$2) }
            button.hovering = { [weak self] id in self?.hovered = id; self?.needsDisplay = true }
            addSubview(button)
            return button
        }
        needsLayout = true
        needsDisplay = true
    }

    private func lanes(_ w:CGFloat) -> Int { min(4,max(1,Int(w / 190))) }
    private func twoSides(_ w:CGFloat) -> Bool { w >= 525 && tiles.count > 1 }
    func height(for width:CGFloat) -> CGFloat {
        let n = radial ? (twoSides(width) ? (tiles.count+1)/2 : tiles.count)
            : GraphLayers.rows(nodes,columns:lanes(width)).count
        return CGFloat(n) * (radial ? 78 : 110) + 32
    }

    func reveal(_ id:String) {
        if let tile = tiles.first(where:{$0.node.id == id}) {
            scrollToVisible(tile.frame.insetBy(dx:0,dy:-14))
        }
    }

    override func layout() {
        super.layout()
        lines.removeAll(keepingCapacity:true)
        hub = nil
        let w = bounds.width, h = bounds.height
        guard !tiles.isEmpty, w > 0, h > 0 else {needsDisplay = true; return}
        if radial {
            let split = twoSides(w)
            let first = split ? (tiles.count+1)/2 : 0
            let center = CGPoint(x:split ? round(w/2) : round(min(130,w*0.21)), y:round(h/2))
            hub = center
            hubWidth = split ? min(200,w*0.31) : max(50,center.x*1.9)
            let width = floor(min(222,split ? w*0.315 : w*0.50))
            let pad = floor(max(14, (w - (split ? 980 : 560))*0.5))
            let rows = split ? first : tiles.count
            let reach = w - pad - width - center.x
            let footprint = max((title as NSString).size(withAttributes:[.font:Prism.font(15,.semibold)]).width,
                                (subtitle as NSString).size(withAttributes:[.font:Prism.font(11.5,.regular)]).width)
            hubWidth = max(50,min(hubWidth,ceil(footprint)+8,reach*1.52))
            let gap = min(116,max(78,floor((h-34)/CGFloat(max(1,rows)))))
            for (i,tile) in tiles.enumerated() {
                let left = i < first
                let count = left ? first : tiles.count-first
                let y = center.y + gap * (CGFloat(left ? i : i-first) - CGFloat(count-1)/2)
                let x = left ? pad : w-pad-width
                tile.frame = CGRect(x:x,y:y-31,width:width,height:62)
                let target = CGPoint(x:left ? x+width : x,y:y)
                let path = NSBezierPath()
                let distance = target.x-center.x
                let side:CGFloat = left ? -1 : 1
                // Fan out from the circular mark above the root label.
                let from = CGPoint(x:center.x+side*(hubWidth < 108 ? 20 : 24),y:center.y-15)
                path.move(to:from)
                let route = y > center.y+16 ? max(22,hubWidth/2+5) : 22
                let bend = side*min(abs(distance)*0.91,max(route,abs(distance)*0.52))
                let via = CGPoint(x:center.x+bend,y:from.y)
                if y > center.y+16 {
                    path.line(to:CGPoint(x:via.x-side*12,y:via.y))
                }
                path.curve(to:target,controlPoint1:via,
                           controlPoint2:CGPoint(x:via.x,y:y))
                lines.append(("",tile.node.id,path))
            }
        } else {
            let rows = GraphLayers.rows(nodes,columns:lanes(w))
            let width = floor(min(212,max(70,(w-24)/CGFloat(max(1,rows.map(\.count).max() ?? 1))-12)))
            let gap = min(148,floor((h-32)/CGFloat(max(1,rows.count))))
            var frames = [String:CGRect]()
            for (r,row) in rows.enumerated() {
                for (i,id) in row.enumerated() {
                    let x = w/2 + (CGFloat(i)-CGFloat(row.count-1)/2)*(width+16)
                    let y = h/2 + (CGFloat(r)-CGFloat(rows.count-1)/2)*gap
                    frames[id] = CGRect(x:round(x-width/2),y:round(y-31),width:width,height:62)
                }
            }
            for tile in tiles {
                guard let rect = frames[tile.node.id] else {continue}
                tile.frame = rect
                for source in tile.node.parents {
                    guard let a = frames[source], source != tile.node.id else {continue}
                    let p = NSBezierPath()
                    p.move(to:CGPoint(x:a.midX,y:a.maxY))
                    let middle = (a.maxY+rect.minY)/2
                    p.curve(to:CGPoint(x:rect.midX,y:rect.minY),
                            controlPoint1:.init(x:a.midX,y:middle),controlPoint2:.init(x:rect.midX,y:middle))
                    lines.append((source,tile.node.id,p))
                }
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect:NSRect) {
        for (a,b,p) in lines {
            let selected = (!a.isEmpty && (hovered == a || selection.contains(a))) || hovered == b || selection.contains(b)
            (selected ? GraphInk.gold : NSColor(hex:0x434346)).setStroke()
            p.lineWidth = selected ? 1.4 : 1
            p.stroke()
            let pt = p.currentPoint
            let port = radial ? pt : CGPoint(x:pt.x,y:pt.y-4)
            GraphInk.dot(port,radius:2.4,color:selected ? GraphInk.gold : PrismChrome.muted)
        }
        guard let c = hub else {return}
        let core = CGPoint(x:c.x,y:c.y-15)
        let compact = hubWidth < 108
        let radius:CGFloat = compact ? 20 : 24
        GraphInk.dot(core,radius:radius+1,color:GraphInk.gold.withAlphaComponent(0.6))
        GraphInk.dot(core,radius:radius,color:NSColor(hex:0x1c1812))
        let mark = NSBezierPath()
        let points = [CGPoint(x:core.x-7,y:core.y-8),CGPoint(x:core.x+8,y:core.y),CGPoint(x:core.x-7,y:core.y+8)]
        for (i,p) in points.enumerated() { if i == 0 {mark.move(to:p)} else {mark.line(to:p)} }
        mark.close(); mark.lineWidth = 1.5; GraphInk.gold.setStroke(); mark.stroke()
        for p in points { GraphInk.dot(p,radius:3.4,color:GraphInk.gold) }
        let box = CGRect(x:c.x-hubWidth/2,y:c.y+22,width:hubWidth,height:22)
        let detail = box.offsetBy(dx:0,dy:22)
        GraphInk.label(title,box,compact ? 12 : 15,.semibold,PrismChrome.text,center:true)
        GraphInk.label(subtitle,detail,11.5,.regular,PrismChrome.secondary,center:true)
    }
}
