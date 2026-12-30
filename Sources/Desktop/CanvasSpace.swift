import CoreGraphics
import Foundation

// World units are native terminal points. Only the camera moves during
// magnification, so neither the character grid nor a PTY changes size.
struct CanvasCamera: Equatable, Codable {
    var center: CGPoint = .zero
    var scale: CGFloat = 1
    func point(_ world: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x:size.width/2 + (world.x-center.x)*scale,
                y:size.height/2 + (world.y-center.y)*scale)
    }
    func world(_ pixel: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x:center.x + (pixel.x-size.width/2)/scale,
                y:center.y + (pixel.y-size.height/2)/scale)
    }
    func zoom(to value: CGFloat, around pixel: CGPoint, in size: CGSize) -> Self {
        guard value.isFinite else { return self }
        let anchor = world(pixel,in:size)
        var next = self
        next.scale = min(2,max(0.015,value))
        let displaced = next.world(pixel,in:size)
        next.center.x += anchor.x-displaced.x
        next.center.y += anchor.y-displaced.y
        return next
    }
    func translated(by delta: CGPoint) -> Self {
        Self(center:CGPoint(x:center.x-delta.x/scale,y:center.y-delta.y/scale),scale:scale)
    }
    func towards(_ end: Self, _ fraction: CGFloat) -> Self {
        if fraction >= 1 { return end }
        if fraction <= 0 { return self }
        let a = scale*(1-fraction), b = end.scale*fraction
        return Self(center:CGPoint(x:(a*center.x+b*end.center.x)/(a+b),
                                   y:(a*center.y+b*end.center.y)/(a+b)),scale:a+b)
    }
}

struct CanvasTile: Equatable, Codable {
    var name:String?
    let id: UUID
    var rect: CGRect
    var board: Board
    init(_ rect:CGRect, ids:[UUID]) {
        id = UUID()
        self.rect = rect
        board = Board(ids)
    }
    var minimum:CGSize {
        let frames = board.frames(rect.size)
        let sx = frames.map { 218/max(1,$0.1.width) }.max() ?? 1
        let sy = frames.map { 132/max(1,$0.1.height) }.max() ?? 1
        return CGSize(width:max(286,ceil(rect.width*sx)),height:max(166,ceil(rect.height*sy)))
    }
    var cells: [(UUID,CGRect)] {
        board.frames(rect.size).map { ($0.0,$0.1.offsetBy(dx:rect.minX,dy:rect.minY)) }
    }
}

struct CanvasEdges: OptionSet {
    let rawValue: Int
    static let left = Self(rawValue:1), right = Self(rawValue:2)
    static let top = Self(rawValue:4), bottom = Self(rawValue:8)
    func resize(_ original: CGRect, delta:CGPoint, minimum:CGSize) -> CGRect {
        var rect = original
        let w = max(minimum.width,min(4096,original.width + (contains(.left) ? -delta.x : delta.x)))
        let h = max(minimum.height,min(3000,original.height + (contains(.top) ? -delta.y : delta.y)))
        if contains(.left) || contains(.right) { rect.size.width = w }
        if contains(.top) || contains(.bottom) { rect.size.height = h }
        if contains(.left) { rect.origin.x = original.maxX-w }
        if contains(.top) { rect.origin.y = original.maxY-h }
        return rect.integral
    }
}

// Each tile owns an independent Board. No Project.board is edited here.
// Z order is back to front. Selection always refers to stable tile IDs.
struct CanvasSpace: Equatable, Codable {
    var tiles: [CanvasTile] = []
    var selection: Set<UUID> = []
    var camera = CanvasCamera()
    var members: [UUID] { tiles.flatMap(\.board.order) }
    var selected: [CanvasTile] { tiles.filter { selection.contains($0.id) } }
    var canGroup: Bool { selection.count > 1 && selected.flatMap(\.board.order).count <= Board.capacity }
    var canUngroup: Bool { selected.contains { $0.board.order.count > 1 } }
    func tile(_ key:UUID) -> CanvasTile? { tiles.first { $0.id == key } }
    func owner(_ pane:UUID) -> CanvasTile? { tiles.first { $0.board.order.contains(pane) } }

    init(pins:[UUID] = []) {
        // Start with independent objects. Only pinned sessions participate.
        for (i,id) in pins.enumerated() {
            let r: CGRect
            switch i {
            case 0: r = CGRect(x:0,y:0,width:808,height:804)
            case 1: r = CGRect(x:880,y:0,width:636,height:366)
            case 2: r = CGRect(x:880,y:438,width:636,height:366)
            default:
                let column = (i-3)%2, row = (i-3)/2
                r = CGRect(x:column*808,y:900+row*540,width:732,height:452)
            }
            tiles.append(CanvasTile(r,ids:[id]))
        }
    }
    func frame(_ tile:CanvasTile,in size:CGSize) -> CGRect {
        let point = camera.point(tile.rect.origin,in:size)
        return CGRect(origin:point,size:CGSize(width:tile.rect.width*camera.scale,height:tile.rect.height*camera.scale))
    }
    func fitted(in size:CGSize, only keys:Set<UUID> = [], limit:CGFloat = 1) -> CanvasCamera {
        let box = tiles.filter { keys.isEmpty || keys.contains($0.id) }.reduce(CGRect.null) { $0.union($1.rect) }
        guard !box.isNull else { return CanvasCamera() }
        let z = max(0.015,min(limit, max(1,size.width-92)/box.width, max(1,size.height-112)/box.height))
        return CanvasCamera(center:CGPoint(x:box.midX,y:box.midY-12/z),scale:z)
    }
    func hit(_ p:CGPoint, in size:CGSize) -> CanvasTile? {
        tiles.reversed().first {
            var r = frame($0,in:size)
            r.origin.y -= 27
            r.size.height += 27
            return r.insetBy(dx:-5,dy:-5).contains(p)
        }
    }
    func marquee(_ box:CGRect,in size:CGSize) -> Set<UUID> {
        Set(tiles.filter { box.intersects(frame($0,in:size)) }.map(\.id))
    }
    mutating func raiseSelection() {
        tiles = tiles.filter { !selection.contains($0.id) } + selected
    }
    mutating func edit(_ key:UUID, _ block:(inout CanvasTile) -> Void) {
        if let index = tiles.firstIndex(where: { $0.id == key }) { block(&tiles[index]) }
    }
    mutating func moveSelected(_ delta:CGPoint, snap:Bool) {
        var dx = delta.x, dy = delta.y
        if snap, let ref = selected.last?.rect {
            let v = ref.offsetBy(dx:dx,dy:dy)
            var tx = 6/camera.scale, ty = tx
            for tile in tiles where !selection.contains(tile.id) {
                let other = tile.rect
                for gap in [other.minX-v.minX,other.maxX-v.maxX,other.midX-v.midX] where abs(gap) < tx {
                    dx = delta.x+gap; tx = abs(gap)
                }
                for gap in [other.minY-v.minY,other.maxY-v.maxY,other.midY-v.midY] where abs(gap) < ty {
                    dy = delta.y+gap; ty = abs(gap)
                }
            }
        }
        for i in tiles.indices where selection.contains(tiles[i].id) {
            tiles[i].rect = tiles[i].rect.offsetBy(dx:dx,dy:dy)
        }
    }
    mutating func group(focus:UUID?) {
        guard canGroup else { return }
        let ordered = selected.sorted {
            if $0.rect.minX == $1.rect.minX { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }
        var rect = ordered.reduce(CGRect.null) { $0.union($1.rect) }.integral
        let ids = ordered.flatMap(\.board.order)
        rect.size.width = min(4096,max(540,rect.width))
        rect.size.height = min(3000,max(340,rect.height))
        var tile = CanvasTile(rect,ids:ids)
        let minSize = tile.minimum
        tile.rect.size.width = min(4096,max(minSize.width,tile.rect.width))
        tile.rect.size.height = min(3000,max(minSize.height,tile.rect.height))
        if let focus { tile.board.select(focus) }
        tiles.removeAll { selection.contains($0.id) }
        tiles.append(tile)
        selection = [tile.id]
    }
    mutating func ungroup() {
        let split = selected.filter { $0.board.order.count > 1 }
        for tile in split {
            tiles.removeAll { $0.id == tile.id }
            selection.remove(tile.id)
            for (id,cell) in tile.cells {
                // Leave enough space for the individual headers.
                let rect = cell.insetBy(dx:9/camera.scale,dy:18/camera.scale)
                let item = CanvasTile(rect.width >= 230 && rect.height >= 148 ? rect.integral : cell,ids:[id])
                tiles.append(item)
                selection.insert(item.id)
            }
        }
    }
    mutating func remove(_ id:UUID) {
        guard let part = owner(id) else { return }
        if part.board.order.count == 1 {
            tiles.removeAll { $0.id == part.id }
            selection.remove(part.id)
        } else {
            edit(part.id) { $0.board.remove(id) }
        }
    }
    mutating func pullOut(_ id:UUID, at point:CGPoint) {
        guard let tile = owner(id), tile.board.order.count > 1,
              let cell = tile.cells.first(where:{ $0.0 == id })?.1 else { return }
        remove(id)
        let w = max(320,cell.width), h = max(200,cell.height)
        let lifted = CanvasTile(CGRect(x:point.x-w/2,y:point.y-24,width:w,height:h),ids:[id])
        tiles.append(lifted)
        selection = [lifted.id]
    }
    // Pick the nearest open slot in two dimensions. Existing tiles stay
    // exactly where the user put them, even when a whole team arrives at once.
    private func firstFreeFrame(near start:CGRect?,worker:Bool) -> CGRect {
        guard let start else {
            return CGRect(x:camera.center.x-330,y:camera.center.y-206,width:660,height:412)
        }
        let anchor = CGPoint(x:worker ? start.maxX+60 : start.minX,y:start.minY)
        var best: CGRect?
        var score = CGFloat.infinity
        func consider(_ x:CGFloat,_ y:CGFloat) {
            if x < anchor.x || y < anchor.y {return}
            let dx = (x-anchor.x)/720, dy = (y-anchor.y)/502
            let cost = max(dx,dy) + 0.01 * (dx+dy)
            guard cost < score else {return}
            let r = CGRect(x:x,y:y,width:660,height:412)
            let buffered = r.insetBy(dx:-42,dy:-68)
            guard !tiles.contains(where:{$0.rect.intersects(buffered)}) else {return}
            score = cost
            best = r
        }
        consider(anchor.x,anchor.y)
        for tile in tiles {
            let r = tile.rect
            consider(r.maxX+60,r.minY)
            consider(r.minX,r.maxY+90)
            consider(r.maxX+60,anchor.y)
            consider(anchor.x,r.maxY+90)
        }
        return best ?? CGRect(x:anchor.x,y:(tiles.map { $0.rect.maxY }.max() ?? start.maxY)+90,width:660,height:412)
    }
    // Reconcile membership without reflowing existing tiles or moving the camera.
    mutating func sync(pins:[UUID], workers:[(id:UUID, leader:UUID?)]) {
        let allowed = Set(pins + workers.map(\.id))
        for id in members where !allowed.contains(id) { remove(id) }
        for item in pins.map({ (id:$0,leader:UUID?.none) }) + workers where owner(item.id) == nil {
            let leader = item.leader.flatMap { owner($0)?.rect }
            let start = leader ?? tiles.first?.rect
            let newFrame = firstFreeFrame(near:start,worker:leader != nil)
            tiles.append(CanvasTile(newFrame,ids:[item.id]))
        }
    }
}
