import AppKit

// One physical scroll sequence can commit at most one desk change. AppKit
// may stop delivering contact counts once it recognizes a two-finger scroll.
struct DeskNavigation {
    enum Result:Equatable {
        case pass, consume, track(CGFloat), settle(Int)
    }
    private var candidate = false
    private(set) var tracking = false
    private var ignoreMomentum = false
    private var x:CGFloat = 0, y:CGFloat = 0
    private var pinch:CGFloat = 0
    private var pinching = false

    mutating func scroll(dx:CGFloat,dy:CGFloat,phase:NSEvent.Phase,momentum:NSEvent.Phase,
                         precise:Bool,contacts:Int,eligible:Bool,width:CGFloat) -> Result {
        guard precise else {return .pass}
        if !momentum.isEmpty {return ignoreMomentum ? .consume : .pass}
        if phase.contains(.began) {
            candidate = eligible && contacts <= 2
            x = 0; y = 0; tracking = false; ignoreMomentum = false
        }
        guard candidate else {return .pass}
        if contacts > 2 || phase.contains(.cancelled) {
            candidate = false
            defer {tracking = false}
            return tracking ? .settle(0) : .pass
        }
        x += dx; y += dy
        if !tracking && abs(y) >= 3 && abs(y) >= abs(x) {
            candidate = false
            return .pass
        }
        if !tracking && abs(x) > 5 && abs(x) > abs(y)*1.35 {
            tracking = true
            ignoreMomentum = true
        }
        if phase.contains(.ended) {
            candidate = false
            defer {tracking = false}
            guard tracking else {return .pass}
            let threshold = max(54,min(126,width*0.12))
            return .settle(abs(x) >= threshold ? (x < 0 ? 1 : -1) : 0)
        }
        guard tracking else {return abs(dx) > abs(dy) ? .consume : .pass}
        return .track(max(-1,min(1,x/max(width*0.65,1))))
    }

    mutating func scale(_ delta:CGFloat,phase:NSEvent.Phase,contacts:Int,showing:Bool) -> Bool {
        if phase.contains(.began) {pinch = 0; pinching = true}
        if contacts > 2 || phase.contains(.cancelled) {pinching = false}
        guard pinching else {return false}
        pinch += delta
        if phase.contains(.ended) {pinching = false}
        guard showing ? pinch >= 0.10 : pinch <= -0.10 else {return false}
        pinching = false
        return true
    }
}

extension CanvasLab {
    func toggleSwitcher() {
        if !onDesk {host.show(.personal,animate:false)}
        if switcher.showing {switcher.dismiss()}
        else if drag == nil {switcher.present()}
    }

    func goToDesk(_ id:UUID, animated:Bool = true) {
        switcher.dismiss()
        if host.workspace.switchDesk(id) || !onDesk {host.show(.personal,animate:animated)}
    }

    func adjacent(_ step:Int) -> NamedDesk? {
        let desks = host.workspace.orderedDesks
        guard step != 0,let i = desks.firstIndex(where:{$0.id == host.workspace.desk.id}),
              desks.indices.contains(i+step) else {return nil}
        return desks[i+step]
    }

    func navigate(_ event:NSEvent) -> Bool {
        let point = convert(event.locationInWindow,from:nil)
        let contacts = host.window.prismInput.contacts.count
        let options = host.options
        if event.type == .magnify,drag == nil,options.deskPinch,bounds.contains(point) {
            guard contacts <= 2 else {
                _ = navigation.scale(0,phase:.cancelled,contacts:contacts,showing:switcher.showing)
                return false
            }
            if navigation.scale(event.magnification,phase:event.phase,contacts:contacts,showing:switcher.showing) {
                toggleSwitcher()
            }
            return true
        }
        if switcher.showing {
            switch event.type {
            case .keyDown: return switcher.key(event)
            // Keep the entire drag with the overview, even when it crosses
            // WebKit content, splitters or the frame of a different pane.
            case .leftMouseDown:
                guard bounds.contains(point) else {switcher.dismiss();return false}
                switcher.mouseDown(with:event)
                return true
            case .leftMouseDragged:
                switcher.mouseDragged(with:event)
                return true
            case .leftMouseUp:
                switcher.mouseUp(with:event)
                return true
            case .rightMouseDown,.otherMouseDown:
                if !bounds.contains(point) {switcher.dismiss();return false}
                return true
            default: return false
            }
        }
        guard event.type == .scrollWheel else {return false}
        let flags = event.modifierFlags.intersection([.option,.shift,.command,.control])
        let above = bar.bounds.contains(bar.convert(event.locationInWindow,from:nil))
        let eligible = (flags == [.option] && options.deskOptionSwipe && (above || bounds.contains(point))) ||
                       (flags.isEmpty && options.deskBarSwipe && above)
        let result = navigation.scroll(dx:event.scrollingDeltaX,dy:event.scrollingDeltaY,phase:event.phase,
            momentum:event.momentumPhase,precise:event.hasPreciseScrollingDeltas,contacts:contacts,
            eligible:eligible && drag == nil && host.workspace.desks.count > 1,width:bounds.width)
        switch result {
        case .pass:return false
        case .consume:break
        case .track(let x):switcher.track(x)
        case .settle(let step):switcher.settle(step)
        }
        return true
    }
}
