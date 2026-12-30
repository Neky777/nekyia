import Foundation

extension ExtensionReceipt {
    var isExternal: Bool { id.hasPrefix("external:") }
}

// Discovery only. Keep managed receipts as the sole source of mutation rights.
enum ExternalSkills {
    // Group the presentation only. Every action still uses a receipt in the original list.
    struct Row: Equatable {
        let index: Int
        var copies: [Int]
        var agents: [AgentKind]
    }
    static func rows(_ items:[ExtensionReceipt], query:String = "") -> [Row] {
        var grouped = [Row]()
        var locations = [String:Int]()
        for (index,item) in items.enumerated() {
            if item.isExternal && item.kind == "skill" {
                // A list belongs to one device and scope. Distinct roots remain independent.
                let key = (item.root ?? "") + "\0" + item.name
                if let match = locations[key] {
                    grouped[match].copies.append(index)
                    for agent in item.agents where !grouped[match].agents.contains(agent) {
                        grouped[match].agents.append(agent)
                    }
                    continue
                }
                locations[key] = grouped.count
            }
            grouped.append(Row(index:index,copies:[index],agents:item.agents))
        }
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        if term.isEmpty {return grouped}
        return grouped.filter { row in
            items[row.index].name.localizedCaseInsensitiveContains(term) ||
                row.agents.contains { $0.extensionTitle.localizedCaseInsensitiveContains(term) }
        }
    }

    static func list(home: URL, root: String?, managed: [ExtensionReceipt]) -> [ExtensionReceipt] {
        let base = root.map { URL(fileURLWithPath: $0, isDirectory:true) } ?? home
        let roots: [(String,[AgentKind])] = [
            (".agents", root == nil ? [.codex] : [.codex,.agy]), (".codex",[.codex]),
            (".claude",[.claude]), (".cursor",[.cursor]),
            (root == nil ? ".config/opencode" : ".opencode",[.opencode]),
            (root == nil ? ".pi/agent" : ".pi",[.pi]), (".gemini/config",[.agy])
        ]
        var found = [String:(folder: String, agents:[AgentKind])]()
        for (dir, owners) in roots {
            let folder = base.appendingPathComponent(dir + "/skills",isDirectory:true)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath:folder.path) else { continue }
            for name in names.prefix(1024) where !name.hasPrefix(".") {
                let url = folder.appendingPathComponent(name,isDirectory:true)
                let file = url.appendingPathComponent("SKILL.md")
                guard (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else { continue }
                if dir != ".codex" && managed.contains(where: {
                    $0.kind == "skill" && $0.enabled && $0.name == name && !Set($0.agents).isDisjoint(with:owners)
                }) { continue }
                let key = url.resolvingSymlinksInPath().path
                var row = found[key] ?? (url.path,[])
                for owner in owners where !row.agents.contains(owner) { row.agents.append(owner) }
                found[key] = row
            }
        }
        return found.values.map {
            ExtensionReceipt(id:"external:" + $0.folder, revision:"",kind:"skill",
                name:URL(fileURLWithPath:$0.folder).lastPathComponent, agents:$0.agents,
                root:root, repo:nil, source:nil, commit:nil, enabled:true,intact:true)
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
