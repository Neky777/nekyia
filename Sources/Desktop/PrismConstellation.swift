import AppKit
import QuartzCore

/// Tiny badges animate on the compositor. No clock, display link or redraw
/// of a terminal is needed, and a reconstructed row skips the entrance.
@MainActor
final class PrismConstellation: Surface {
    private(set) var state: AgentActivity = .idle
    private var galaxy = false
    private var animated = false
    private weak var source: NSImageView?
    private var sparkleLayer = CALayer()

    override init(_ radius: CGFloat = 0) {
        super.init(radius)
        setAccessibilityElement(false)
        isHidden = true
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(motionChanged),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    @objc private func motionChanged() {
        show(state, source:source, galaxy:galaxy, transition:false)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        motionChanged()
    }
    func show(_ next: AgentActivity, source: NSImageView? = nil, galaxy: Bool = false, transition: Bool = true) {
        let animate = PrismMotion.enabled && window != nil
        guard next != state || self.galaxy != galaxy || animate != animated || self.source !== source else { return }
        let changed = state != next
        let wasBusy = state == .working
        let morph = animate && transition && changed && source != nil
        state = next
        self.galaxy = galaxy
        self.source = source
        animated = animate
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        sparkleLayer.removeFromSuperlayer()
        sparkleLayer = CALayer()
        sparkleLayer.bounds = CGRect(x:0,y:0,width:galaxy ? 58 : 20,height:galaxy ? 38 : 20)
        sparkleLayer.anchorPoint = .zero
        layer?.addSublayer(sparkleLayer)
        isHidden = next == .idle
        if let source {
            source.wantsLayer = true
            source.layer?.removeAnimation(forKey:"prism.glyph")
            source.alphaValue = next == .working ? 0 : 1
            if morph && (wasBusy || next == .working) {
                fade(source.layer, from:wasBusy ? 0 : 1,to:wasBusy ? 1 : 0,duration:0.21,key:"prism.glyph")
            }
        }
        if galaxy {
            if next == .working { makeGalaxy() }
            return
        }
        switch next {
        case .working:
            makeStars(morph)
        case .waiting, .offline:
            let ring = shape(CGPath(ellipseIn:CGRect(x:6.25,y:6.25,width:7.5,height:7.5),transform:nil),fill:nil)
            ring.strokeColor = NSColor.white.cgColor
            ring.lineWidth = next == .waiting ? 1.2 : 1
            if next == .offline { ring.lineDashPattern = [2,2]; ring.opacity = 0.67 }
            else if animate { oscillate(ring,"opacity",1,0.43,1.22) }
        case .failed:
            let path = CGMutablePath()
            path.addRoundedRect(in:CGRect(x:9,y:4.5,width:2,height:7),cornerWidth:1,cornerHeight:1)
            path.addEllipse(in:CGRect(x:8.9,y:13,width:2.2,height:2.2))
            _ = shape(path,fill:NSColor(srgbRed:1,green:0.52,blue:0.52,alpha:1))
        case .idle, .reply: break // Replies use the existing unread dot.
        }
    }

    private func shape(_ path:CGPath, fill:NSColor? = .white) -> CAShapeLayer {
        let result = CAShapeLayer()
        result.path = path
        result.fillColor = fill?.cgColor
        result.contentsScale = window?.backingScaleFactor ?? 2
        sparkleLayer.addSublayer(result)
        return result
    }
    private func star(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat) -> CAShapeLayer {
        let path = CGMutablePath()
        path.move(to:CGPoint(x:0,y:-r))
        path.addCurve(to:CGPoint(x:r,y:0),control1:CGPoint(x:0.09*r,y:-0.27*r),control2:CGPoint(x:0.2*r,y:-0.08*r))
        path.addCurve(to:CGPoint(x:0,y:r),control1:CGPoint(x:0.2*r,y:0.08*r),control2:CGPoint(x:0.09*r,y:0.27*r))
        path.addCurve(to:CGPoint(x:-r,y:0),control1:CGPoint(x:-0.09*r,y:0.27*r),control2:CGPoint(x:-0.2*r,y:0.08*r))
        path.addCurve(to:CGPoint(x:0,y:-r),control1:CGPoint(x:-0.2*r,y:-0.08*r),control2:CGPoint(x:-0.09*r,y:-0.27*r))
        path.closeSubpath()
        let item = shape(path)
        item.position = CGPoint(x:x,y:y)
        return item
    }
    private func oscillate(_ target:CALayer,_ path:String,_ from:Double,_ to:Double,_ duration:Double) {
        let a = CABasicAnimation(keyPath:path)
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
        target.add(a,forKey:path)
    }
    private func fade(_ target:CALayer?,from:Double,to:Double,duration:Double,key:String) {
        let a = CABasicAnimation(keyPath:"opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        target?.add(a,forKey:key)
    }
    private func makeStars(_ morph:Bool) {
        let centers = [CGPoint(x:5.3,y:11.7),CGPoint(x:12.3,y:5.4),CGPoint(x:15.1,y:13.8)]
        let lines = CGMutablePath()
        lines.addLines(between:centers)
        let join = shape(lines,fill:nil)
        join.strokeColor = NSColor.white.withAlphaComponent(0.24).cgColor
        join.lineWidth = 0.55
        if morph { fade(join,from:0,to:1,duration:0.47,key:"links") }
        for (i,p) in centers.enumerated() {
            let light = star(p.x,p.y,[5.0,3.9,3.1][i])
            guard animated else {continue}
            oscillate(light,"transform.scale",i == 1 ? 0.67 : 1.03,i == 1 ? 1.1 : 0.72,1.04+Double(i)*0.18)
            if morph {
                let appear = CABasicAnimation(keyPath:"position")
                appear.fromValue = NSValue(point:CGPoint(x:10,y:10))
                appear.toValue = NSValue(point:p)
                appear.duration = 0.44
                appear.timingFunction = CAMediaTimingFunction(name:.easeOut)
                light.add(appear,forKey:"form")
                fade(light,from:0,to:1,duration:0.4,key:"in")
            }
        }
        if morph { scatter(centers) }
    }
    // Sample the actual glyph once on transition, never on a frame timer.
    private func scatter(_ centers:[CGPoint]) {
        guard let cg = source?.image?.cgImage(forProposedRect:nil,context:nil,hints:nil),
              let bitmap = CGContext(data:nil,width:12,height:12,bitsPerComponent:8,bytesPerRow:48,
                         space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        bitmap.draw(cg,in:CGRect(x:0,y:0,width:12,height:12))
        guard let pixels = bitmap.data?.assumingMemoryBound(to:UInt8.self) else { return }
        let dust = CALayer()
        sparkleLayer.addSublayer(dust)
        var n = 0
        for i in stride(from:0,to:144,by:3) where pixels[i*4+3] > 64 && n < 20 {
            let start = CGPoint(x:4.5+CGFloat(i%12),y:4.5+CGFloat(i/12))
            let end = centers[n%3]
            let dot = CALayer()
            dot.backgroundColor = NSColor.white.cgColor
            dot.bounds = CGRect(x:0,y:0,width:0.85,height:0.85)
            dot.opacity = 0
            dust.addSublayer(dot)
            let path = CGMutablePath()
            path.move(to:start)
            path.addQuadCurve(to:end,control:CGPoint(x:start.x+CGFloat(n%7-3),y:start.y+CGFloat(n%5-3)))
            let move = CAKeyframeAnimation(keyPath:"position")
            move.path = path
            move.duration = 0.42
            dot.add(move,forKey:"rise")
            fade(dot,from:0.86,to:0,duration:0.42,key:"out")
            n += 1
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.46) { [weak dust] in dust?.removeFromSuperlayer() }
    }
    private func makeGalaxy() {
        let ring = CGPath(ellipseIn:CGRect(x:5,y:11,width:48,height:16),transform:nil)
        let transform = CGAffineTransform(translationX:29,y:19).rotated(by:-0.42).translatedBy(x:-29,y:-19)
        for i in 0..<36 {
            let u = CGFloat(i)*2.39996
            let radius = 0.76 + 0.22 * cos(7*u)
            let p = CGPoint(x:29+24*radius*cos(u),y:19+8*radius*sin(u)).applying(transform)
            let size: CGFloat = i % 4 == 0 ? 1.1 : 0.72
            let grain = shape(CGPath(ellipseIn:CGRect(x:p.x,y:p.y,width:size,height:size),transform:nil))
            grain.opacity = Float(0.25 + 0.43 * abs(sin(3*u)))
        }
        var t = transform
        for i in 0...1 {
            let p = CGPoint(x:i == 0 ? 5 : 53,y:19).applying(transform)
            let light = star(p.x,p.y,2.15)
            guard animated else {continue}
            let motion = CAKeyframeAnimation(keyPath:"position")
            motion.path = ring.copy(using:&t)
            motion.calculationMode = .paced
            motion.duration = 8.5
            motion.timeOffset = Double(i)*4.25
            motion.repeatCount = .infinity
            light.add(motion,forKey:"orbit")
        }
    }
}
