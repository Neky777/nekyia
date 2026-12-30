import Foundation
import WorkspaceKit

struct ImportRow {
    let root:String
    let projectID:String
    let title:String
    let kind:AgentKind
    let link:HistoryLink
    let active:Bool

    var identity:String { kind.rawValue + "/" + link.conversation }
    var session:Session {
        var value = Session(title,agent:kind)
        value.history = link
        if kind == .codex { value.codexMarker = link.conversation }
        return value
    }
}

// Prune the split tree before calculating cuts. A missing worker must not
// reserve a blank cell, or shift the focus to an unrelated session.
struct OldLayout {
    typealias Record = HistoryStore.Record
    let tab:Record
    func board(_ ids:[String:UUID], order:[UUID]) -> Board {
        guard let layout = tab["layout"] as? Record else { return Board(order) }
        var panes = [String:UUID](), seen = Set<UUID>()
        var columns = [[UUID]](), ends = [CGFloat](), heights = [[CGFloat]]()
        func resolve(_ item:Record) -> UUID? {
            guard let id = item["sessionId"] as? String,let uid = ids[id],seen.insert(uid).inserted else { return nil }
            if let pane = item["id"] as? String { panes[pane] = uid }
            return uid
        }
        func leaves(_ node:Record, _ area:CGRect, depth:Int) -> [(UUID,CGRect)] {
            guard depth < 48 else { return [] }
            if node["type"] as? String == "pane" { return resolve(node).map { [($0,area)] } ?? [] }
            guard let a = node["first"] as? Record, let b = node["second"] as? Record else { return [] }
            let f = min(0.96,max(0.04,node["fraction"] as? Double ?? 0.5))
            let horizontal = node["axis"] as? String == "horizontal"
            let (lhs,rhs) = area.divided(atDistance:(horizontal ? area.width : area.height)*f,from:horizontal ? .minXEdge : .minYEdge)
            let left = leaves(a,lhs,depth:depth+1), right = leaves(b,rhs,depth:depth+1)
            if !left.isEmpty && !right.isEmpty { return left + right }
            let frame = left.isEmpty ? rhs : lhs
            return (left+right).map { id,r in
                (id,CGRect(x:area.minX + (r.minX-frame.minX)*area.width/frame.width,
                           y:area.minY + (r.minY-frame.minY)*area.height/frame.height,
                           width:r.width*area.width/frame.width,height:r.height*area.height/frame.height))
            }
        }
        let visible = leaves(layout,CGRect(x:0,y:0,width:1,height:1),depth:0)
        let hidden = (tab["hidden"] as? [Record] ?? []).compactMap(resolve)
        let unplaced = order.filter { !seen.contains($0) }
        let list = visible.map(\.0) + hidden + unplaced
        guard !list.isEmpty,Set(list)==Set(order),list.count == order.count else { return Board(order) }
        var fits = true
        for (id,r) in visible {
            if let end = ends.last, abs(end-r.maxX)<0.0001 {
                let i = columns.count-1
                if abs((heights[i].last ?? 0) - r.minY) > 0.0001 { fits = false }
                columns[i].append(id)
                heights[i].append(r.maxY)
            } else {
                if abs((ends.last ?? 0)-r.minX)>0.0001 || abs(r.minY)>0.0001 { fits = false }
                columns.append([id])
                ends.append(r.maxX)
                heights.append([0,r.maxY])
            }
        }
        var board = Board(list)
        for id in (hidden+unplaced).reversed() { board.hide(id) }
        if fits, !ends.isEmpty, heights.allSatisfy({ abs(($0.last ?? 0)-1)<0.0001 }) {
            ends[ends.count-1] = 1
            for i in heights.indices { heights[i][heights[i].count-1] = 1 }
            board.restoreCuts(Geometry(x:[0]+ends,y:heights))
        }
        if let pane = tab["focusedPane"] as? String,let focus = panes[pane],board.visible.contains(focus) { board.select(focus) }
        if let pane = tab["zoomedPane"] as? String,let zoom = panes[pane],board.visible.contains(zoom) { board.expand(zoom) }
        return board
    }
}

struct ImportCatalog {
    typealias Record = HistoryStore.Record
    var rows = [ImportRow]()
    var layouts = [String:OldLayout]()
    var children = 0, unresolved = 0, existing = 0, total = 0

    init(store:HistoryStore,workspace:Workspace) throws {
        let state = try store.state()
        let sessions = state["sessions"] as? [Record] ?? []
        let leaders = store.leaders()
        var roots = [String:String]()
        for source in state["projects"] as? [Record] ?? [] {
            guard let id = source["id"] as? String, let path = source["root"] as? String, path.hasPrefix("/"),
                  path.rangeOfCharacter(from:.controlCharacters) == nil else { continue }
            let folder = URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL.path
            guard folder == path else { continue }
            roots[id] = folder
        }
        for w in (state["workspaceState"] as? Record)?["workspaces"] as? [Record] ?? [] {
            guard let key = w["projectId"] as? String,let tabs = w["tabs"] as? [Record],
                  let chosen = tabs.first(where:{ ($0["id"] as? String) == (w["selectedTab"] as? String) }) ?? tabs.first else { continue }
            layouts[key] = OldLayout(tab:chosen)
        }
        var identities = Set<String>(),sources = Set<String>()
        for project in workspace.projects where project.remote == nil {
            for s in project.sessions {
                if let h = s.history { sources.insert(h.source) }
                let key = s.kind == .codex ? s.codexMarker.flatMap { CodexHistory.resolve($0,in:project.url,env:store.env) } : s.historyID
                if let key { identities.insert(s.kind.rawValue + "/" + key) }
            }
        }
        total = sessions.count
        for raw in sessions {
            if raw["parent"] != nil && !(raw["parent"] is NSNull) { children += 1; continue }
            guard let source = raw["id"] as? String,HistoryLink.validSource(source),
                  let key = raw["projectID"] as? String, let root = roots[key], raw["cwd"] as? String == root,
                  let oldKind = raw["kind"] as? Record else { unresolved += 1; continue }
            let tag = (oldKind["agent"] as? Record)?["id"] as? String ?? oldKind.keys.first
            let id = raw["agentSessionID"] as? String
            let kind:AgentKind
            let conversation:String
            switch tag {
            case "codex":
                guard let uuid = id?.lowercased(),store.codex(uuid,cwd:root) != nil else { unresolved += 1;continue }
                kind = .codex; conversation = uuid
            case "claudeCode","claude-code":
                guard let uuid = id?.lowercased(),store.claude(uuid,cwd:root) != nil else { unresolved += 1;continue }
                kind = .claude; conversation = uuid
            case "pi":
                guard let (uuid,_) = store.originalPi(source,cwd:root), id == nil || id?.lowercased() == uuid else { unresolved += 1;continue }
                kind = .pi; conversation = uuid
            case "opencode":
                // A global tab for the same working directory is insufficient.
                let folder = store.legacy.appendingPathComponent("opencode-state/\(source)",isDirectory:true)
                guard let sid = id ?? store.tab(folder,cwd:root),store.openCode(sid,cwd:root) else { unresolved += 1;continue }
                kind = .opencode; conversation = sid
            default: unresolved += 1;continue
            }
            let ref = HistoryLink(source:source,conversation:conversation,wasLeader:leaders.contains(source))
            let blocked = (raw["status"] as? Record)?["exited"] == nil &&
                !(kind == .codex && store.abandonedLocalCodex(raw,link:ref,cwd:root))
            let text = (raw["title"] as? String ?? "").components(separatedBy:.controlCharacters).joined(separator:" ")
                .trimmingCharacters(in:.whitespacesAndNewlines)
            let row = ImportRow(root:root,projectID:key,title:text.isEmpty ? kind.title : String(text.prefix(160)),
                                kind:kind,link:ref,active:blocked)
            guard ref.valid(kind) else { unresolved += 1;continue }
            guard !sources.contains(source),!identities.contains(row.identity) else { existing += 1;continue }
            sources.insert(source)
            identities.insert(row.identity)
            rows.append(row)
        }
    }

    func merging(into workspace:Workspace,selected:Set<String>) throws -> Workspace {
        var copy = workspace
        let chosen = rows.filter { selected.contains($0.link.source) }
        guard copy.valid, !chosen.isEmpty,chosen.count == selected.count else { throw ProjectCreation.Issue(L("Список сессий изменился. Открой перенос ещё раз.", "The session list has changed. Reopen the import window.")) }
        var added = Set<String>()
        for row in chosen where added.insert(row.root).inserted {
            let group = chosen.filter { $0.root == row.root }
            let sessions = group.map(\.session)
            guard sessions.count <= Board.capacity else { throw ProjectCreation.Issue(L("В проекте больше 20 окон. Отметь часть сессий.", "This project has more than 20 panes. Select fewer sessions.")) }
            if let old = copy.projects.first(where: { $0.path == row.root && $0.remote == nil }) {
                guard copy.appendHistory(sessions,to:old.id) else { throw ProjectCreation.Issue(L("В проекте нет свободных мест. Отметь меньше окон.", "There’s no room left in this project. Select fewer panes.")) }
            } else {
                var project = Project(URL(fileURLWithPath:row.root,isDirectory:true),color:copy.projects.count%6,sessions:sessions)
                if let layout = layouts[row.projectID] {
                    let ids = Dictionary(uniqueKeysWithValues:sessions.compactMap { s in s.history.map { ($0.source,s.id) } })
                    project.board = layout.board(ids,order:sessions.map(\.id))
                }
                _ = copy.include(project)
            }
        }
        guard copy.valid else { throw ProjectCreation.Issue(L("Не удалось сохранить раскладку. Исходные окна сохранены.", "Couldn’t save the layout. Your original panes are intact.")) }
        return copy
    }
}
