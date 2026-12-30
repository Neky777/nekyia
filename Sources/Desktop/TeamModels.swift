import Foundation

struct TeamModel: Equatable, Sendable {
    let id: String
    let levels: [String]

    var title: String {
        if id == ModelChoice.particle { return "Particle-1 · Free" }
        // Keep the provider in the label. Two providers can offer the same ID.
        let parts = id.split(separator:"/", maxSplits:1)
        let name = String(parts.last ?? "")
        let label: String
        if name.hasPrefix("gpt-") {
            label = "GPT-" + name.dropFirst(4).split(separator:"-").map { $0.capitalized }.joined(separator:" ")
        } else if name.hasPrefix("deepseek-") {
            label = "DeepSeek " + name.dropFirst(9).split(separator:"-").map { $0.capitalized }.joined(separator:" ")
        } else if name.hasPrefix("swe-2-1-") {
            label = "SWE-2.1 " + name.dropFirst(8).split(separator:"-").map { $0.capitalized }.joined(separator:" ")
        } else { label = name }
        return parts.count > 1 ? "\(label) · \(parts[0])" : label
    }

    private static func codex(_ root:[String:Any]) -> [Self] {
        var ids = Set<String>()
        return (root["models"] as? [[String:Any]] ?? []).compactMap { item in
            guard let id = item["slug"] as? String, ModelChoice.validID(id),
                  (item["visibility"] as? String ?? "list") == "list", ids.insert(id).inserted else { return nil }
            let levels = (item["supported_reasoning_levels"] as? [[String:Any]])?.compactMap { $0["effort"] as? String }
            let allowed = AgentKind.codex.reasoningLevels
            return Self(id:id,levels:levels?.filter(allowed.contains) ?? allowed)
        }
    }

    static func cache(_ kind: AgentKind, environment: [String:String]) -> [Self] {
        let home = environment["HOME"] ?? NSHomeDirectory()
        func object(_ path: String) -> [String:Any] {
            guard let file = FileHandle(forReadingAtPath:path) else { return [:] }
            defer { try? file.close() }
            guard let data = try? file.read(upToCount:8*1024*1024),
                  let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return [:] }
            return root
        }
        var list = [Self]()
        var ids = Set<String>()
        func add(_ id:String,_ levels:[String]) {
            guard ModelChoice.validID(id), ids.insert(id).inserted else { return }
            list.append(Self(id:id,levels:levels))
        }
        switch kind {
        case .codex:
            let root = environment["CODEX_HOME"] ?? home + "/.codex"
            return codex(object(root + "/models_cache.json"))
        case .pi:
            let root = environment["PI_CODING_AGENT_DIR"] ?? home + "/.pi/agent"
            let custom = object(root + "/models.json")["providers"] as? [String:Any] ?? [:]
            for providers in [custom,object(root + "/models-store.json")] {
                for provider in providers.keys.sorted() {
                    guard let source = providers[provider] as? [String:Any],
                          let models = source["models"] as? [[String:Any]] else { continue }
                    for item in models {
                        guard let id = item["id"] as? String else { continue }
                        let map = item["thinkingLevelMap"] as? [String:Any] ?? [:]
                        let levels = kind.reasoningLevels.filter { level in
                            if item["reasoning"] as? Bool == false || map[level] is NSNull { return false }
                            if level == "max" || level == "xhigh" { return map.isEmpty || map[level] != nil }
                            return true
                        }
                        add(provider + "/" + id,levels)
                    }
                }
            }
        case .claude:
            for id in ["opus","sonnet","haiku"] { add(id,kind.reasoningLevels) }
        case .agentastic:
            add(ModelChoice.particle,ModelChoice.particleLevels)
        case .devin:
            // Devin encodes reasoning and speed in the variant UID itself.
            for level in ["max","xhigh","high","medium","low"] { add("swe-2-1-" + level,[]) }
        default: break
        }
        return list
    }

    // Ask only for model names, from HOME, never from an untrusted project.
    // No login, prompt, shell, or inference is needed to populate the menu.
    static func discover(_ kind:AgentKind, runtime:AgentRuntime, cached:[Self]) -> [Self] {
        let args: [String]
        switch kind {
        case .codex where cached.isEmpty: args = ["debug","models","--bundled"]
        case .pi: args = ["--offline","--no-extensions","--no-mcp","--list-models"]
        case .opencode,.agy: args = ["models"]
        case .cursor: args = ["--list-models"]
        case .agentastic: args = ["debug","models","--offline"]
        case .devin: args = ["models","list","--format","json","--process-model","in-process"]
        default: return cached
        }
        guard let bin = runtime.binary(kind),let home = runtime.environment["HOME"] else { return cached }
        let process = Process()
        process.executableURL = URL(fileURLWithPath:bin)
        process.currentDirectoryURL = URL(fileURLWithPath:home)
        process.arguments = args
        var env = runtime.environment
        env["NO_COLOR"] = "1"
        env["OPENCODE_DISABLE_MODELS_FETCH"] = "1"
        env["OPENCODE_DISABLE_AUTOUPDATE"] = "1"
        process.environment = env
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return cached }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+8,execute:timeout)
        defer { timeout.cancel() }
        var data = Data()
        while let bytes = try? pipe.fileHandleForReading.read(upToCount:16384), !bytes.isEmpty {
            if data.count + bytes.count > 8*1024*1024 {
                pipe.fileHandleForReading.closeFile()
                if process.isRunning { process.terminate() }
                return cached
            }
            data.append(bytes)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return cached }
        if kind == .codex, let catalog = try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
            return codex(catalog)
        }
        let items = parse(String(decoding:data,as:UTF8.self),for:kind,cached:cached)
        return items.isEmpty ? cached : items
    }

    static func parse(_ output:String, for kind:AgentKind, cached:[Self]) -> [Self] {
        var seen = Set<String>()
        var results = [Self]()
        if kind == .agentastic {
            guard let catalog = try? JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any],
                  let models = catalog["models"] as? [[String:Any]] else { return cached }
            // The direct particle/particle-1 provider is separate from the free route.
            results = [Self(id:ModelChoice.particle, levels:ModelChoice.particleLevels)]
            for row in models {
                guard let id = row["slug"] as? String, id.hasPrefix("agentastic:"),
                      id != ModelChoice.particle, id != "agentastic:code-free",
                      row["visibility"] as? String == "list", ModelChoice.validID(id), seen.insert(id).inserted else { continue }
                let levels = (row["supported_reasoning_levels"] as? [[String:Any]] ?? []).compactMap { $0["effort"] as? String }
                results.append(Self(id:id, levels:levels.filter(kind.reasoningLevels.contains)))
            }
            return results
        }
        if kind == .devin {
            guard let root = try? JSONSerialization.jsonObject(with:Data(output.utf8)) as? [String:Any],
                  let families = root["families"] as? [[String:Any]] else { return [] }
            for family in families {
                for variant in family["variants"] as? [[String:Any]] ?? [] {
                    guard let id = variant["model_uid"] as? String,
                          ModelChoice.validID(id), seen.insert(id).inserted else { continue }
                    results.append(Self(id:id, levels:[]))
                }
            }
            return results.sorted { a,b in
                let first = "swe-2-1-max"
                return b.id != first && (a.id == first || a.id < b.id)
            }
        }
        for line in output.split(whereSeparator:\.isNewline) {
            let parts = line.split(whereSeparator:\.isWhitespace)
            guard let first = parts.first else { continue }
            var levels = kind.reasoningLevels
            let id: String
            switch kind {
            case .pi:
                guard parts.count >= 6, ["yes","no"].contains(parts[4]) else { continue }
                id = "\(first)/\(parts[1])"
                if parts[4] == "no" { levels = [] }
                else if let model = cached.first(where:{ $0.id == id }) { levels = model.levels }
            case .opencode:
                guard parts.count == 1, first.contains("/") else { continue }
                id = String(first)
            case .agy,.cursor:
                guard first.contains("-") || first.contains(".") || parts.count == 1 else { continue }
                id = String(first)
            default: continue
            }
            guard ModelChoice.validID(id),seen.insert(id).inserted else { continue }
            results.append(Self(id:id,levels:levels))
        }
        return results
    }
}
