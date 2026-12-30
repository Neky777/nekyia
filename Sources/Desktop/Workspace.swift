import CoreGraphics
import Foundation
import WorkspaceKit

enum Location: Hashable {
    case overview, personal, project(UUID)
}

struct Board: Codable, Equatable {
    private(set) var order: [UUID]
    private(set) var hidden: [UUID] = []
    private(set) var zoom: UUID?
    private(set) var focus: UUID?
    private(set) var geometry: Geometry
    // Nil for the original column grid, including all pre-Prism 32 documents.
    // Keep its cuts as a readable fallback for older builds.
    private(set) var customTree: PaneTree?
    var visible: [UUID] { order.filter { !hidden.contains($0) } }
    var displayed: [UUID] { zoom.map { [$0] } ?? visible }
    static let capacity = 20

    init(_ ids: [UUID] = []) {
        order = ids
        focus = ids.first
        geometry = Self.gridFor(max(1,ids.count))
    }

    // A temporary projection for visible workers. It is never assigned to
    // a project or a named desktop and can exceed the saved session limit.
    init(displayed base:Board, workers:[UUID]) {
        self.init()
        let fixed = base.displayed
        order = fixed + workers
        focus = base.focus ?? order.first
        let maxRows = 6
        let count = workers.count
        guard count > 0 else { self = base; return }
        guard !fixed.isEmpty else { self = Board(workers); return }
        let leading = base.zoom == nil ? base.geometry : Geometry(count:1)
        let columns = max((count+maxRows-1)/maxRows,Int(ceil(Double(count)/3)))
        let fraction = min(0.72,max(0.36,CGFloat(leading.y.count) / CGFloat(leading.y.count+columns) + 0.06))
        let x = leading.x.dropLast().map{$0*fraction} + Geometry.evenCuts(columns).map{fraction + $0*(1-fraction)}
        let y = (0..<columns).map {Geometry.evenCuts(count/columns + ($0 < count%columns ? 1 : 0))}
        geometry = Geometry(x:x,y:leading.y+y)
        if base.zoom == nil, let tree = base.customTree {
            let side = Geometry(x:Geometry.evenCuts(columns),y:y)
            customTree = .split(.columns,fraction,tree,PaneTree(side))
        }
    }

    mutating func remapTools(_ ids:[UUID:UUID]) {
        order = order.map {ids[$0] ?? $0}
        hidden = hidden.map {ids[$0] ?? $0}
        if let focus { self.focus = ids[focus] ?? focus }
        if let zoom { self.zoom = ids[zoom] ?? zoom }
    }
    mutating func restoreCuts(_ cuts: Geometry) {
        var candidate = self
        candidate.geometry = cuts
        candidate.customTree = nil
        if candidate.valid { self = candidate }
    }

    mutating func appendHidden(_ ids:[UUID]) {
        order += ids
        hidden += ids
    }

    mutating func add(_ id: UUID) {
        guard !order.contains(id), order.count < Self.capacity else { return }
        order.append(id)
        zoom = nil
        focus = id
        insertSlot(id)
    }
    mutating func remove(_ id: UUID) {
        guard order.contains(id) else { return }
        let wasVisible = visible.contains(id)
        if let index = visible.firstIndex(of:id) { customTree = customTree?.removing(index) }
        order.removeAll { $0 == id }
        hidden.removeAll { $0 == id }
        if id == zoom { zoom = nil }
        if visible.isEmpty && !hidden.isEmpty { hidden.removeFirst() }
        if id == focus { focus = visible.first }
        if wasVisible { refreshGrid() }
    }
    mutating func hide(_ id: UUID) {
        guard visible.count > 1, visible.contains(id) else { return }
        if let index = visible.firstIndex(of:id) { customTree = customTree?.removing(index) }
        hidden.append(id)
        if zoom == id { zoom = nil }
        if focus == id { focus = visible.first }
        refreshGrid()
    }
    mutating func select(_ id: UUID) {
        guard order.contains(id) else { return }
        if let i = hidden.firstIndex(of: id) {
            hidden.remove(at: i)
            insertSlot(id)
        }
        if zoom != id { zoom = nil }
        focus = id
    }
    mutating func expand(_ id: UUID) {
        guard visible.contains(id), visible.count > 1 else { return }
        zoom = zoom == id ? nil : id
        focus = id
    }
    mutating func arrange(_ original: [UUID]) {
        guard original.count == order.count && Set(original) == Set(order) else { return }
        order = original
        hidden = []
        zoom = nil
        customTree = nil
        refreshGrid()
    }
    // Reorder only visible slots. A hidden or disconnected pane never
    // changes another pane's identity or becomes a new terminal.
    mutating func move(_ source: UUID, before target: UUID?) {
        guard zoom == nil, visible.contains(source), source != target,
              target.map(visible.contains) ?? true else { return }
        var slots = visible.filter { $0 != source }
        slots.insert(source, at:target.flatMap { slots.firstIndex(of:$0) } ?? slots.endIndex)
        var next = slots.makeIterator()
        order = order.map { hidden.contains($0) ? $0 : next.next()! }
        focus = source
    }
    mutating func swap(_ source: UUID, _ other: UUID) {
        guard zoom == nil, visible.contains(source), visible.contains(other),
              let a = order.firstIndex(of: source), let b = order.firstIndex(of: other) else { return }
        order.swapAt(a, b)
        focus = source
    }
    /// Vacate the source first. Only its sibling expands and only the target
    /// splits. The ID ordering below always skips hidden sessions.
    mutating func place(_ source: UUID, at zone: DropZone, of target: UUID) {
        var ids = visible
        guard zoom == nil, source != target, let origin = ids.firstIndex(of:source),
              ids.contains(target) else { return }
        if zone == .center { swap(source,target); return }
        ids.remove(at:origin)
        guard let destination = ids.firstIndex(of:target),
              let rest = (customTree ?? PaneTree(geometry)).removing(origin) else { return }
        customTree = rest.splitting(destination,zone.across ? .columns : .rows)
        ids.insert(source,at:destination + (zone.before ? 0 : 1))
        for (slot,id) in zip(order.indices.filter({ !hidden.contains(order[$0]) }),ids) { order[slot] = id }
        focus = source
    }

    func dividers(_ size: CGSize) -> [(Geometry.Divider,CGRect)] {
        guard zoom == nil else { return [] }
        if let tree = customTree { return tree.layout(size).seams.map { ($0.handle,$0.frame) } }
        return geometry.dividers(size:size)
    }

    // A joint can meet two independent row cuts in neighbouring columns.
    // Bind them on mouse-down, never to a different pane encountered mid-drag.
    struct Joint {
        var center:CGPoint
        var handles:[Geometry.Divider]
        var hitBox:CGRect { CGRect(x:center.x-4,y:center.y-4,width:8,height:8) }
    }
    static func joints(_ cuts:[(Geometry.Divider,CGRect)]) -> [Joint] {
        var result = [Joint]()
        let reach = Geometry.gutter/2
        for (v,column) in cuts {
            guard case .column = v else {continue}
            for (h,row) in cuts {
                guard case .row = h, column.midX >= row.minX-reach, column.midX <= row.maxX+reach,
                      row.midY >= column.minY-reach, row.midY <= column.maxY+reach else { continue }
                let point = CGPoint(x:column.midX,y:row.midY)
                if let i = result.firstIndex(where:{$0.center == point}) {
                    for handle in [v,h] where !result[i].handles.contains(handle) {result[i].handles.append(handle)}
                } else {result.append(Joint(center:point,handles:[v,h]))}
            }
        }
        return result
    }
    mutating func resizeJoint(_ joint:Joint, delta:CGPoint, size:CGSize) {
        guard zoom == nil, size.width > 0, size.height > 0,
              Self.joints(dividers(size)).contains(where:{$0.center == joint.center && $0.handles == joint.handles}) else { return }
        let point = CGPoint(x:joint.center.x+delta.x,y:joint.center.y+delta.y)
        // Keep the topology fixed even when the pointer reaches a window edge.
        for handle in joint.handles {
            if let tree = customTree { customTree = tree.resizing(handle,at:point,size:size) }
            else {geometry.resize(handle,point:point,size:size)}
        }
    }

    enum Edge { case top, bottom }
    // At the smallest window size six even rows still have room for a prompt.
    private static let maxRows = 6

    @discardableResult
    mutating func resize(_ handle: Geometry.Divider, point: CGPoint, size: CGSize,
                         retaining edge: Edge? = nil) -> Edge? {
        guard zoom == nil, size.width > 0, size.height > 0 else { return nil }
        if let tree = customTree {
            customTree = tree.resizing(handle,at:point,size:size)
            return nil
        }
        guard geometry.dividers(size:size).contains(where:{ $0.0 == handle }) else { return nil }
        if case let .row(column, cut) = handle {
            // The wider exit band keeps a trembling pointer from toggling the layout.
            let bottom = point.y >= size.height - (edge == .bottom ? 56 : 32)
            let top = point.y <= (edge == .top ? 56 : 32)
            if bottom || top {
                let side: Edge = bottom ? .bottom : .top
                if extend(column, cut: cut, toward: side, height: size.height) { return side }
            }
        }
        geometry.resize(handle, point: point, size: size)
        return nil
    }

    private mutating func extend(_ source: Int, cut: Int, toward edge: Edge, height: CGFloat) -> Bool {
        let ids = visible
        var start = 0
        var columns = geometry.rowsPerColumn.map { count in
            defer { start += count }
            return Array(ids[start..<(start + count)])
        }
        var y = geometry.y
        let moved: [UUID]
        if edge == .bottom {
            moved = Array(columns[source][cut...])
            columns[source].removeLast(moved.count)
            y[source] = Array(y[source].prefix(cut)) + [1]
        } else {
            moved = Array(columns[source][..<cut].reversed())
            columns[source].removeFirst(cut)
            y[source] = [0] + y[source].dropFirst(cut + 1)
        }

        // Fill the least crowded column, preferring a nearby one to the right on ties.
        // Compute the whole move before committing so a full grid never drops a pane.
        let room = Int((height + Geometry.gutter) / (Geometry.minHeight + Geometry.gutter))
        let destinations = columns.indices.filter { $0 != source }
        for id in moved {
            func rank(_ c: Int) -> (Int, Int, Int) { (columns[c].count, abs(c - source), -c) }
            guard let dest = destinations.min(by: { rank($0) < rank($1) }),
                  columns[dest].count < min(room, Self.maxRows) else { return false }
            if edge == .bottom { columns[dest].append(id) }
            else { columns[dest].insert(id, at: 0) }
            y[dest] = Geometry.evenCuts(columns[dest].count)
        }
        let slots = order.indices.filter { !hidden.contains(order[$0]) }
        for (slot, id) in zip(slots, columns.joined()) { order[slot] = id }
        geometry = Geometry(x: geometry.x, y: y)
        return true
    }
    func frames(_ size: CGSize) -> [(UUID, CGRect)] {
        if let zoom { return [(zoom, CGRect(origin: .zero, size: size))] }
        let frames = customTree?.layout(size).frames ?? geometry.frames(size:size)
        return Array(zip(visible,frames))
    }

    private mutating func insertSlot(_ id: UUID) {
        if let tree = customTree, let index = visible.firstIndex(of:id) {
            let slot = min(index,tree.count-1)
            let box = tree.layout(CGSize(width:1200,height:800)).frames[slot]
            customTree = tree.splitting(slot,box.width > box.height*1.45 ? .columns : .rows)
        }
        refreshGrid()
    }
    // A desk also contains tools and active workers. The 20-session
    // limit still applies to the persisted terminal board of each project.
    private static func gridFor(_ count:Int) -> Geometry {
        if count <= capacity {return Geometry(count:count)}
        let columns = max((count + maxRows-1)/maxRows,Int(ceil(sqrt(Double(count)))))
        return Geometry(x:Geometry.evenCuts(columns),y:(0..<columns).map {
            Geometry.evenCuts(count/columns + ($0 < count%columns ? 1 : 0))
        })
    }
    mutating func join(_ other:Board, along axis:PaneTree.Axis) {
        guard !other.order.isEmpty else { return }
        guard !order.isEmpty else { self = other; return }
        // Both split trees describe only visible leaves. Holding onto hidden
        // IDs avoids revealing collapsed terminals on the first desk restore.
        let left = visible.count
        let weight = CGFloat(left)/CGFloat(left + other.visible.count)
        customTree = .split(axis,weight,customTree ?? PaneTree(geometry),other.customTree ?? PaneTree(other.geometry))
        order += other.order
        hidden += other.hidden
        refreshGrid()
    }
    mutating func insertOnDesk(_ id:UUID) {
        guard !order.contains(id) else {return}
        if order.isEmpty { self = Board([id]); return }
        // Split the largest pane so repeated arrivals never collapse one slot.
        let frames = frames(CGSize(width:1280,height:800))
        guard let i = frames.indices.max(by:{
            frames[$0].1.width*frames[$0].1.height < frames[$1].1.width*frames[$1].1.height
        }) else {return}
        let frame = frames[i].1
        customTree = (customTree ?? PaneTree(geometry)).splitting(i,frame.width > frame.height*1.25 ? .columns : .rows)
        order.insert(id,at:i+1)
        refreshGrid()
    }
    private mutating func refreshGrid() {
        geometry = Self.gridFor(max(1,visible.count))
        if visible.count < 2 { customTree = nil }
    }

    var valid: Bool { order.count <= Self.capacity && validGrid &&
        geometry.rowsPerColumn.count == Geometry(count:max(1,visible.count)).rowsPerColumn.count }
    var validGrid: Bool {
        let n = max(1, visible.count)
        if let tree = customTree, !tree.valid || tree.count != n { return false }
        let columns = geometry.rowsPerColumn
        guard Set(order).count == order.count,
              Set(hidden).isSubset(of: Set(order)), Set(hidden).count == hidden.count,
              order.isEmpty || !visible.isEmpty, zoom == nil || visible.contains(zoom!),
              focus == nil ? order.isEmpty : displayed.contains(focus!),
              !columns.isEmpty,
              columns.allSatisfy({ (1...Self.maxRows).contains($0) }),
              columns.reduce(0, +) == n else { return false }
        func good(_ values: [CGFloat], _ count: Int) -> Bool {
            values.count == count + 1 && values.first == 0 && values.last == 1 &&
                zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
        }
        return good(geometry.x, columns.count) && geometry.y.count == columns.count &&
            columns.indices.allSatisfy { good(geometry.y[$0], columns[$0]) }
    }
}

enum Specimen: String, Codable { case terrain, palette, orbit, signal }
struct Session: Codable {
    let id: UUID
    var title: String
    // Missing in pre-57 workspaces. Preserve the source for search and undo.
    var suggestedName: String?
    var keepName: Bool?
    let specimen: Specimen?
    // Missing in Preview builds 1–4, which contained only shells.
    private let agent: AgentKind?
    var kind: AgentKind { agent ?? .zsh }
    var codexMarker: String?
    var daimonID: String?
    var history: HistoryLink?
    var historyID: String {
        if let history { return history.conversation }
        let key = id.uuidString.lowercased()
        if kind == .opencode { return "ses_" + key.replacingOccurrences(of:"-",with:"").prefix(26) }
        return key
    }
    init(_ title: String, _ sample: Specimen? = nil, agent: AgentKind = .zsh) {
        id = UUID()
        self.title = title
        specimen = sample
        self.agent = agent
    }
}

struct Project: Codable {
    let id: UUID
    let path: String
    let color: Int
    var sessions: [Session]
    var board: Board
    var remote: RemoteTarget?
    var station: StationLink?
    var stationTitle: String?
    var repo: ProjectRepo?
    var team: ProjectTeam?
    // Explicit orchestrator choice, independent of the optional worker team.
    // Old workspaces omit the field and derive the leader from their team.
    fileprivate(set) var savedLeaderID: UUID?
    // A project always has an orchestrator when it contains an eligible agent.
    // The first agent in session order leads by default, never a shell.
    var leaderID: UUID? {
        if station != nil { return sessions.first?.id }
        if let leader = team?.leader, canLead(leader) { return leader }
        if let savedLeaderID, canLead(savedLeaderID) { return savedLeaderID }
        return sessions.first { $0.kind != .zsh && $0.kind.canLead }?.id
    }
    // Choosing a project lead alone must not start worker feeds or change CLI permissions.
    var teamLeaderID: UUID? { station == nil ? team?.leader : sessions.first?.id }
    var leaderMode: LeaderMode { team?.mode ?? .develop }
    var hasExplicitLeader: Bool { savedLeaderID != nil || team != nil }
    func canLead(_ id: UUID) -> Bool {
        sessions.contains { $0.id == id && $0.kind != .zsh && $0.kind.canLead }
    }
    @discardableResult
    mutating func setLeader(_ id: UUID?) -> Bool {
        guard station == nil else { return false }
        if let id, !canLead(id) { return false }
        savedLeaderID = id
        return true
    }
    // Optional so pre-Prism workspaces keep their original order until visited.
    var lastOpened: Date?
    var pinnedAt: Date?
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var title: String {
        if let station { return (stationTitle ?? station.suggestedName) + " · Server AI" }
        return url.lastPathComponent + (remote.map { " · " + $0.host } ?? "")
    }
    var validStation: Bool {
        guard let station else { return remote?.isStation != true }
        return remote?.isStation == true && remote?.host == station.target && path == station.path &&
            sessions.count == 1 && sessions.first?.kind == .codex && team == nil && repo == nil &&
            station.valid && sessions.first?.history == nil && sessions.first?.codexMarker == nil
    }
    func has(_ kind: AgentKind, on runtime: AgentRuntime) -> Bool {
        if let remote { return kind.supportsRemote && remote.agents.contains(kind) }
        return runtime.has(kind)
    }
    init(_ folder: URL, color: Int, sessions: [Session] = [Session("zsh")], remote: RemoteTarget? = nil) {
        id = UUID()
        self.remote = remote
        path = remote == nil ? folder.standardizedFileURL.path : folder.path
        self.color = color
        self.sessions = sessions
        board = Board(sessions.map(\.id))
    }
}

enum ProjectSort: String, Codable, CaseIterable {
    case recent, newest, name, original
    var title: String {
        switch self {
        case .recent: return L("Недавно открытые", "Recently Opened")
        case .newest: return L("Сначала новые", "Newest First")
        case .name: return L("По названию", "Name")
        case .original: return L("Порядок добавления", "Date Added")
        }
    }
}

struct NamedDesk: Codable, Equatable {
    let id: UUID
    var name: String
    var board: Board
    var pins: [UUID]
    // Older builds stored the original system label in Russian. Never migrate
    // an editable name or translate a custom desk on disk.
    var displayName: String {
        id == Self.original && name == "Мой стол" ? L("Мой стол", "My Desk") : name
    }
    static let original = UUID(uuidString:"00000000-0000-0000-0000-000000000001")!
}

struct Workspace: Codable {
    // Older workspaces contain only personal and pins. Keep those fields as
    // the active board and archive just the inactive desktops.
    private(set) var savedDesks: [NamedDesk]?
    private var deskOrder:[UUID]?
    var orderedDesks:[NamedDesk] {
        let items = desks
        let sequence = deskOrder ?? []
        let indices = items.enumerated().map { (index:$0.offset,desk:$0.element) }
        return indices.sorted {
            (sequence.firstIndex(of:$0.desk.id) ?? (sequence.count + $0.index)) <
            (sequence.firstIndex(of:$1.desk.id) ?? (sequence.count + $1.index))
        }.map(\.desk)
    }
    mutating func reorderDesk(_ id:UUID, to target:UUID) {
        var ids = orderedDesks.map(\.id)
        guard let a = ids.firstIndex(of:id),let b = ids.firstIndex(of:target),a != b else {return}
        ids.remove(at:a)
        ids.insert(id,at:b)
        deskOrder = ids
    }
    private(set) var activeDeskID: UUID?
    private(set) var activeDeskName: String?
    var desk: NamedDesk { NamedDesk(id:activeDeskID ?? NamedDesk.original,name:activeDeskName ?? "Мой стол",board:personal,pins:pins) }
    var desks: [NamedDesk] { [desk] + (savedDesks ?? []) }
    func canNameDesk(_ value:String) -> Bool { cleanName(value) != nil }
    private func cleanName(_ value:String) -> String? {
        let name = value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 48, name.rangeOfCharacter(from:.controlCharacters) == nil,
              !desks.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.displayName.caseInsensitiveCompare(name) == .orderedSame }) else {return nil}
        return name
    }
    private mutating func activate(_ next:NamedDesk) {
        activeDeskID = next.id
        activeDeskName = next.name
        personal = next.board
        pins = next.pins
    }
    @discardableResult mutating func newDesk(_ value:String, copy:Bool) -> Bool {
        guard let name = cleanName(value) else {return false}
        let next = NamedDesk(id:UUID(),name:name,board:copy ? personal : Board(),pins:copy ? pins : [])
        deskOrder = orderedDesks.map(\.id) + [next.id]
        savedDesks = desks
        activate(next)
        return true
    }
    @discardableResult mutating func renameDesk(_ value:String) -> Bool {
        guard let name = cleanName(value) else {return false}
        activeDeskName = name
        return true
    }
    @discardableResult mutating func switchDesk(_ id:UUID) -> Bool {
        guard let chosen = savedDesks?.first(where:{$0.id == id}) else {return false}
        deskOrder = orderedDesks.map(\.id)
        savedDesks = desks.filter { $0.id != id }
        activate(chosen)
        return true
    }
    @discardableResult mutating func deleteDesk() -> Bool {
        guard let next = savedDesks?.first else {return false}
        deskOrder = orderedDesks.map(\.id).filter { $0 != desk.id }
        savedDesks?.removeFirst()
        activate(next)
        return true
    }
    @discardableResult mutating func toggleDeskPin(_ session:UUID, on id:UUID) -> Bool {
        guard owner(session) != nil, let i = savedDesks?.firstIndex(where:{$0.id == id}),
              var other = savedDesks?[i] else {return false}
        if other.pins.contains(session) {
            other.pins.removeAll { $0 == session }
            other.board.remove(session)
        } else {
            guard other.pins.count < Board.capacity else {return false}
            other.pins.append(session)
            other.board.add(session)
        }
        savedDesks?[i] = other
        return true
    }
    private mutating func removeFromDesks(_ session:UUID) {
        unpin(session)
        for i in (savedDesks ?? []).indices {
            savedDesks?[i].pins.removeAll { $0 == session }
            savedDesks?[i].board.remove(session)
        }
    }

    private(set) var projects: [Project] = []
    private(set) var personal = Board()
    private(set) var pins: [UUID] = []
    var sidebar = true
    var projectSort: ProjectSort?

    // Only the navigation is ordered. The underlying array preserves insertion
    // order, and a project pin never adds a terminal to the personal board.
    var orderedProjects: [Project] {
        guard projects.count > 1 else { return projects }
        let sort = projectSort ?? .recent
        // Keep the original tie order, including equal pins under newest-first.
        var order = Array(projects.indices)
        if sort == .newest { order.reverse() }
        // Compute display titles once per project, never for a different sort.
        let titles = sort == .name ? projects.map(\.title) : []
        order.sort { i, j in
            let lhs = projects[i].pinnedAt, rhs = projects[j].pinnedAt
            if let lhs { return rhs.map { lhs > $0 } ?? true }
            if rhs != nil { return false }
            switch sort {
            case .recent: return (projects[i].lastOpened ?? .distantPast) > (projects[j].lastOpened ?? .distantPast)
            case .name: return titles[i].localizedStandardCompare(titles[j]) == .orderedAscending
            case .newest, .original: return false
            }
        }
        return order.map { projects[$0] }
    }
    mutating func openedProject(_ id: UUID, at date: Date = Date()) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].lastOpened = date
    }
    mutating func toggleProjectPin(_ id: UUID, at date: Date = Date()) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].pinnedAt = projects[index].pinnedAt == nil ? date : nil
    }
    var valid: Bool {
        let ids = projects.flatMap(\.sessions).map(\.id)
        return Set(ids).count == ids.count && Set(projects.map(\.id)).count == projects.count &&
            projects.allSatisfy { project in project.sessions.allSatisfy { session in
                if project.remote != nil && !session.kind.supportsRemote { return false }
                if let id = session.daimonID, session.kind != .daimon || !DaimonHistory.valid(id) { return false }
                guard let ref = session.history else { return true }
                return project.remote == nil && ref.valid(session.kind)
            }} &&
            projects.allSatisfy { $0.validStation && ($0.remote?.valid ?? true) && !$0.sessions.isEmpty && $0.board.valid && ($0.team?.valid(in: $0.sessions) ?? true) &&
                Set($0.sessions.map(\.id)) == Set($0.board.order) && $0.path.hasPrefix("/") } &&
            personal.valid && Set(pins) == Set(personal.order) && pins.count == personal.order.count &&
            Set(pins).isSubset(of: Set(ids)) && Set(desks.map(\.id)).count == desks.count &&
            desks.allSatisfy { d in !d.name.isEmpty && d.name.count <= 48 && d.board.valid &&
                d.pins.count == d.board.order.count && Set(d.pins) == Set(d.board.order) &&
                Set(d.pins).isSubset(of:Set(ids)) }
    }
    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }
    func owner(_ id: UUID) -> Project? { projects.first { $0.sessions.contains { $0.id == id } } }
    func session(_ id: UUID) -> Session? { owner(id)?.sessions.first { $0.id == id } }
    func board(_ location: Location) -> Board? {
        switch location {
        case .overview: return nil
        case .personal: return personal
        case .project(let id): return project(id)?.board
        }
    }
    mutating func edit(_ location: Location, _ update: (inout Board) -> Void) {
        switch location {
        case .overview: return
        case .personal: update(&personal)
        case .project(let id):
            if let i = projects.firstIndex(where: { $0.id == id }) { update(&projects[i].board) }
        }
    }
    // Replace only a binding confirmed by the station. The desktop session ID
    // stays the same, so pinning, layout and terminal names stay intact.
    mutating func replaceStation(_ old:StationLink, with next:StationLink) -> UUID? {
        guard let i = projects.firstIndex(where: { $0.station == old }), projects[i].validStation,
              next.valid, next.project == old.project, next.target == old.target, next.path == old.path,
              next.session != old.session, next.identity != old.identity,
              !projects.contains(where: { $0.station?.target == next.target && $0.station?.session == next.session }) else { return nil }
        projects[i].station = next
        return projects[i].id
    }
    mutating func include(_ project: Project) -> UUID {
        if let link = project.station, let current = projects.first(where: {
            $0.station?.target == link.target && $0.station?.session == link.session &&
            $0.station?.identity == link.identity && $0.station?.project == link.project && $0.path == link.path
        }) { return current.id }
        if let index = projects.firstIndex(where: { $0.path == project.path && $0.remote?.host == project.remote?.host && $0.station == project.station }) {
            projects[index].remote = project.remote
            return projects[index].id
        }
        projects.append(project)
        return project.id
    }
    mutating func appendHistory(_ extra:[Session],to id:UUID) -> Bool {
        guard let i = projects.firstIndex(where:{ $0.id == id && $0.remote == nil }),
              projects[i].sessions.count + extra.count <= Board.capacity else { return false }
        projects[i].sessions += extra
        projects[i].board.appendHidden(extra.map(\.id))
        return true
    }
    mutating func exclude(_ project: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == project }) else { return }
        for session in projects.remove(at: index).sessions { removeFromDesks(session.id) }
    }
    mutating func recordDaimonTitle(_ title: String, for id: UUID) -> Bool {
        guard title.hasPrefix("daimon-") else { return false }
        let value = String(title.dropFirst("daimon-".count))
        guard value == "new" || DaimonHistory.valid(value) else { return false }
        let marker = value == "new" ? nil : value
        for i in projects.indices where projects[i].remote == nil && projects[i].station == nil {
            if let j = projects[i].sessions.firstIndex(where: { $0.id == id && $0.kind == .daimon }) {
                guard projects[i].sessions[j].daimonID != marker else { return false }
                projects[i].sessions[j].daimonID = marker
                return true
            }
        }
        return false
    }
    mutating func recordMarker(_ marker: String, for id: UUID) -> Bool {
        for i in projects.indices {
            if projects[i].station == nil, let j = projects[i].sessions.firstIndex(where: { $0.id == id && $0.kind == .codex }) {
                if let id = projects[i].sessions[j].codexMarker, id.hasPrefix(marker) { return false }
                if let old = projects[i].sessions[j].codexMarker, !marker.hasPrefix(old) {
                    projects[i].sessions[j].suggestedName = nil
                }
                projects[i].sessions[j].codexMarker = marker
                return true
            }
        }
        return false
    }
    mutating func setLeader(_ id: UUID?, for project: UUID) -> Bool {
        guard let i = projects.firstIndex(where: { $0.id == project && $0.station == nil }),
              projects[i].setLeader(id) else { return false }
        return true
    }
    mutating func setTeam(_ team: ProjectTeam?, for id: UUID) -> Bool {
        guard let i = projects.firstIndex(where: { $0.id == id && $0.station == nil }),
              team?.valid(in: projects[i].sessions) ?? true else { return false }
        projects[i].team = team
        if let team {
            _ = projects[i].setLeader(team.leader)
        }
        return true
    }
    mutating func applyTeam(from proposed: Workspace, project id: UUID) -> Bool {
        guard let i = projects.firstIndex(where: { $0.id == id && $0.station == nil }),
              let planned = proposed.project(id) else { return false }
        for leader in [planned.team?.leader, planned.savedLeaderID].compactMap({ $0 })
            where !projects[i].board.order.contains(leader) {
            guard let session = proposed.session(leader), projects[i].sessions.count < Board.capacity else { return false }
            projects[i].sessions.append(session)
            projects[i].board.add(leader)
        }
        guard setTeam(planned.team, for: id) else { return false }
        if planned.team == nil {
            guard projects[i].setLeader(planned.savedLeaderID) else { return false }
        }
        return true
    }
    mutating func setRepo(_ repo: ProjectRepo, for id: UUID) {
        if let index = projects.firstIndex(where: { $0.id == id && $0.station == nil }) { projects[index].repo = repo }
    }
    mutating func addTerminal(_ project: UUID, kind: AgentKind = .zsh) -> UUID? {
        guard let index = projects.firstIndex(where: { $0.id == project }),
              projects[index].station == nil,
              projects[index].remote == nil || kind.supportsRemote,
              projects[index].sessions.count < Board.capacity else { return nil }
        let label = kind == .zsh && projects[index].remote != nil ? "Shell" : kind.title
        let titles = Set(projects[index].sessions.map(\.title))
        var suffix = 2
        while titles.contains("\(label) \(suffix)") { suffix += 1 }
        let first = kind != .zsh && !titles.contains(kind.title)
        let session = Session(first ? kind.title : "\(label) \(suffix)", agent: kind)
        projects[index].sessions.append(session)
        projects[index].board.add(session.id)
        return session.id
    }
    mutating func rename(_ id: UUID, _ name: String) {
        for i in projects.indices {
            if let j = projects[i].sessions.firstIndex(where: { $0.id == id }) {
                let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    projects[i].sessions[j].title = String(text.prefix(100))
                    projects[i].sessions[j].suggestedName = nil
                    projects[i].sessions[j].keepName = true
                }
                return
            }
        }
    }
    mutating func removeTerminal(_ id: UUID) {
        guard let i = projects.firstIndex(where: { $0.board.order.contains(id) }),
              projects[i].sessions.count > 1 else { return }
        removeFromDesks(id)
        if projects[i].team?.leader == id { projects[i].team = nil }
        if projects[i].savedLeaderID == id { _ = projects[i].setLeader(nil) }
        projects[i].board.remove(id)
        projects[i].sessions.removeAll { $0.id == id }
    }
    mutating func pin(_ id: UUID) {
        guard !pins.contains(id), owner(id) != nil, pins.count < Board.capacity else { return }
        pins.append(id)
        personal.add(id)
    }
    mutating func unpin(_ id: UUID) {
        pins.removeAll { $0 == id }
        personal.remove(id)
    }
    static func examples(in root: URL) -> Workspace {
        var state = Workspace()
        let a = Project(root.appendingPathComponent("Terrain"), color: 0,
                        sessions: [Session(L("Рельеф", "Terrain"), .terrain), Session(L("Палитра", "Palette"), .palette)])
        let b = Project(root.appendingPathComponent("Orbit"), color: 1, sessions: [Session(L("Кольца", "Rings"), .orbit)])
        let c = Project(root.appendingPathComponent("Signal"), color: 2, sessions: [Session(L("Волна", "Wave"), .signal)])
        for p in [a,b,c] { _ = state.include(p) }
        state.pin(a.sessions[1].id)
        state.pin(c.sessions[0].id)
        return state
    }
}

extension Workspace {
    @discardableResult
    mutating func suggestName(_ value:String, for snapshot:Session) -> Bool {
        guard let s = session(snapshot.id), s.canSuggestName, s.title == snapshot.title,
              s.codexMarker == snapshot.codexMarker, s.daimonID == snapshot.daimonID, s.history == snapshot.history,
              let p = projects.firstIndex(where: { $0.sessions.contains(where: { $0.id == s.id }) }),
              let j = projects[p].sessions.firstIndex(where: { $0.id == s.id }),
              !value.isEmpty, value != s.title else {return false}
        let used = Set(projects[p].sessions.map { $0.displayName.lowercased() })
        var name = value, index = 2
        while used.contains(name.lowercased()) { name = "\(value) · \(index)"; index += 1 }
        projects[p].sessions[j].suggestedName = name
        return true
    }

    mutating func restoreName(_ id:UUID) {
        for p in projects.indices {
            guard let j = projects[p].sessions.firstIndex(where: { $0.id == id }),
                  projects[p].sessions[j].suggestedName != nil else {continue}
            projects[p].sessions[j].suggestedName = nil
            projects[p].sessions[j].keepName = true
            return
        }
    }
}
