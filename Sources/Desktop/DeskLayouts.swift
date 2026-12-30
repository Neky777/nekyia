import Foundation
import WorkspaceKit

// A desk references live terminals by UUID. It never owns a process, an
// assignment, credentials or a second copy of the terminal contents.
struct DeskLayout: Codable, Equatable {
    let project: UUID?  // nil is the personal desk
    private(set) var board: Board
    private(set) var overflow: [UUID]
    private(set) var workers: [UUID:UUID] // terminal -> owning project

    var valid: Bool {
        let ids = board.order + overflow
        return board.valid && ids.count <= 512 && Set(ids).count == ids.count &&
            Set(workers.keys).isSubset(of:Set(ids)) &&
            workers.values.allSatisfy { project == nil || $0 == project }
    }

    init?(workspace: Workspace, at location: Location, jobs: [UUID:[TeamReport]],
          hidden: Set<UUID> = [], pinnedWorkers: Set<UUID> = [], restoring saved: Self? = nil) {
        guard let base = workspace.board(location), base.valid else { return nil }
        let scope: UUID?
        if case let .project(id) = location { scope = id } else { scope = nil }
        project = scope
        let owners = workspace.projects.filter { folder in
            guard folder.teamLeaderID != nil else { return false }
            return scope == nil || folder.id == scope
        }
        var map = [UUID:UUID]()
        var candidates = base.order
        let persistent = Set(workspace.projects.flatMap { $0.sessions.map(\.id) })
        for owner in owners {
            let showAll = scope != nil || owner.teamLeaderID.map { base.order.contains($0) } == true
            for row in (jobs[owner.id] ?? []).sorted(by:{ ($0.started,$0.id) < ($1.started,$1.id) }) {
                guard let id = row.workerID, !persistent.contains(id), map[id] == nil else { continue }
                guard showAll || pinnedWorkers.contains(id) || saved?.workers[id] == owner.id else { continue }
                map[id] = owner.id
                candidates.append(id)
            }
        }
        guard candidates.count <= 512 else { return nil }
        workers = map
        var grid = base
        var waiting = [UUID]()
        if let saved {
            guard saved.project == scope, saved.valid else { return nil }
            let available = Set(candidates)
            func exists(_ id: UUID) -> Bool { available.contains(id) && saved.workers[id] == map[id] }
            grid = saved.board
            for id in grid.order where !exists(id) { grid.remove(id) }
            waiting = saved.overflow.filter(exists)
        }
        let previous = grid.focus, zoom = grid.zoom
        for id in candidates where !grid.order.contains(id) && !waiting.contains(id) { waiting.append(id) }
        while grid.order.count < Board.capacity, !waiting.isEmpty {
            let id = waiting.removeFirst()
            if !grid.order.isEmpty && (hidden.contains(id) || base.hidden.contains(id)) {
                grid.appendHidden([id])
            } else { grid.add(id) }
        }
        if let previous { grid.select(previous) }
        if let zoom, grid.zoom == nil { grid.expand(zoom) }
        board = grid
        overflow = waiting
        if !valid { return nil }
    }

    // Reuse all existing resize, focus, hide and zoom operations. Only
    // membership changes via reconciliation with a current workspace/feed.
    @discardableResult mutating func edit(_ apply: (inout Board) -> Void) -> Bool {
        var result = board
        apply(&result)
        guard result.valid, Set(result.order) == Set(board.order) else { return false }
        board = result
        return true
    }
    mutating func reveal(_ id: UUID) {
        if let index = overflow.firstIndex(of:id), let last = board.hidden.last ?? board.order.last {
            overflow[index] = last
            board.remove(last)
            board.add(id)
        }
        board.select(id)
    }
}

struct DeskLayouts: Codable {
    enum Issue: Error { case invalid, duplicate, missing, corrupt }
    struct Item: Codable {
        let id: UUID
        var name: String
        var layout: DeskLayout
    }
    private(set) var items = [Item]()
    private let version: Int
    init() { version = 1 }
    private var valid: Bool {
        version == 1 && items.count <= 128 && Set(items.map(\.id)).count == items.count &&
        items.allSatisfy { (1...80).contains($0.name.count) && $0.layout.valid }
    }
    @discardableResult mutating func save(_ layout: DeskLayout, name raw: String, replacing id: UUID? = nil) throws -> UUID {
        let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard layout.valid, (1...80).contains(name.count), name.rangeOfCharacter(from:.controlCharacters) == nil else { throw Issue.invalid }
        guard !items.contains(where: { $0.id != id && $0.layout.project == layout.project &&
            $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw Issue.duplicate }
        let value = Item(id:id ?? UUID(),name:name,layout:layout)
        if let id {
            guard let i = items.firstIndex(where:{ $0.id == id && $0.layout.project == layout.project }) else { throw Issue.missing }
            items[i] = value
        } else {
            guard items.count < 128 else { throw Issue.invalid }
            items.append(value)
        }
        return value.id
    }
    mutating func remove(_ id: UUID) { items.removeAll { $0.id == id } }
    static func read(_ prefs: UserDefaults, examples: Bool) throws -> Self {
        let key = examples ? "ExampleLayouts.v1" : "DeskLayouts.v1"
        guard prefs.object(forKey:key) != nil else { return Self() }
        guard let data = prefs.data(forKey:key), let value = try? JSONDecoder().decode(Self.self,from:data), value.valid else { throw Issue.corrupt }
        return value
    }
    func write(_ prefs: UserDefaults, examples: Bool) throws {
        guard valid else { throw Issue.invalid }
        let data = try JSONEncoder().encode(self)
        guard data.count <= 2_097_152 else { throw Issue.invalid }
        prefs.set(data,forKey:examples ? "ExampleLayouts.v1" : "DeskLayouts.v1")
    }
}

extension Host {
    func composedDesk(restoring saved: DeskLayout? = nil, pinnedWorkers: Set<UUID> = []) -> DeskLayout? {
        var hidden = Set<UUID>()
        for feed in feeds.values {
            for row in feed.jobs where feed.hidden.contains(row.id) {
                if let id = row.workerID { hidden.insert(id) }
            }
        }
        return DeskLayout(workspace:workspace,at:location,jobs:feeds.mapValues(\.jobs),
                          hidden:hidden,pinnedWorkers:pinnedWorkers,restoring:saved)
    }
}
