import AppKit
import WorkspaceKit

// Preserve each existing split tree. A v40 desk with a single group needs
// no layout conversion. Multiple islands join along their widest separation.
extension CanvasSpace {
    mutating func consolidate() {
        guard !tiles.isEmpty else { selection = []; return }
        let preferred = selected.first?.board.focus
        func merge(_ parts:[CanvasTile]) -> CanvasTile {
            if parts.count == 1 {return parts[0]}
            let box = parts.reduce(CGRect.null) { $0.union($1.rect) }
            let vertical = box.height > box.width
            let sorted = parts.sorted {
                vertical ? $0.rect.midY < $1.rect.midY : $0.rect.midX < $1.rect.midX
            }
            let middle = sorted.count/2
            var first = merge(Array(sorted.prefix(middle)))
            let last = merge(Array(sorted.dropFirst(middle)))
            first.board.join(last.board, along:vertical ? .rows : .columns)
            first.rect = box
            return first
        }
        if tiles.count > 1 {
            var result = merge(tiles)
            if let preferred { result.board.select(preferred) }
            result.rect = CGRect(x:0,y:0,width:1200,height:800)
            tiles = [result]
        }
        selection = [tiles[0].id]
    }

    mutating func syncGrid(pins:[UUID], workers:[(id:UUID,leader:UUID?)]) {
        let allowed = Set(pins + workers.map(\.id))
        for id in members where !allowed.contains(id) { remove(id) }
        consolidate()
        let previous = tiles.first?.board.focus
        var present = Set(members)
        let additions = (pins + workers.map(\.id)).filter { present.insert($0).inserted }
        if !additions.isEmpty {
            if tiles.isEmpty {
                tiles = [CanvasTile(CGRect(x:0,y:0,width:1200,height:800),ids:additions)]
            } else {
                for id in additions { tiles[0].board.insertOnDesk(id) }
            }
            if let previous { tiles[0].board.select(previous) }
            selection = [tiles[0].id]
        }
    }
}

extension CanvasDocument {
    // A classic grid may have a newer split tree than the inactive canvas.
    mutating func prepareGrid(_ desk:NamedDesk, viewport:CGSize) {
        if !enabled {
            for id in desk.pins { space.remove(id) }
            space.tiles.insert(contentsOf:Self.migrate(desk,viewport:viewport).space.tiles,at:0)
        }
        enabled = true
        gridID = nil
        space.consolidate()
    }
}

extension CanvasLab {
    // Canvas 2 and its old isolated fixtures are kept for migration checks.
    var deskMode:Bool { !isCanvasLab && (!isStudioCheck || ["--check-prism41","--check-art"].contains(CommandLine.arguments[1])) }

    func readDesk(_ desk:NamedDesk) -> CanvasDocument {
        let k = key(desk.id)
        var doc = documents[k] ?? (host.testing ? nil :
            CanvasDocument.read(k) ?? CanvasDocument.read(legacyKey(desk.id))) ??
            CanvasDocument.migrate(desk,viewport:bounds.size)
        doc.prepareGrid(desk,viewport:bounds.size)
        return doc
    }
    func togglePane(_ id:UUID) {
        guard space.members.count > 1, space.owner(id) != nil else {return}
        expandedPane = expandedPane == id ? nil : id
        displaySpace()
        focus(id)
    }
    func dropInGrid(_ id:UUID,at p:CGPoint,finish:Bool) {
        let hit = presentation.tiles.first?.cells.first { $0.1.contains(p) }
        let zone = hit.flatMap { DropZone.at(p,in:$0.1) } ?? .right
        if !finish {
            var frame = hit?.1 ?? bounds
            switch zone {
            case .left: frame.size.width /= 2
            case .right: frame.origin.x = frame.midX; frame.size.width /= 2
            case .top: frame.size.height /= 2
            case .bottom: frame.origin.y = frame.midY; frame.size.height /= 2
            case .center: break
            }
            overlay.box = frame
            return
        }
        let previous = presentation.tiles.first
        expandedPane = nil
        let already = space.owner(id) != nil
        if !already { togglePin(id) }
        guard let key = space.owner(id)?.id else {return}
        let old = space
        if let (target,_) = hit, target != id {
            space.edit(key) { $0.board.place(id,at:zone == .center && !already ? .right : zone,of:target) }
        }
        history.record(old,space)
        focus(id)
        if let previous {settleGrid(from:previous)}
    }
}
