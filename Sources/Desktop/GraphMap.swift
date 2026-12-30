import Foundation

/// An immutable projection of one scan. Node IDs are project-relative paths.
/// Containment and resolved source dependencies are deliberately separate.
struct GraphMap: Sendable {
    let index: GraphIndex
    let root: URL
    private(set) var entries = [String:GraphIndex.Entry]()
    private(set) var children = [String:[String]]()
    private(set) var counts = [String:Int]()
    private(set) var consumers = [String:[String]]()
    private(set) var searchOrder = [String]()

    init(root: URL, index: GraphIndex) {
        self.index = index
        self.root = root
        var tree = [String:Set<String>]()
        for entry in index.files {
            guard entries[entry.path] == nil else { continue }
            entries[entry.path] = entry
            var folder = ""
            for part in entry.path.split(separator:"/") {
                let next = folder.isEmpty ? String(part) : folder + "/" + part
                tree[folder,default:[]].insert(next)
                counts[folder,default:0] += 1
                folder = next
            }
        }
        for (folder,paths) in tree {
            children[folder] = paths.sorted {
                let a = tree[$0] != nil, b = tree[$1] != nil
                return a == b ? $0 < $1 : a
            }
        }
        for path in entries.keys.sorted() {
            for other in Set(entries[path]?.dependencies ?? []) where other != path && entries[other] != nil {
                consumers[other,default:[]].append(path)
            }
        }
        searchOrder = (Array(entries.keys) + tree.keys.filter { !$0.isEmpty }).sorted()
    }

    func results(_ query:String) -> [String] {
        let term = query.lowercased()
        return searchOrder.filter { path in
            path.lowercased().contains(term) ||
            entries[path]?.symbols.contains { $0.lowercased().contains(term) } == true
        }
    }

    func links(_ path:String) -> [String] {
        let incoming = consumers[path] ?? []
        return Array(Set(incoming + (entries[path]?.dependencies ?? [])))
            .filter { $0 != path && entries[$0] != nil }.sorted()
    }

    func contains(_ path:String) -> Bool {
        path.isEmpty || entries[path] != nil || children[path] != nil
    }

    static func name(_ path:String) -> String { String(path.split(separator:"/").last ?? "") }

    // A single line of quoted data for explicit paste. Never send Return or
    // paste text taken from the source, history, agent messages or terminal.
    static func context(_ paths:[String]) -> String? {
        guard !paths.isEmpty, paths.count <= 32,
              paths.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("/") &&
                  !$0.split(separator:"/").contains("..") &&
                  !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.union(.newlines).contains($0) }) }),
              let data = try? JSONEncoder().encode(paths), data.count <= 4096,
              let list = String(data:data,encoding:.utf8) else { return nil }
        return "[NEKYIA · " + list.replacingOccurrences(of:"\\/",with:"/") + "] "
    }
}

struct GraphNode: Equatable {
    enum Kind { case folder, file, task, agent }
    var id:String
    var name:String
    var subtitle:String
    var kind:Kind
    var parents:[String] = []
    var active = false
    var blocked = false
    var expandable = false
    var tooltip = ""
    var symbol: String? = nil
}

/// Deterministic layer assignment. Missing edges and cycles must not block the UI.
enum GraphLayers {
    static func rows(_ nodes:[GraphNode], columns:Int) -> [[String]] {
        var pending = nodes, rows = [[String]]()
        var left = Set(nodes.map(\.id))
        while !pending.isEmpty {
            var available = pending.filter { left.isDisjoint(with:$0.parents) }
            if available.isEmpty { available = pending }
            let ids = available.map(\.id)
            for i in stride(from:0,to:ids.count,by:max(1,columns)) {
                rows.append(Array(ids[i..<min(i+max(1,columns),ids.count)]))
            }
            left.subtract(ids)
            pending.removeAll { !left.contains($0.id) }
        }
        return rows
    }
}
