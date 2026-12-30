import AppKit
import QuartzCore
import WorkspaceKit

/// All model geometry is committed before a transition. Only the presentation
/// layer moves. Never resize a PTY or forward a click from a completion block.
@MainActor
enum PrismMotion {
    static var enabled: Bool {
        isPrism && !isCanvasLab && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !testReducedMotion && !Quartet.current.reduceMotion
    }
    private static let testReducedMotion = (isStudioCheck || CommandLine.arguments.dropFirst().first == "--check-prism") &&
        ProcessInfo.processInfo.environment["NEKYIA_CHECK_REDUCE_MOTION"] == "1"
    static let shiftKey = "prism.shift"
    static let fadeKey = "prism.fade"
    static let jointName = "prism.joints"
    static let exitName = "prism.sidebarExit"

    private static func animate(_ layer: CALayer, _ path: String, _ key: String,
                                _ from: Any, _ to: Any, _ seconds: CFTimeInterval,
                                additive: Bool = false) {
        let animation = CABasicAnimation(keyPath:path)
        animation.fromValue = from
        animation.toValue = to
        animation.isAdditive = additive
        animation.duration = seconds
        animation.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.78,0.22,1)
        layer.add(animation,forKey:key)
    }

    static func shift(_ view:NSView, dx:CGFloat = 0, dy:CGFloat = 0, duration:Double = 0.14) {
        guard let layer = view.layer else {return}
        layer.removeAnimation(forKey:shiftKey)
        guard enabled, dx != 0 || dy != 0 else {return}
        animate(layer,"position",shiftKey,NSValue(point:CGPoint(x:dx,y:dy)),
                NSValue(point:.zero),duration,additive:true)
    }

    static func appear(_ view:NSView?, from alpha:Float = 0.38, duration:Double = 0.11) {
        guard let layer = view?.layer else {return}
        layer.removeAnimation(forKey:fadeKey)
        guard enabled else {return}
        animate(layer,"opacity",fadeKey,alpha,layer.opacity,duration)
    }

    static func fill(_ view:NSView, _ color:NSColor) {
        guard let layer = view.layer else {return}
        let next = color.cgColor
        guard layer.backgroundColor != next else {return}
        let previous = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        layer.backgroundColor = next
        layer.removeAnimation(forKey:"prism.fill")
        guard let previous, view.window != nil, enabled else {return}
        animate(layer,"backgroundColor","prism.fill",previous,next,0.10)
    }

    static func press(_ view:NSView) {
        guard let layer = view.layer, enabled else {return}
        let tap = CAKeyframeAnimation(keyPath:"transform.scale")
        tap.values = [1.0,0.96,1.0]
        tap.keyTimes = [0,0.42,1]
        tap.duration = 0.09
        layer.add(tap,forKey:"prism.press")
    }

    static func turn(_ image:NSImageView, opening:Bool) {
        guard enabled else {return}
        image.wantsLayer = true
        guard let layer = image.layer else {return}
        let turn = CABasicAnimation(keyPath:"transform.rotation")
        turn.fromValue = (opening ? -1 : 1) * Double.pi/2
        turn.toValue = 0
        turn.duration = 0.14
        turn.timingFunction = CAMediaTimingFunction(name:.easeOut)
        layer.add(turn,forKey:"prism.disclosure")
    }

    // A short settling movement for a large transfer. Never sweep a terminal
    // across unrelated panes or scale rasterized text.
    nonisolated static func displacement(from old:CGRect, to new:CGRect) -> CGPoint {
        guard old != new, !old.isEmpty, !new.isEmpty else {return .zero}
        let x = old.midX - new.midX, y = old.midY - new.midY
        let length = hypot(x,y)
        guard length > 0 else {return .zero}
        let limit = min(36,min(new.width,new.height)*0.12)
        let amount = min(length,limit)/length
        return CGPoint(x:x*amount,y:y*amount)
    }

    static func rearrange(in grid:NSView, board:Board, previous:[UUID:CGRect],
                          pane:(UUID) -> NSView?) {
        guard enabled, !previous.isEmpty else {return}
        var moved = false
        for id in board.displayed {
            guard let view = pane(id), view.superview === grid, !view.isHidden else {continue}
            guard let old = previous[id] else {continue}
            guard old != view.frame else {continue}
            let offset = displacement(from:old,to:view.frame)
            shift(view,dx:offset.x,dy:offset.y,duration:0.18)
            moved = true
        }
        if moved { accent(grid,board:board) }
    }

    private static func temporarily(_ layer:CALayer, in parent:CALayer, name:String,
                                    animation:() -> Void) {
        parent.sublayers?.filter{$0.name == name}.forEach{$0.removeFromSuperlayer()}
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak layer] in layer?.removeFromSuperlayer() }
        layer.name = name
        parent.addSublayer(layer)
        animation()
        CATransaction.commit()
    }

    private static func accent(_ grid:NSView, board:Board) {
        guard let parent = grid.layer else {return}
        let joints = PrismChrome.crossings(board.dividers(grid.bounds.size))
        guard !joints.isEmpty else {return}
        let shape = CAShapeLayer()
        shape.frame = grid.bounds
        shape.contentsScale = grid.window?.backingScaleFactor ?? 2
        let path = CGMutablePath()
        for joint in joints { path.addPath(PrismChrome.star(at:joint.center).cgPath) }
        shape.path = path
        shape.fillColor = NSColor.white.cgColor
        shape.opacity = 0
        temporarily(shape,in:parent,name:jointName) {
            animate(shape,"opacity",fadeKey,1,0,0.18)
        }
    }

    // Capture only the rail. The hidden rail stops handling input immediately.
    static func closeRail(_ rail:NSView) {
        guard enabled, !rail.isHidden, let parent = rail.superview?.layer,
              let rep = rail.bitmapImageRepForCachingDisplay(in:rail.bounds) else {return}
        rail.cacheDisplay(in:rail.bounds,to:rep)
        let exit = CALayer()
        exit.frame = rail.frame
        exit.contents = rep.cgImage
        exit.opacity = 0
        let x = (rail.layer?.presentation()?.frame.midX ?? rail.frame.midX)
        temporarily(exit,in:parent,name:exitName) {
            animate(exit,"position.x",shiftKey,x,-rail.frame.width/2,0.12)
            animate(exit,"opacity",fadeKey,1,0,0.12)
        }
    }
}
