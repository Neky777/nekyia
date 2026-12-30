import AppKit
import QuartzCore

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255,
                  blue: CGFloat(hex & 255)/255, alpha: alpha)
    }
}

@MainActor
class Surface: NSView {
    override var isFlipped: Bool { true }
    init(_ radius: CGFloat = 0) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = radius
    }
    required init?(coder: NSCoder) { fatalError() }
    func add(_ views: NSView...) { views.forEach { addSubview($0) } }
    func clear() { subviews.forEach { $0.removeFromSuperview() } }
}

// Keep custom labels in sync when switching typeface, without touching a terminal's font.
private final class InterfaceLabel: NSTextField {
    var fontWeight = NSFont.Weight.regular
    func applyTypeface() {
        guard let font else { return }
        self.font = Prism.font(font.pointSize,fontWeight)
    }
}

@MainActor
func refreshTypeface(in view:NSView) {
    if let field = view as? InterfaceLabel { field.applyTypeface() }
    if view is InputTerminal || view is NSScrollView && !(view is Scroller) { return }
    for child in view.subviews { refreshTypeface(in:child) }
}

@MainActor
func caption(_ title: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSTextField {
    let text = InterfaceLabel(labelWithString:title)
    text.fontWeight = weight
    text.font = Prism.font(size, weight)
    text.lineBreakMode = .byTruncatingTail
    text.maximumNumberOfLines = 1
    text.textColor = color
    text.setAccessibilityLabel(title)
    return text
}

@MainActor
func glyph(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
    if isPrism { return PrismIcons.image(name, size: size) }
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
}

@MainActor
final class Tool: NSButton {
    let symbolName:String
    private var fire: () -> Void
    private let ink: NSColor
    private var hovered = false
    var held = false { didSet { if held != oldValue { updateInk() } } }
    init(_ symbol: String, _ help: String, _ color: NSColor, size: CGFloat = 14,
         action: @escaping () -> Void) {
        symbolName = symbol
        fire = action
        ink = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        image = glyph(symbol, size: size, weight: .medium)
        imageScaling = .scaleNone
        contentTintColor = color
        toolTip = help
        setAccessibilityLabel(help)
        target = self
        self.action = #selector(call)
        focusRingType = .default
        // AppKit updates an inVisibleRect tracking area as its view moves.
        addTrackingArea(NSTrackingArea(rect:.zero, options:[.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner:self))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func call() {
        PrismMotion.press(self)
        fire()
    }
    // Menu and command-palette actions also work when the toolbar is compact.
    func invoke() {
        if isEnabled { fire() }
    }
    var workspaceLabel: String? {
        switch symbolName {
        case "project.graph": return L("Граф","Graph")
        case "artboard": return L("Холст","Canvas")
        case "safari": return L("Браузер","Browser")
        case "person.3", "person.3.fill": return L("Команда","Team")
        case "arrange": return L("Расставить","Arrange")
        default: return nil
        }
    }
    func labelForToolbar(_ text:String?) {
        let next = text ?? ""
        let position:NSControl.ImagePosition = text == nil ? .imageOnly : .noImage
        guard title != next || imagePosition != position else {return}
        imagePosition = position
        title = next
        font = Prism.font(12.5,.medium)
        alignment = .center
        updateInk()
    }
    override var isHighlighted: Bool { didSet { updateInk() } }
    private var toolbarInk: NSColor?
    func styleToolbar(primary:Bool = false) {
        toolbarInk = primary ? PrismChrome.text : PrismChrome.secondary
        layer?.cornerRadius = PrismChrome.radius
        updateInk()
    }
    private func updateInk() {
        if let toolbarInk {
            contentTintColor = hovered || held || isHighlighted ? .white : toolbarInk
            if imagePosition == .noImage && !title.isEmpty {
                attributedTitle = NSAttributedString(string:title,attributes:[
                    .font:Prism.font(12.5,.medium),.foregroundColor:contentTintColor ?? toolbarInk])
            }
            PrismMotion.fill(self, isHighlighted ? PrismChrome.pressed : hovered ? PrismChrome.chosen : held ? PrismChrome.control : .clear)
            return
        }
        let alpha: CGFloat = isHighlighted ? 0.23 : (held ? 0.18 : (hovered ? 0.11 : 0))
        layer?.backgroundColor = ink.withAlphaComponent(alpha).cgColor
    }
    override func viewDidHide() {
        super.viewDidHide()
        if hovered { hovered = false; updateInk() }
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateInk()
        if toolbarInk == nil {PrismMotion.appear(self,from:0.78,duration:0.09)}
    }
    override func mouseExited(with event: NSEvent) { hovered = false; updateInk() }
}

@MainActor
final class Item: NSMenuItem, NSMenuItemValidation {
    var canPerform: (() -> Bool)?
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { canPerform?() ?? isEnabled }
    private let fire: () -> Void
    init(_ label: String, icon: String? = nil, key: String = "", selected: Bool = false,
         action: @escaping () -> Void) {
        fire = action
        super.init(title: label, action: #selector(call), keyEquivalent: key)
        target = self
        if let icon { image = glyph(icon, size: 14) }
        state = selected ? .on : .off
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func call() { if canPerform?() != false { fire() } }
}

@MainActor
final class Scroller: NSScrollView {
    let document = Surface()
    init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        documentView = document
    }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
func glass(_ content: NSView, radius: CGFloat) -> NSGlassEffectView {
    let plate = NSGlassEffectView(frame: .zero)
    plate.cornerRadius = radius
    plate.contentView = content
    content.autoresizingMask = [.width, .height]
    return plate
}

@MainActor
func enter(_ view: NSView, from offset: CGPoint = .zero) {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
          NSApp.currentEvent?.type != .keyDown, let layer = view.layer else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0.32
    fade.toValue = 1
    fade.duration = 0.15
    fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    layer.add(fade, forKey: "appear")
    glide(view, by: offset)
}

@MainActor
func glide(_ view: NSView, by delta: CGPoint) {
    guard delta != .zero, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
          NSApp.currentEvent?.type != .keyDown, let layer = view.layer else { return }
    let move = CABasicAnimation(keyPath: "position")
    move.isAdditive = true
    move.fromValue = NSValue(point: delta)
    move.toValue = NSValue(point: .zero)
    move.duration = 0.21
    move.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    layer.add(move, forKey: "slide")
}

// This view is always behind the content. The material can fade all the way
// down without touching labels, terminal glyphs, mouse targets or the cursor.
@MainActor
final class PaneBackground: Surface {
    private(set) lazy var material = glass(Surface(),radius:radius)
    private(set) var lens: NSGlassEffectView?
    private let pigment: Surface
    private let rim = CAGradientLayer()
    private let outline = CAShapeLayer()
    private let radius: CGFloat
    var pigmentAlpha: CGFloat { pigment.layer?.backgroundColor?.alpha ?? 1 }

    override init(_ radius:CGFloat = 15) {
        self.radius = radius
        pigment = Surface(radius)
        super.init(radius)
        guard !isPrism else { return }
        add(material,pigment)
        // Let the light catch the top left and the lower right of the rim.
        rim.colors = [0.26,0.05,0.02,0.16].map { NSColor.white.withAlphaComponent($0).cgColor }
        rim.locations = [0,0.24,0.76,1]
        rim.startPoint = CGPoint(x:0.25,y:0)
        rim.endPoint = CGPoint(x:0.75,y:1)
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        rim.mask = outline
        pigment.layer?.addSublayer(rim)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        guard !isPrism else { return }
        material.frame = bounds
        lens?.frame = bounds
        pigment.frame = bounds
        let scale = window?.backingScaleFactor ?? 2
        guard !bounds.isEmpty, rim.frame != bounds || outline.contentsScale != scale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        rim.frame = bounds
        outline.frame = bounds
        outline.contentsScale = scale
        outline.lineWidth = 1 / scale
        let inset = outline.lineWidth / 2
        let rect = bounds.insetBy(dx:inset,dy:inset)
        let r = min(radius-inset,rect.width/2,rect.height/2)
        outline.path = CGPath(roundedRect:rect,cornerWidth:r,cornerHeight:r,transform:nil)
    }
    func update(_ style:DesktopStyle, region:BackgroundRegion = .terminal) {
        guard !isPrism else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let layers = style.layers(for:region,reduced:reduced)
        // Clear glass refracts sharp details when the window becomes key.
        // Diffuse them first and keep both passes behind the tint and text.
        material.isHidden = layers.material == 0
        material.alphaValue = layers.material
        let refract = style.material == .clear && layers.material > 0
        if refract && lens == nil {
            let view = glass(Surface(),radius:radius)
            view.style = .clear
            view.frame = bounds
            addSubview(view,positioned:.below,relativeTo:pigment)
            lens = view
        }
        lens?.isHidden = !refract
        if refract { lens?.alphaValue = layers.material }
        rim.isHidden = reduced || (region == .terminal && !style.glass)
        pigment.layer?.backgroundColor = Paint(style:style).solid.withAlphaComponent(layers.tint).cgColor
    }
}

// Clip only the drop shadows to the outside of the panels. The window
// color belongs to DesktopView, below this transparent sibling of the panes.
@MainActor
final class PanelShadows: Surface {
    private let shape = CAShapeLayer()
    private let elevation = CALayer()
    private var lastSize = CGSize.zero
    private var sidebarFrame: CGRect?
    private var paneFrames = [CGRect]()

    override init(_ radius: CGFloat = 0) {
        super.init(radius)
        elevation.shadowColor = NSColor.black.cgColor
        elevation.shadowOpacity = 0.22
        elevation.shadowOffset = CGSize(width:0,height:3)
        elevation.shadowRadius = 7
        layer?.addSublayer(elevation)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }

    func update(sidebar: CGRect?, panes: [CGRect]) {
        let scale = window?.backingScaleFactor ?? 2
        guard lastSize != bounds.size || paneFrames != panes || sidebarFrame != sidebar ||
              shape.contentsScale != scale else { return }
        lastSize = bounds.size
        paneFrames = panes
        sidebarFrame = sidebar
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shape.contentsScale = scale
        elevation.isHidden = sidebar == nil && panes.isEmpty
        guard !elevation.isHidden else { layer?.mask = nil; elevation.shadowPath = nil; return }
        let panels = CGMutablePath()
        func append(_ rect:CGRect, radius:CGFloat) {
            let corner = min(radius,rect.width/2,rect.height/2)
            panels.addRoundedRect(in:rect,cornerWidth:corner,cornerHeight:corner)
        }
        if let sidebar { append(sidebar,radius:20) }
        for pane in panes { append(pane,radius:15) }
        elevation.frame = bounds
        elevation.shadowPath = panels
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addPath(panels)
        shape.fillRule = .evenOdd
        shape.frame = bounds
        shape.path = path
        if layer?.mask !== shape { layer?.mask = shape }
    }
}
