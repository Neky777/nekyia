import AppKit

struct CanvasGuide:Equatable {
    var a:CGPoint
    var b:CGPoint
}
struct CanvasBadge {
    let frame:CGRect
    let title:String
    let target:UUID
    let isNew:Bool
}
extension CanvasSpace {
    func alignmentGuides() -> [CanvasGuide] {
        guard let a = selected.last?.rect else {return []}
        var guides:[CanvasGuide] = []
        for tile in tiles where !selection.contains(tile.id) {
            let b = tile.rect
            for (x,y) in [(a.minX,b.minX),(a.midX,b.midX),(a.maxX,b.maxX)] where abs(x-y)<0.01 {
                guides.append(CanvasGuide(a:CGPoint(x:x,y:min(a.minY,b.minY)),b:CGPoint(x:x,y:max(a.maxY,b.maxY))))
            }
            for (y,x) in [(a.minY,b.minY),(a.midY,b.midY),(a.maxY,b.maxY)] where abs(y-x)<0.01 {
                guides.append(CanvasGuide(a:CGPoint(x:min(a.minX,b.minX),y:y),b:CGPoint(x:max(a.maxX,b.maxX),y:y)))
            }
            if guides.count > 9 {break}
        }
        return guides
    }
    func cellFrames(in size:CGSize) -> [UUID:CGRect] {
        var result = [UUID:CGRect]()
        for tile in tiles {
            for (id,rect) in tile.cells {
                result[id] = CGRect(origin:camera.point(rect.origin,in:size),size:CGSize(width:rect.width*camera.scale,height:rect.height*camera.scale))
            }
        }
        return result
    }
    func edges(in size:CGSize,workers:[UUID],new:Set<UUID>) -> [CanvasBadge] {
        let b = CGRect(origin:.zero,size:size)
        guard b.width > 140,b.height > 100,!workers.isEmpty else {return []}
        let cells = cellFrames(in:size)
        var order = [Int]()
        var groups = [Int:[UUID]]()
        for id in workers {
            guard let r = cells[id], !b.intersects(r) else {continue}
            let side = r.minX > b.maxX ? 0 : r.maxX <= 0 ? 1 : r.minY > b.maxY ? 2 : 3
            if groups[side] == nil {order.append(side)}
            groups[side,default:[]].append(id)
        }
        return order.compactMap { side in
            guard let ids = groups[side],let first = ids.first else {return nil}
            let fresh = ids.first(where:new.contains)
            let label = ["→","←","↓","↑"][side] + "  " + (ids.count == 1 ? L("Исполнитель", "Worker") : L("За краем · \(ids.count)", "Offscreen · \(ids.count)"))
            let left:CGFloat = side == 0 ? b.maxX-137 : side == 1 ? 9 : b.midX-64
            let top:CGFloat = side == 2 ? b.maxY-37 : side == 3 ? 9 : b.midY-14
            return CanvasBadge(frame:CGRect(x:left,y:top,width:128,height:28),title:label,target:fresh ?? first,isNew:fresh != nil)
        }
    }
}
extension CanvasLab {
    func returnToPrevious() {
        if gridID != nil {leaveGrid();return}
        if let old = backCamera {backCamera = nil;fly(old)}
    }
    func showRelations(_ enabled:Bool) {
        guard enabled != showLinks else {return}
        showLinks = enabled
        if onDesk {overlay.update(self); overlay.needsDisplay = true; refreshBar()}
    }
}
extension CanvasOverlay {
    func badge(at p:CGPoint) -> UUID? {badges.first { $0.frame.contains(p) }?.target}
    func update(_ lab:CanvasLab) {
        let space = lab.presentation, size = lab.bounds.size
        strokes = lab.guides.map { CanvasGuide(a:space.camera.point($0.a,in:size),b:space.camera.point($0.b,in:size)) }
        let workers = lab.workerIDs
        let ids = workers.map(\.id)
        if !ids.isEmpty {
            let cells = space.cellFrames(in:size)
            let offscreen = Set(ids.filter { id in cells[id].map { !lab.bounds.intersects($0) } ?? false })
            unseen = unseen.union(Set(ids).subtracting(lastIDs)).intersection(offscreen)
            badges = space.edges(in:size,workers:ids,new:unseen)
            links = lab.showLinks ? workers.compactMap { worker in
                guard let lead = lab.host.canvasLeader(worker.project),let a = cells[lead],let b = cells[worker.id] else {return nil}
                func edge(_ rect:CGRect,_ target:CGPoint) -> CGPoint {
                    let dx = target.x-rect.midX,dy = target.y-rect.midY
                    let inset = min(12,rect.width*0.1,rect.height*0.1)
                    let t = min(0.5,(rect.width/2-inset)/max(0.01,abs(dx)),(rect.height/2-inset)/max(0.01,abs(dy)))
                    return CGPoint(x:rect.midX+t*dx,y:rect.midY+t*dy)
                }
                return CanvasGuide(a:edge(a,b.centerPoint),b:edge(b,a.centerPoint))
            } : []
        } else { badges = []; links = []; unseen.removeAll() }
        lastIDs = Set(ids)
    }
    func drawDetails() {
        for guide in strokes {
            let path = NSBezierPath()
            path.lineWidth = 0.8
            path.move(to:guide.a)
            path.line(to:guide.b)
            NSColor.white.withAlphaComponent(0.64).setStroke()
            path.stroke()
        }
        for link in links {
            let a=link.a,b=link.b
            let horizontal = abs(a.x-b.x) > abs(a.y-b.y)
            let x=(a.x+b.x)/2,y=(a.y+b.y)/2
            let c1 = horizontal ? CGPoint(x:x,y:a.y) : CGPoint(x:a.x,y:y)
            let c2 = horizontal ? CGPoint(x:x,y:b.y) : CGPoint(x:b.x,y:y)
            let path = NSBezierPath()
            path.move(to:a)
            path.curve(to:b,controlPoint1:c1,controlPoint2:c2)
            NSColor.black.withAlphaComponent(0.8).setStroke()
            path.lineWidth = 3
            path.stroke()
            NSColor.white.withAlphaComponent(0.87).setStroke()
            path.lineWidth = 1
            path.stroke()
            NSColor.white.setFill()
            NSBezierPath(ovalIn:CGRect(x:a.x-4,y:a.y-4,width:8,height:8)).fill()
            NSBezierPath(ovalIn:CGRect(x:b.x-2.5,y:b.y-2.5,width:5,height:5)).fill()
        }
        for badge in badges {
            let area = badge.frame
            let path = NSBezierPath(roundedRect:area,xRadius:7,yRadius:7)
            NSColor(white:0.11,alpha:0.97).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.25).setStroke()
            path.lineWidth = 0.7
            path.stroke()
            let text = badge.title as NSString
            let props:[NSAttributedString.Key:Any] = [.font:Prism.font(11.5,.medium),.foregroundColor:NSColor.white]
            text.draw(at:CGPoint(x:area.midX-text.size(withAttributes:props).width/2,y:area.midY-7),withAttributes:props)
            if badge.isNew {
                NSColor.white.setFill()
                NSBezierPath(ovalIn:CGRect(x:area.maxX-10,y:area.minY+5,width:4,height:4)).fill()
            }
        }
    }
}
