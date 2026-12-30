import AppKit

// The overview is a temporary interaction surface. It never mounts a second
// SessionView or opens a browser, file or connection to populate a preview.
final class DeskSwitcher: Surface {
    unowned let lab:CanvasLab
    private struct Card {
        let desk:NamedDesk
        let doc:CanvasDocument
        var rect = CGRect.zero
    }
    private var cards:[Card] = []
    private var images:[UUID:NSImage] = [:]
    private var observed = [UUID:SessionView]()
    private var refresh:DispatchWorkItem?

    func invalidatePreview(_ id:UUID) {
        guard showing,observed[id] != nil else {return}
        images.removeValue(forKey:id)
        guard refresh == nil else {return}
        let item = DispatchWorkItem { [weak self] in
            self?.refresh = nil
            self?.needsDisplay = true
        }
        refresh = item
        DispatchQueue.main.asyncAfter(deadline:.now()+0.18,execute:item)
    }
    private var press:(index:Int,pane:UUID?,point:CGPoint)?
    private var pointer:CGPoint?
    private var active = 0
    private var addRect = CGRect.zero
    private var offset:CGFloat = 0
    private var animation:(start:CFTimeInterval,from:CGFloat,to:CGFloat,desk:UUID?)?
    private var display:CADisplayLink?
    private weak var previous:NSResponder?
    private(set) var showing = false
    private var motion:Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(_ lab:CanvasLab) {
        self.lab = lab
        super.init()
        layer?.masksToBounds = true
        autoresizingMask = [.width,.height]
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Все столы", "All Desks"))
    }
    required init?(coder:NSCoder) {fatalError()}
    override var acceptsFirstResponder:Bool {true}
    override var mouseDownCanMoveWindow:Bool {false}

    private func attach() {
        let host = lab.host
        cards = host.workspace.orderedDesks.map {Card(desk:$0,doc:lab.deskSnapshot($0))}
        active = cards.firstIndex(where:{$0.desk.id == host.workspace.desk.id}) ?? 0
        frame = lab.bounds
        lab.addSubview(self)
        needsDisplay = true
        needsLayout = true
    }
    func present() {
        dismiss()
        showing = true
        previous = lab.host.window.firstResponder
        attach()
        _ = lab.host.window.makeFirstResponder(self)
        if motion {
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.14
            layer?.add(fade,forKey:"overview")
        }
    }
    func dismiss() {
        display?.invalidate(); display = nil; animation = nil
        if showing,lab.host.window.firstResponder === self {
            let responder = previous as? NSView
            _ = lab.host.window.makeFirstResponder(responder?.window === lab.window ? responder : lab)
        }
        showing = false; previous = nil
        refresh?.cancel(); refresh = nil
        for view in observed.values {view.watching = false}
        observed.removeAll()
        press = nil; pointer = nil; offset = 0
        cards.removeAll(); images.removeAll()
        removeFromSuperview()
    }
    func track(_ progress:CGFloat) {
        if animation != nil {dismiss()}
        guard motion else {return}
        if superview == nil {attach()}
        let next = active + (progress < 0 ? 1 : -1)
        offset = cards.indices.contains(next) ? progress : progress*0.08
        needsDisplay = true
    }
    func settle(_ step:Int) {
        let id = lab.adjacent(step)?.id
        guard motion,superview != nil else {
            dismiss()
            if let id {lab.goToDesk(id)}
            return
        }
        animation = (CACurrentMediaTime(),offset,id == nil ? 0 : -CGFloat(step),id)
        let link = displayLink(target:self,selector:#selector(tick))
        display = link
        link.add(to:.main,forMode:.common)
    }
    @objc private func tick() {
        guard let a = animation else {return}
        let t = min(1,(CACurrentMediaTime()-a.start)/0.17)
        offset = a.to + (a.from-a.to)*pow(1-t,3)
        needsDisplay = true
        if t >= 1 {
            dismiss()
            if let id = a.desk {lab.goToDesk(id,animated:false)}
        }
    }
    override func layout() {
        super.layout()
        guard showing,!cards.isEmpty else {return}
        let count = cards.count
        let w = bounds.width, h = bounds.height
        let columns = max(1,Int(ceil(sqrt(Double(count)))))
        let rows = (count+columns-1)/columns
        let gap = min(24,w/CGFloat(columns*8))
        let available = max(44,min(h*0.72,(h-114)/CGFloat(rows)-46))
        let aspect = max(0.5,w/max(1,h))
        let width = min(available*aspect,max(40,(w-72-gap*CGFloat(columns-1))/CGFloat(columns)))
        let height = width/aspect
        let origin = (h-(height+46)*CGFloat(rows))/2+28
        for i in cards.indices {
            let row = i/columns
            let rowCount = min(columns,count-row*columns)
            let left = (w-CGFloat(rowCount)*(width+gap)+gap)/2
            cards[i].rect = CGRect(x:left+CGFloat(i%columns)*(width+gap),
                y:origin+CGFloat(row)*(height+46),width:width,height:height).integral
        }
        addRect = CGRect(x:w-180,y:10,width:152,height:34)
    }
    private func write(_ s:String,_ r:CGRect,_ size:CGFloat,_ tone:CGFloat,center:Bool = false) {
        guard r.width > 0,r.height > 0 else {return}
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = center ? .center : .left
        (s as NSString).draw(in:r,withAttributes:[.font:Prism.font(size,.medium),
            .foregroundColor:NSColor(white:tone,alpha:1),.paragraphStyle:style])
    }
    private func drawCard(_ card:Card, in frame:CGRect) {
        NSColor(white:0.15,alpha:1).setFill()
        frame.fill()
        guard let board = card.doc.space.tiles.first?.board else {
            NSColor.black.setFill(); frame.fill()
            write(L("Пустой стол", "Empty desk"),CGRect(x:frame.minX,y:frame.midY-9,width:frame.width,height:21),13,0.55,center:true)
            return
        }
        let size = lab.bounds.size
        let sx = frame.width/max(1,size.width),sy = frame.height/max(1,size.height)
        for (id,cell) in board.frames(size) {
            let rect = CGRect(x:frame.minX+cell.minX*sx,y:frame.minY+cell.minY*sy,
                              width:cell.width*sx,height:cell.height*sy).integral
            guard rect.width > 1,rect.height > 1,rect.intersects(bounds) else {continue}
            NSColor.black.setFill();rect.fill()
            if images[id] == nil,let view = lab.host.root.stage.terminal(id) {
                if showing && !view.watching {
                    observed[id] = view
                    view.watching = true
                }
                images[id] = thumbnail(view,lab.host.paint)
            }
            if let image = images[id] {
                let fit = min(rect.width/image.size.width,rect.height/image.size.height)*0.98
                let r = CGRect(x:rect.minX+rect.width*0.01,y:rect.minY+rect.height*0.01,
                               width:image.size.width*fit,height:image.size.height*fit)
                image.draw(in:r,from:.zero,operation:.sourceOver,fraction:0.87,respectFlipped:true,hints:nil)
            }
            let tool = card.doc.tools[id]
            let text = tool?.path.map {($0 as NSString).lastPathComponent} ?? tool?.kind.title ??
                lab.host.workspace.session(id)?.displayName ?? lab.title(id)
            if images[id] == nil || showing {
                let h:CGFloat = images[id] == nil ? rect.midY-11 : rect.minY
                let bar = CGRect(x:rect.minX,y:h,width:rect.width,height:min(24,rect.height))
                NSColor.black.withAlphaComponent(0.9).setFill();bar.fill()
                write(text,bar.insetBy(dx:7,dy:3),11.5,0.82,center:images[id] == nil)
            }
        }
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(white:showing ? 0.035 : 0,alpha:1).setFill();bounds.fill()
        if showing {
            write(L("Все столы", "All Desks"),CGRect(x:32,y:18,width:250,height:24),15,1)
            write(L("＋ Новый стол", "＋ New Desk"),addRect.insetBy(dx:4,dy:8),13,0.94,center:true)
            write(L("Перетащи окно на другой стол или потяни за название стола", "Drag a pane to another desk or drag a desk by its name"),CGRect(x:20,y:bounds.maxY-36,width:bounds.width-40,height:24),12,0.58,center:true)
        }
        for (i,card) in cards.enumerated() {
            let r = showing ? card.rect : bounds.offsetBy(dx:(CGFloat(i-active)+offset)*(bounds.width+16),dy:0)
            guard r.intersects(bounds) else {continue}
            drawCard(card,in:r)
            guard showing else {continue}
            let highlight = pointer.map { r.contains($0) } ?? false
            let selected = i == active
            let ink:CGFloat = highlight || selected ? 1 : 0.6
            let title = CGRect(x:r.minX,y:r.minY-26,width:r.width,height:22)
            write((selected ? "●  " : "")+card.desk.displayName,title,13,ink)
            NSColor(white:highlight ? 1 : (selected ? 0.63 : 0.17),alpha:1).setStroke()
            let path = NSBezierPath(rect:r.insetBy(dx:-0.5,dy:-0.5))
            path.lineWidth = highlight ? 2 : 1; path.stroke()
        }
        if let point = pointer, let press,cards.indices.contains(press.index) {
            let label = press.pane.map { lab.title($0) } ?? cards[press.index].desk.displayName
            let r = CGRect(x:point.x-90,y:point.y-16,width:180,height:32)
            NSColor(white:0.18,alpha:1).setFill()
            NSBezierPath(roundedRect:r,xRadius:8,yRadius:8).fill()
            write(label,r.insetBy(dx:10,dy:7),12,1,center:true)
        }
    }
    func key(_ event:NSEvent) -> Bool {
        switch event.keyCode {
        case 53:dismiss()
        case 36:if cards.indices.contains(active) {lab.goToDesk(cards[active].desk.id)}
        case 123,124:
            active = min(cards.count-1,max(0,active+(event.keyCode == 123 ? -1 : 1)))
            needsDisplay = true
        default: return !event.modifierFlags.contains(.command)
        }
        return true
    }
    override func mouseDown(with event:NSEvent) {
        guard showing else {return}
        let p = convert(event.locationInWindow,from:nil)
        if addRect.contains(p) {dismiss();lab.host.editDesk(copy:false);return}
        guard let index = cards.firstIndex(where:{$0.rect.union($0.rect.offsetBy(dx:0,dy:-30)).contains(p)}) else {dismiss();return}
        let card = cards[index],r = card.rect
        let v = CGPoint(x:(p.x-r.minX)*lab.bounds.width/r.width,y:(p.y-r.minY)*lab.bounds.height/r.height)
        let pane = card.doc.space.tiles.first?.board.frames(lab.bounds.size).first(where:{$0.1.contains(v)})?.0
        press = (index,pane,p)
    }
    override func mouseDragged(with event:NSEvent) {
        guard let press else {return}
        let p = convert(event.locationInWindow,from:nil)
        if hypot(p.x-press.point.x,p.y-press.point.y)>5 {pointer = p;needsDisplay = true}
    }
    override func mouseUp(with event:NSEvent) {
        guard let pick = press,cards.indices.contains(pick.index) else {return}
        let dragging = pointer != nil
        press = nil; pointer = nil; needsDisplay = true
        let from = cards[pick.index].desk.id
        if !dragging {lab.goToDesk(from); if let id = pick.pane {lab.focus(id)};return}
        let p = convert(event.locationInWindow,from:nil)
        guard let card = cards.first(where:{$0.rect.union($0.rect.offsetBy(dx:0,dy:-30)).contains(p)}),
              card.desk.id != from else {return}
        if let pane = pick.pane {
            if !lab.transfer(pane,from:from,to:card.desk.id) {
                lab.host.info(L("Окно осталось на месте. Проверь, есть ли место на столе и не открыт ли там этот инструмент.", "The pane stayed in place. Check for free space or an existing copy of this tool on the other desk."))
                return
            }
        } else {
            lab.host.workspace.reorderDesk(from,to:card.desk.id)
            lab.host.save()
        }
        present()
    }
}
