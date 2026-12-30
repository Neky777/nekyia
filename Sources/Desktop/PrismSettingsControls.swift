import AppKit

// Keep the preview and the standalone canvas on their existing controls.
let usesPrismSettings = isPrism && !isCanvasLab

@MainActor protocol SettingsToggleValue: AnyObject {
    var state: NSControl.StateValue { get set }
}
extension NSSwitch: SettingsToggleValue {}
typealias SettingsToggle = NSControl & SettingsToggleValue

@MainActor func settingsToggle() -> SettingsToggle {
    if usesPrismSettings { return PrismToggle() }
    return NSSwitch()
}

// NSButton handles activation, focus and keyboard tracking. Only its ink changes.
private final class PrismToggle: NSButton, SettingsToggleValue {
    init() {
        super.init(frame:.zero)
        setButtonType(.pushOnPushOff)
        isBordered = false
        title = ""
        focusRingType = .exterior
        setAccessibilityRole(.checkBox)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.inVisibleRect,.mouseEnteredAndExited],owner:self))
    }
    required init?(coder:NSCoder) { fatalError() }
    override var state:NSControl.StateValue { didSet { needsDisplay = true } }
    override var focusRingMaskBounds:NSRect {
        CGRect(x:bounds.midX-15,y:bounds.midY-8.5,width:30,height:17)
    }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect:focusRingMaskBounds,xRadius:8.5,yRadius:8.5).fill()
    }
    override func mouseEntered(with event:NSEvent) { needsDisplay = true }
    override func mouseExited(with event:NSEvent) { needsDisplay = true }
    override func draw(_ dirtyRect:NSRect) {
        let on = state == .on
        let hover = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream,from:nil)) } ?? false
        let track = focusRingMaskBounds
        let trackInk = on ? (hover ? NSColor.white : PrismChrome.text) : (hover ? PrismChrome.pressed : PrismChrome.control)
        trackInk.withAlphaComponent(isEnabled ? 1 : 0.46).setFill()
        let path = NSBezierPath(roundedRect:track,xRadius:8.5,yRadius:8.5)
        path.fill()
        if !on {
            PrismChrome.muted.withAlphaComponent(isEnabled ? 1 : 0.4).setStroke()
            path.lineWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1.5 : 0.75
            path.stroke()
        }
        let w:CGFloat = isHighlighted ? 15 : 13
        let thumb = CGRect(x:on ? track.maxX-2-w : track.minX+2,y:track.minY+2,width:w,height:13)
        (on ? PrismChrome.bar : PrismChrome.primary).withAlphaComponent(isEnabled ? 1 : 0.5).setFill()
        NSBezierPath(roundedRect:thumb,xRadius:6.5,yRadius:6.5).fill()
    }
}

@MainActor enum SettingsInk {
    static let secondary = PrismChrome.secondary
    static let foreground = PrismChrome.text
    static let line = PrismChrome.line

    static func rule(_ parent:NSView, y:CGFloat, width:CGFloat = 520) {
        let hair = Surface()
        hair.frame = CGRect(x:0,y:y,width:width,height:1)
        hair.layer?.backgroundColor = PrismChrome.hair.cgColor
        parent.addSubview(hair)
    }
    static func action(_ button:NSButton, icon:String? = nil) {
        button.isBordered = false
        button.font = Prism.font(13,.medium)
        button.contentTintColor = PrismChrome.primary
        button.alignment = .right
        button.cell?.lineBreakMode = .byTruncatingMiddle
        if let icon {
            button.image = glyph(icon,size:16)
            button.imagePosition = .imageTrailing
        }
    }
    static func menu(_ popup:NSPopUpButton) {
        if !usesPrismSettings {return}
        popup.font = Prism.font(13,.medium)
        popup.isBordered = false
        popup.alignment = .right
        popup.contentTintColor = PrismChrome.primary
        popup.cell?.lineBreakMode = .byTruncatingMiddle
        (popup.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
    }
    static func segments(_ control:NSSegmentedControl) {
        control.font = Prism.font(control.controlSize == .small ? 12 : 13,.medium)
        control.segmentDistribution = .fillEqually
        control.selectedSegmentBezelColor = PrismChrome.pressed
    }
}

// Static, deterministic swatches. The actual canvas remains the only owner of animation.
final class SkyChoice: NSButton {
    let mode:ArtworkBackground
    private let name:String
    var selected = false { didSet { setAccessibilityValue(selected ? 1 : 0); needsDisplay = true } }
    var comets = true { didSet { needsDisplay = true } }
    init(_ mode:ArtworkBackground) {
        self.mode = mode
        switch mode {
        case .stars: name = L("Звёзды", "Stars")
        case .black: name = L("Чёрный", "Black")
        case .grid: name = L("Сетка", "Grid")
        }
        super.init(frame:.zero)
        title = ""
        isBordered = false
        toolTip = name
        setAccessibilityLabel(L("Фон холста · \(name)", "Canvas background · \(name)"))
        setAccessibilityRole(.radioButton)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.inVisibleRect,.mouseEnteredAndExited],owner:self))
    }
    required init?(coder:NSCoder) { fatalError() }
    override var isFlipped:Bool {true}
    override func mouseEntered(with event:NSEvent) { needsDisplay = true }
    override func mouseExited(with event:NSEvent) { needsDisplay = true }
    override func draw(_ dirtyRect:NSRect) {
        let box = CGRect(x:1,y:1,width:bounds.width-2,height:bounds.height-30)
        let hover = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream,from:nil)) } ?? false
        let outline = NSBezierPath(roundedRect:box,xRadius:PrismChrome.radius,yRadius:PrismChrome.radius)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        NSColor.black.setFill()
        box.fill()
        switch mode {
        case .stars: drawSky(in:box)
        case .grid:
            NSColor(white:0.22,alpha:1).setFill()
            for i in -10...10 {
                CGRect(x:box.midX+CGFloat(i*14),y:box.minY,width:0.5,height:box.height).fill()
                CGRect(x:box.minX,y:box.midY+CGFloat(i*14),width:box.width,height:0.5).fill()
            }
        case .black: break
        }
        NSGraphicsContext.restoreGraphicsState()
        (selected ? PrismChrome.text : hover || isHighlighted ? PrismChrome.muted : PrismChrome.pressed).setStroke()
        outline.lineWidth = selected ? 1.35 : 1
        outline.stroke()
        let color = selected || hover ? PrismChrome.text : SettingsInk.secondary
        (name as NSString).draw(at:CGPoint(x:2,y:box.maxY+8),withAttributes:[
            .font:Prism.font(13,.medium),.foregroundColor:color])
        if selected {
            let check = NSBezierPath()
            let x = box.maxX-13,y = box.maxY+16
            check.move(to:CGPoint(x:x,y:y))
            check.line(to:CGPoint(x:x+3,y:y+3))
            check.line(to:CGPoint(x:x+9,y:y-4))
            check.lineWidth=1.4
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            PrismChrome.text.setStroke()
            check.stroke()
        }
    }
    private func drawSky(in box:CGRect) {
        var seed:UInt32 = 3918
        func unit() -> CGFloat {
            seed = seed &* 1664525 &+ 1013904223
            return CGFloat(seed)/4294967296
        }
        for _ in 0..<164 {
            let x = unit()*box.width, y = unit()*box.height
            let r = 0.27 + pow(unit(),4)*0.65
            NSColor(white:1,alpha:0.21+unit()*0.74).setFill()
            NSBezierPath(ovalIn:CGRect(x:x-r,y:y-r,width:2*r,height:2*r)).fill()
        }
        for (fx,fy,r) in [(0.17,0.36,3.9),(0.53,0.76,2.8),(0.86,0.27,2.0)] {
            let x=box.width*fx, y=box.height*fy
            let glint=NSBezierPath()
            glint.move(to:CGPoint(x:x,y:y-r))
            for (a,b) in [(r,0.0),(0.0,r),(-r,0.0),(0.0,-r)] {
                glint.curve(to:CGPoint(x:x+a,y:y+b),controlPoint1:CGPoint(x:x,y:y),controlPoint2:CGPoint(x:x,y:y))
            }
            NSColor.white.setFill()
            glint.fill()
        }
        if comets {
            let head=CGPoint(x:box.width*0.62,y:box.height*0.48)
            for i in 0..<56 {
                let a=CGFloat(i)/56
                let r=0.92-0.68*a
                NSColor(white:1,alpha:0.98*(1-a)*(1-a)).setFill()
                NSBezierPath(ovalIn:CGRect(x:head.x-r+a*48,y:head.y-r-a*26,width:2*r,height:2*r)).fill()
            }
        }
    }
}

// Shared by the extension sheet and the per-item agent chooser.
@MainActor func settingsAgentBox(_ name:String) -> NSButton {
    guard usesPrismSettings else {return NSButton(checkboxWithTitle:name,target:nil,action:nil)}
    return PrismAgentBox(name)
}

private final class PrismAgentBox:NSButton {
    init(_ name:String) {
        super.init(frame:.zero)
        setButtonType(.switch)
        isBordered = false
        title = name
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(name)
    }
    required init?(coder:NSCoder) {fatalError()}
    override var isFlipped:Bool {true}
    override func draw(_ dirtyRect:NSRect) {
        let checked = state == .on
        let alpha:CGFloat = isEnabled ? (isHighlighted ? 0.7 : 1) : 0.44
        let ink = (checked ? SettingsInk.foreground : SettingsInk.secondary).withAlphaComponent(alpha)
        let y = bounds.midY
        let box = NSBezierPath(roundedRect:CGRect(x:1,y:y-7,width:14,height:14),xRadius:3,yRadius:3)
        ink.set()
        if checked {
            box.fill()
            NSColor.black.setStroke()
            let check = NSBezierPath()
            check.move(to:CGPoint(x:4.5,y:y))
            check.line(to:CGPoint(x:7,y:y+2.5))
            check.line(to:CGPoint(x:11.5,y:y-3))
            check.lineWidth = 1.5
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.stroke()
        } else {
            box.lineWidth = 1
            box.stroke()
        }
        let styles:[NSAttributedString.Key:Any] = [.font:Prism.font(13,.medium),.foregroundColor:ink]
        let text = title as NSString
        text.draw(at:CGPoint(x:24,y:y-text.size(withAttributes:styles).height/2),withAttributes:styles)
    }
}
