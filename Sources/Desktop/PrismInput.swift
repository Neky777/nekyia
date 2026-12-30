import AppKit
import LabTerm

struct TrackpadContacts {
    private(set) var count = 0
    private var handoff: TimeInterval?
    mutating func update(_ active:Int, cancelled:Bool = false, observed:Int? = nil, at time:TimeInterval) {
        // AppKit may hand touch tracking to Accessibility before the third
        // finger gets a separate .began. Count contacts in that last packet.
        let last = max(count, observed ?? 0)
        handoff = cancelled && active == 0 && last == 3 ? time : nil
        count = active
    }

    func hasThree(_ event:NSEvent) -> Bool {
        matches(touch:event.subtype == .touch,at:event.timestamp)
    }

    func matches(touch:Bool,at time:TimeInterval) -> Bool {
        if count == 3 { return true }
        guard touch, let handoff else { return false }
        return (0...0.18).contains(time-handoff)
    }

    // Ignore sub-threshold jitter while a trackpad drag is being recognised.
    // No timers or extra input latency for an ordinary mouse.
    func awaitingDrag(from down:NSEvent,to event:NSEvent) -> Bool {
        guard count >= 2 || down.subtype == .touch || event.subtype == .touch else {return false}
        let a = down.locationInWindow, b = event.locationInWindow
        return hypot(a.x-b.x,a.y-b.y) < 4
    }
}

@MainActor
final class PrismInput {
    private struct Pickup {
        let pane: SessionView
        let down: NSEvent
        let inside: Bool
        var undecided: Bool
    }
    unowned let window: MainWindow
    var contacts = TrackpadContacts()
    private var press: Pickup?
    private var selecting: InputTerminal?
    private var ghost: NSImageView?
    private var eatRelease = false
    private var root: DesktopView? { window.contentView as? DesktopView }
    init(window: MainWindow) { self.window = window }

    func route(_ event:NSEvent) -> Bool {
        switch event.type {
        case .gesture:
            var seen = false, cancelled = false, active = 0, observed = 0
            for touch in event.allTouches() where touch.type == .indirect {
                seen = true
                if touch.phase == .cancelled { cancelled = true }
                if touch.isResting || touch.phase == .ended { continue }
                observed += 1
                if touch.phase.isSubset(of:.touching) { active += 1 }
            }
            if seen {
                contacts.update(active,cancelled:cancelled,observed:observed,at:event.timestamp)
            }
        case .leftMouseDown:
            eatRelease = false
            guard let root, root.stage.host != nil, !root.stage.isHidden,
                  var hit = root.hitTest(event.locationInWindow) else { return false }
            while !(hit is SessionView) {
                guard !(hit is NSButton || hit is NSScroller), let parent = hit.superview else { return false }
                hit = parent
            }
            guard let pane = hit as? SessionView, root.stage.terminal(pane.id) === pane else { return false }
            pane.term.takeMouseFocus()
            let inside = pane.term.bounds.contains(pane.term.convert(event.locationInWindow,from:nil))
            let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
            let triple = root.stage.host?.options.threeFingerMove != false && flags.isEmpty && contacts.hasThree(event)
            let reporting = inside && pane.term.reportsMouse
            let trackpad = root.stage.host?.options.threeFingerMove == true &&
                (contacts.count >= 2 || event.subtype == .touch)
            guard triple || (event.clickCount <= 1 && (flags == [.shift] || ((!reporting || trackpad) && flags.isEmpty))) else {
                return false
            }
            // Keep the original down event until the gesture has enough movement.
            press = Pickup(pane:pane, down:event, inside:inside, undecided:flags.isEmpty && !triple)
            return true
        case .leftMouseDragged:
            if let selecting { selecting.mouseDragged(with:event); return true }
            guard var pick = press else { return eatRelease }
            if pick.undecided {
                let enabled = root?.stage.host?.options.threeFingerMove == true
                if !enabled || !contacts.hasThree(event) {
                    if enabled && contacts.awaitingDrag(from:pick.down,to:event) { return true }
                    press = nil
                    if pick.inside {
                        selecting = pick.pane.term
                        pick.pane.term.mouseDown(with:pick.down)
                        pick.pane.term.mouseDragged(with:event)
                    } else { eatRelease = true }
                    return true
                }
                pick.undecided = false
                press = pick
            }
            move(pick, event.locationInWindow)
            return true
        case .leftMouseUp:
            if let term = selecting { selecting = nil; term.mouseUp(with:event); return true }
            guard let pick = press else { defer { eatRelease = false }; return eatRelease }
            press = nil
            if ghost != nil {
                let host = root?.stage.host
                host?.drag(pick.pane.id,point:event.locationInWindow)
                clearGhost(pick.pane)
                host?.drag(pick.pane.id,point:nil)
            } else if pick.inside && pick.undecided {
                pick.pane.term.mouseDown(with:pick.down)
                pick.pane.term.mouseUp(with:event)
            }
            return true
        case .keyDown where event.keyCode == 53 && press != nil:
            cancel()
            return true
        default: break
        }
        return false
    }

    private func move(_ pick:Pickup,_ point:NSPoint) {
        guard let root, let host = root.stage.host else { return }
        let down = pick.down.locationInWindow
        if ghost == nil {
            guard hypot(point.x-down.x,point.y-down.y) >= 4 else { return }
            let image = NSImageView(frame:CGRect(x:0,y:0,width:208,height:118))
            image.wantsLayer = true
            image.layer?.backgroundColor = NSColor.black.cgColor
            image.layer?.borderColor = host.paint.line.cgColor
            image.layer?.borderWidth = 1
            image.image = thumbnail(pick.pane,host.paint)
            image.imageScaling = .scaleProportionallyUpOrDown
            ghost = image
            root.addSubview(image)
            pick.pane.alphaValue = 0.37
            NSCursor.closedHand.push()
        }
        let p = root.convert(point,from:nil)
        // Keep the pointer and the predicted split visible, even at the
        // bottom/right edge of the window.
        if let ghost {
            let w = ghost.frame.width, h = ghost.frame.height
            let x = p.x+18+w <= root.bounds.maxX ? p.x+18 : p.x-18-w
            let y = p.y+16+h <= root.bounds.maxY ? p.y+16 : p.y-16-h
            ghost.setFrameOrigin(CGPoint(x:max(0,x),y:max(0,y)))
        }
        host.drag(pick.pane.id,point:point)
    }

    private func clearGhost(_ pane:SessionView) {
        if let ghost {
            pane.alphaValue = 1
            ghost.removeFromSuperview()
            self.ghost = nil
            NSCursor.pop()
        }
    }
    func cancel() {
        contacts = TrackpadContacts()
        if let pick = press {
            clearGhost(pick.pane)
            root?.stage.host?.cancelDrag()
            press = nil
            eatRelease = true
        }
        if let term = selecting {
            selecting = nil
            if let up = NSEvent.mouseEvent(with:.leftMouseUp, location:window.mouseLocationOutsideOfEventStream,
                    modifierFlags:[], timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                    context:nil,eventNumber:0,clickCount:1,pressure:0) { term.mouseUp(with:up) }
            eatRelease = true
        }
    }
}
