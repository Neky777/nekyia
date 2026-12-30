import AppKit

struct CanvasObject: Codable, Equatable {
    enum Kind:String,Codable { case files, editor, git, web
        var title:String {
            switch self {
            case .files:return L("Файлы", "Files")
            case .editor:return L("Редактор", "Editor")
            case .git:return "Git Diff"
            case .web:return L("Браузер", "Browser")
            }
        }
        var size:CGSize {
            switch self {
            case .files:return CGSize(width:382,height:620)
            case .editor:return CGSize(width:790,height:620)
            case .git:return CGSize(width:902,height:620)
            case .web:return CGSize(width:1024,height:680)
            }
        }
    }
    let kind:Kind
    let project:UUID
    var path:String? = nil
    var valid:Bool {
        if kind != .editor { return path == nil }
        guard let path,!path.isEmpty,path.utf8.count < 4096,!path.hasPrefix("/"),
              path.rangeOfCharacter(from:.controlCharacters) == nil else { return false }
        return path.components(separatedBy:"/").allSatisfy { !["",".",".."].contains($0) }
    }
}

// Only spatial metadata is durable. The workspace remains the sole authority
// for terminal IDs, project ownership and the active desktop.
struct CanvasDocument: Codable, Equatable {
    var version = 1
    var enabled = true
    var space:CanvasSpace
    var gridID:UUID?
    var tools:[UUID:CanvasObject] = [:]
    init(_ space:CanvasSpace) { self.space = space }
    var valid:Bool {
        let camera = space.camera
        func regular(_ n:CGFloat) -> Bool { n.isFinite && abs(n) < 10_000_000 }
        guard version == 1, regular(camera.center.x),regular(camera.center.y),
              (0.015...2).contains(camera.scale),space.tiles.count <= 256,
              tools.count <= 48, tools.values.allSatisfy(\.valid) else {return false}
        let ids = Set(space.tiles.map(\.id))
        guard ids.count == space.tiles.count,space.selection.isSubset(of:ids) else {return false}
        if let gridID, space.selection != [gridID] || (space.tile(gridID)?.board.order.count ?? 0) < 2 {return false}
        var objects = Set<UUID>()
        for tile in space.tiles {
            let r = tile.rect
            guard (tile.name?.count ?? 0) <= 64,regular(r.origin.x),regular(r.origin.y),
                  (1...10000).contains(r.size.width),(1...10000).contains(r.size.height),
                  !tile.board.order.isEmpty, tile.board.order.count <= 512,
                  tile.board.zoom == nil,tile.board.hidden.isEmpty,tile.board.validGrid else {return false}
            for id in tile.board.order where !objects.insert(id).inserted {return false}
        }
        return Set(tools.keys).isSubset(of:objects)
    }
    static func migrate(_ desk:NamedDesk, viewport:CGSize) -> Self {
        var space = CanvasSpace()
        var board = desk.board
        for id in board.hidden { board.select(id) }
        if let selected = desk.board.focus { board.select(selected) }
        if let zoom = board.zoom { board.expand(zoom) }
        if !board.order.isEmpty && board.validGrid && Set(board.order) == Set(desk.pins) {
            let dimensions = CGSize(width:max(560,viewport.width-92),height:max(340,viewport.height-112))
            var tile = CanvasTile(CGRect(origin:.zero,size:dimensions),ids:board.order)
            tile.board = board
            let minSize = tile.minimum
            tile.rect.size = CGSize(width:min(4096,max(dimensions.width,minSize.width)),
                                    height:min(3000,max(dimensions.height,minSize.height)))
            space.tiles = [tile]
            space.selection = [tile.id]
        } else {space = CanvasSpace(pins:desk.pins)}
        space.camera = space.fitted(in:viewport)
        return Self(space)
    }
    static func read(_ key:String, defaults:UserDefaults = .standard) -> Self? {
        for k in [key,key+".verified"] {
            if let bytes = defaults.data(forKey:k),bytes.count <= 2_000_000,
               let doc = try? JSONDecoder().decode(Self.self,from:bytes),doc.valid {return doc}
        }
        return nil
    }
    func write(_ key:String, defaults:UserDefaults = .standard) {
        guard valid else {return}
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), data.count <= 2_000_000,
              defaults.data(forKey:key) != data else {return}
        if let previous = Self.read(key,defaults:defaults),let bytes = try? encoder.encode(previous) {
            defaults.set(bytes,forKey:key+".verified")
        } else {defaults.set(data,forKey:key+".verified")}
        defaults.set(data,forKey:key)
    }
}

struct CanvasHistory {
    private(set) var undo = [[CanvasTile]]()
    private(set) var redo = [[CanvasTile]]()
    mutating func record(_ before:CanvasSpace,_ after:CanvasSpace) {
        guard before.tiles != after.tiles,Set(before.members) == Set(after.members) else {return}
        undo.append(before.tiles)
        if undo.count > 60 {undo.removeFirst()}
        redo.removeAll()
    }
    mutating func restore(_ now:inout CanvasSpace,forward:Bool) -> Bool {
        guard let old = forward ? redo.popLast() : undo.popLast() else { return false }
        // Closed sessions and tools must never be resurrected by undo.
        var target = CanvasSpace()
        target.tiles = old
        let ids = Set(now.members)
        for id in target.members where !ids.contains(id) {target.remove(id)}
        let kept = Set(target.members)
        for tile in now.tiles {
            var extra = tile
            for id in tile.board.order where kept.contains(id) {extra.board.remove(id)}
            if !extra.board.order.isEmpty {
                if target.tile(extra.id) != nil {
                    extra = CanvasTile(extra.rect,ids:extra.board.order)
                }
                target.tiles.append(extra)
            }
        }
        guard Set(target.members) == ids else {return false}
        if forward {undo.append(now.tiles)} else {redo.append(now.tiles)}
        let selected = Set(now.selected.flatMap(\.board.order))
        now.tiles = target.tiles
        now.selection = Set(now.tiles.filter { !selected.isDisjoint(with:$0.board.order) }.map(\.id))
        return true
    }
}

extension Host {
    static let workerChoiceKey = "Canvas.v1.Workers"
    func saveWorkerChoices() {
        if !testing, let data = try? JSONEncoder().encode(deskWorkers) {
            UserDefaults.standard.set(data,forKey:Self.workerChoiceKey)
        }
    }
}
