import Foundation
import SQLite3

struct Meter: Sendable {
    let input: Int, cached: Int, output: Int
    var price: Double?
    let writes: Int, longWrites: Int
    init?(_ input: Int?, _ cached: Int?, _ output: Int?, _ price: Double? = nil, writes:Int = 0, longWrites:Int = 0) {
        guard let input, let cached, let output, (0...1_000_000_000_000).contains(input),
              (0...input).contains(cached), (0...1_000_000_000_000).contains(output),
              (0...(input-cached)).contains(writes), (0...writes).contains(longWrites) else { return nil }
        self.writes = writes
        self.longWrites = longWrites
        self.input = input
        self.cached = cached
        self.output = output
        self.price = price.flatMap { $0.isFinite && (0...1_000_000).contains($0) ? $0 : nil }
    }
    var label: String {
        let cost = price.map { value in
            let amount = value.formatted(.currency(code:"USD").precision(.fractionLength(4)))
            return L("   ·   \(amount) по оценке CLI", "   ·   \(amount) estimated by CLI")
        } ?? ""
        return L("Вход \(input.formatted())   ·   из кеша \(cached.formatted())   ·   выход \(output.formatted())",
                 "Input \(input.formatted())   ·   cached \(cached.formatted())   ·   output \(output.formatted())") + cost
    }
}

extension TeamReport {
    var meter: Meter? { Meter(usage?.input,usage?.cached,usage?.output,costUSD) }
}

struct UsageEntry: Sendable {
    let date: Date
    let device: String
    let project: String
    let agent: AgentKind
    var model: String?
    let worker: Bool
    var meter: Meter?
    var aggregate = false
    var over272k: StationTokenUsage? = nil
    var projectID: UUID? = nil
    var leaderID: UUID? = nil
    var role: UsageRole { worker ? .worker : (leaderID == nil ? .solo : .orchestrator) }
}

struct UsageTotals: Equatable, Sendable {
    var input: Int64 = 0, cached: Int64 = 0, output: Int64 = 0
    var cost: Double = 0
    var measured = 0, priced = 0
    let count: Int
    init(_ rows: [UsageEntry]) {
        count = rows.count
        for row in rows {
            guard let m = row.meter else { continue }
            measured += 1
            input += Int64(m.input)
            cached += Int64(m.cached)
            output += Int64(m.output)
            if let value = m.price { cost += value; priced += 1 }
        }
    }
    var fields: [String] {
        let tokens = [input,cached,output].map { measured == 0 ? "—" : $0.formatted() }
        let small = cost > 0 && cost < 0.001
        let amount = (small ? 0.001 : cost).formatted(.currency(code:"USD").precision(.fractionLength(3)))
        let usd = priced == 0 ? "—" : (small ? "<" : "") + amount + (priced < count ? "*" : "")
        return tokens + [usd]
    }
}

// Read only threads belonging to the selected Preview projects. Never export
// messages, commands or raw CLI logs. The settings page keeps only the counters.
// No chat content on disk or in the cache. A rotation, append, replacement or
// permission change invalidates the per-file counters. NSCache can evict at any time.
private final class CountedUsage {
    let entries:[UsageEntry]
    let limits: [QuotaReading]
    init(_ entries:[UsageEntry], _ limits:[QuotaReading]) { self.entries = entries; self.limits = limits }

    static let cache:NSCache<NSString,CountedUsage> = {
        let cache = NSCache<NSString,CountedUsage>()
        cache.countLimit = 128
        cache.totalCostLimit = 100_000
        return cache
    }()
    static func key(_ file:URL,_ project:UUID,_ kind:AgentKind,_ model:String?) -> NSString? {
        var st = stat()
        guard lstat(file.path,&st) == 0,st.st_mode & S_IFMT == S_IFREG,st.st_uid == geteuid(),
              st.st_mode & S_IRUSR != 0 else { return nil }
        let m = st.st_mtimespec, c = st.st_ctimespec
        let version = "\(st.st_dev)/\(st.st_ino)/\(st.st_size)/\(m.tv_sec)/\(m.tv_nsec)/\(c.tv_sec)/\(c.tv_nsec)"
        return "\(project.uuidString)/\(kind.rawValue)/\(version)/\(model ?? "")" as NSString
    }
}

struct UsageReader {
    typealias JSON = [String:Any]
    let env: [String:String]
    let projects: [Project]
    let reports: [UUID:URL]
    let remote: [UUID:[TeamReport]]
    var stationUsage: [UUID:[StationUsageRow]] = [:]

    func collect() -> [UsageEntry] { snapshot().rows }

    func snapshot() -> UsageSnapshot {
        var result = UsageSnapshot()
        var jobs = Set<String>()
        var windows = [String:[ClosedRange<TimeInterval>]]()
        func key(_ device: String, _ profile: AgentKind, _ thread: String) -> String {
            device + "/" + profile.rawValue + "/" + (profile == .opencode ? thread : thread.lowercased())
        }
        var loads = [UsageLoad]()
        for p in projects {
            if Task.isCancelled { return UsageSnapshot() }
            let device = p.remote?.host ?? L("Этот Mac", "This Mac")
            let tasks = remote[p.id] ?? reports[p.id].map { TeamReport.recent($0,limit:2000) } ?? []
            var observed = [AgentKind:(running:Int,idle:Int)]()
            var observedKinds = [AgentKind]()
            func count(_ kind: AgentKind, running: Bool) {
                if observed[kind] == nil { observedKinds.append(kind); observed[kind] = (0,0) }
                var value = observed[kind]!
                if running { value.running += 1 } else { value.idle += 1 }
                observed[kind] = value
            }
            let boundUsage = stationUsage[p.id]
            for job in tasks where jobs.insert(p.id.uuidString + job.id).inserted {
                if job.running { count(job.profile,running:true) }
                else if job.status == "idle" { count(job.profile,running:false) }
                if boundUsage != nil { continue }
                let leader = job.leader.flatMap(UUID.init(uuidString:))
                func append(_ date: Date, _ model: String?, _ meter: Meter?, aggregate:Bool = false) {
                    result.rows.append(UsageEntry(date:date,device:device,project:p.title,agent:job.profile,
                        model:model ?? job.requestedModel,worker:true,meter:meter,aggregate:aggregate,projectID:p.id,leaderID:leader))
                }
                if let thread = job.thread, UUID(uuidString:thread) != nil || HistoryLink.validOpenCode(thread) {
                    let k = key(device,job.profile,thread)
                    let earlier = windows[k] ?? []
                    let interval = job.started...max(job.started,job.finished ?? .greatestFiniteMagnitude)
                    windows[k,default:[]].append(interval)
                    if job.interactive == true, job.meter == nil, p.remote == nil {
                        var folder = p.path
                        if job.branch != nil, let dir = reports[p.id], job.id.count == 24, job.id.allSatisfy(\.isHexDigit) {
                            folder = dir.appendingPathComponent("worktrees").appendingPathComponent(job.id).path
                        }
                        let id = job.profile == .opencode ? thread : thread.lowercased()
                        let native = local(id,kind:job.profile,project:p,history:nil,limits:&result.limits,workerFolder:folder)
                            .filter { row in
                                let t = row.date.timeIntervalSince1970
                                return interval.contains(t) && !earlier.contains { $0.contains(t) }
                            }
                        if !native.isEmpty {
                            for turn in native { append(turn.date,turn.model,turn.meter) }
                            continue
                        }
                    }
                }
                if let total = job.meter, let points = job.samples, !points.isEmpty, points.count <= 96 {
                    var a = total.input, b = total.cached, c = total.output, price = total.price
                    var turns = [(Date,String?,Meter)]()
                    for sample in points {
                        let u = sample.usage
                        guard let meter = Meter(u.input,u.cached,u.output,sample.costUSD),
                              (job.started...(max(job.started,job.finished ?? .greatestFiniteMagnitude))).contains(sample.time)
                        else { break }
                        a -= u.input; b -= u.cached; c -= u.output
                        if let cost = price { price = cost - (meter.price ?? 0) }
                        turns.append((Date(timeIntervalSince1970:sample.time),sample.model,meter))
                    }
                    // Older builds and long sessions may have just the
                    // aggregate for the beginning of the conversation.
                    if turns.count == points.count, (price ?? 0) >= -0.000001,
                       let rest = Meter(a,b,c,price.map { max(0,$0) }) {
                        if a+c > 0 || (price ?? 0) > 0.000001 { append(Date(timeIntervalSince1970:job.started),job.requestedModel,rest,aggregate:true) }
                        for turn in turns { append(turn.0,turn.1,turn.2) }
                        continue
                    }
                }
                append(Date(timeIntervalSince1970:job.started),job.model,job.meter,aggregate:true)
            }
            if let boundUsage {
                let leader = p.leaderID ?? p.sessions.first?.id
                for row in boundUsage {
                    guard let role = UsageRole(rawValue:row.role), role != .solo else { continue }
                    let measured = row.usage != nil
                    let model = measured ? row.model : (row.model ?? row.requestedModel)
                    result.rows.append(UsageEntry(date:Date(timeIntervalSince1970:row.time),
                        device:device,project:p.title,agent:row.agent,model:model,
                        worker:role == .worker,meter:row.meter,aggregate:row.aggregate,over272k:row.over272k,
                        projectID:p.id,leaderID:leader))
                }
            }
            let rosterKinds = p.team?.roster.profiles ?? []
            if p.team != nil || !observed.isEmpty {
                var kinds = rosterKinds
                for kind in observedKinds where !kinds.contains(kind) { kinds.append(kind) }
                let agents = kinds.map { kind -> UsageAgentLoad in
                    let value = observed[kind] ?? (0,0)
                    return UsageAgentLoad(agent:kind,running:value.running,idle:value.idle)
                }
                let running = agents.reduce(0) { $0 + $1.running }
                let idle = agents.reduce(0) { $0 + $1.idle }
                loads.append(UsageLoad(projectID:p.id,projectTitle:p.title,device:device,
                    running:running,idle:idle,capacity:p.team?.roster.limit,agents:agents))
            }
        }
        result.loads = loads
        var coverage = [String:UsageSnapshot.Coverage]()
        for p in projects {
            for s in p.sessions where s.kind != .zsh {
                if Task.isCancelled { return UsageSnapshot() }
                if p.remote != nil {
                    if p.station != nil, s.id == (p.leaderID ?? p.sessions.first?.id),
                       let rows = stationUsage[p.id] {
                        result.sessions[s.id] = rows.contains { $0.role == "orchestrator" && $0.meter != nil }
                            ? .measured : .missing
                    } else { result.sessions[s.id] = .remoteSession }
                    continue
                }
                if [.agy,.cursor,.devin,.agentastic,.daimon].contains(s.kind) { result.sessions[s.id] = .unsupported; continue }
                result.sessions[s.id] = .missing
                var id = s.historyID
                if s.kind == .codex {
                    guard let marker = s.codexMarker, let uuid = CodexHistory.resolve(marker,in:p.url,env:env) else { continue }
                    id = uuid.lowercased()
                }
                let k = key(L("Этот Mac", "This Mac"),s.kind,id)
                if let prior = coverage[k] { result.sessions[s.id] = prior; continue }
                let covered = windows[k] ?? []
                let native = local(id,kind:s.kind,project:p,history:s.history,limits:&result.limits)
                if Task.isCancelled { return UsageSnapshot() }
                if !native.isEmpty { result.sessions[s.id] = .measured }
                for var row in native {
                    if covered.contains(where:{ $0.contains(row.date.timeIntervalSince1970) }) { continue }
                    row.projectID = p.id
                    if p.team?.leader == s.id { row.leaderID = s.id }
                    result.rows.append(row)
                }
                coverage[k] = result.sessions[s.id]
            }
        }
        return result
    }

    private func query(_ db: String, _ sql: String, _ id: String, row: (OpaquePointer) -> Void) {
        HistoryStore.select(db,sql,[id],row:row)
    }

    private func local(_ id: String, kind: AgentKind, project: Project, history:HistoryLink?, limits:inout [QuotaReading], workerFolder:String? = nil) -> [UsageEntry] {
        guard let home = env["HOME"] else { return [] }
        let root = workerFolder ?? project.path
        var file: URL?
        var model: String?
        var result = [UsageEntry]()
        func add(_ time:Date, _ name:String?, _ m:Meter?) {
            guard let m else { return }
            result.append(UsageEntry(date:time,device:L("Этот Mac", "This Mac"),project:project.title,agent:kind,
                                     model:name.map { String($0.prefix(100)) },worker:false,meter:m))
        }
        switch kind {
        case .codex:
            let base = env["CODEX_HOME"] ?? home + "/.codex"
            if let row = try? CodexIndex.lookup(env,"SELECT rollout_path,model FROM threads WHERE id = ? AND archived=0",[id]) {
                let item = URL(fileURLWithPath:row.first).standardizedFileURL
                let sessions = URL(fileURLWithPath:base + "/sessions",isDirectory:true).resolvingSymlinksInPath()
                let path = item.pathExtension == "zst" ? item.deletingPathExtension() : item
                if path.resolvingSymlinksInPath().path.hasPrefix(sessions.path+"/"),path.lastPathComponent.hasSuffix(id + ".jsonl") {
                    file = [path,path.appendingPathExtension("zst")].first(where:HistoryStore.regular)
                }
                model = row.second
            }
        case .claude:
            let slug = root.replacingOccurrences(of:"[^a-zA-Z0-9]",with:"-",options:.regularExpression)
            file = URL(fileURLWithPath:(env["CLAUDE_CONFIG_DIR"] ?? home+"/.claude") + "/projects/\(slug)/\(id).jsonl")
        case .pi:
            if let history { file = HistoryStore(env).piFile(history,cwd:root);break }
            let base = (env["PI_CODING_AGENT_DIR"] ?? home + "/.pi/agent") + "/sessions"
            let slug = "--" + root.dropFirst().replacingOccurrences(of:"/",with:"-") + "--"
            let dir = URL(fileURLWithPath:base,isDirectory:true).appendingPathComponent(slug)
            let matches = (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil))?.filter {
                $0.lastPathComponent.hasSuffix("_\(id).jsonl")
            } ?? []
            if matches.count == 1 { file = matches.first }
        case .opencode:
            let db = (env["XDG_DATA_HOME"] ?? home + "/.local/share") + "/opencode/opencode.db"
            // Current releases keep provider IDs inside a model object and
            // the role in a typed column. Query just one schema per session.
            var v2 = false
            query(db,"SELECT 1 FROM session_v2 WHERE id=? LIMIT 1",id) { _ in v2 = true }
            let sql = v2 ? """
              SELECT time_created,json_extract(data,'$.model.id'),json_extract(data,'$.tokens'),json_extract(data,'$.cost')
              FROM session_message WHERE session_id = ? AND type='assistant'
              """ : """
              SELECT time_created,json_extract(data,'$.modelID'),json_extract(data,'$.tokens'),json_extract(data,'$.cost')
              FROM message WHERE session_id = ? AND json_extract(data,'$.role')='assistant'
              """
            query(db,sql,id) { row in
                guard let raw = sqlite3_column_text(row,2),
                      let u = try? JSONSerialization.jsonObject(with:Data(String(cString:raw).utf8)) as? JSON else { return }
                let cache = u["cache"] as? JSON
                let name = sqlite3_column_text(row,1).map { String(cString:$0) }
                let price = sqlite3_column_type(row,3) == SQLITE_NULL ? nil : sqlite3_column_double(row,3)
                add(Date(timeIntervalSince1970:sqlite3_column_double(row,0)/1000),name,
                    Self.meter(u["input"],u["output"],cache?["read"],cache?["write"],u["reasoning"],price))
            }
            return result
        default: return []
        }
        guard let file, !Task.isCancelled else { return [] }
        let originalModel = model
        let key = CountedUsage.key(file,project.id,kind,model)
        if let key,let hits = CountedUsage.cache.object(forKey:key) { limits += hits.limits; return hits.entries }
        var readings = [String:QuotaReading]()
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let seconds = ISO8601DateFormatter()
        var messages = Set<String>()
        var lastCount: Int?
        let completed = Self.lines(file,codex:kind == .codex) { item in
            guard let stamp = item["timestamp"] as? String, let time = parser.date(from:stamp) ?? seconds.date(from:stamp) else { return }
            if kind == .codex, let payload = item["payload"] as? JSON {
                if item["type"] as? String == "turn_context" { model = payload["model"] as? String ?? model }
                guard item["type"] as? String == "event_msg", payload["type"] as? String == "token_count" else { return }
                if let info = payload["rate_limits"] as? JSON {
                    for q in QuotaReading.read(info,time:time) {
                        let key = q.limit+"/"+q.period
                        if readings[key].map({ $0.observed > time }) != true { readings[key] = q }
                    }
                }
                guard
                      let info = payload["info"] as? JSON, let u = info["last_token_usage"] as? JSON,
                      let total = (info["total_token_usage"] as? JSON)?["total_tokens"] as? Int, total != lastCount else { return }
                lastCount = total
                add(time,model,Meter(u["input_tokens"] as? Int,u["cached_input_tokens"] as? Int,u["output_tokens"] as? Int))
            } else if let msg = item["message"] as? JSON, msg["role"] as? String == "assistant", let u = msg["usage"] as? JSON {
                if let key = (msg["id"] ?? item["id"]) as? String, !messages.insert(key).inserted { return }
                let name = msg["model"] as? String
                if kind == .pi {
                    add(time,name,Self.meter(u["input"],u["output"],u["cacheRead"],u["cacheWrite"],nil,(u["cost"] as? JSON)?["total"] as? Double))
                } else if kind == .claude {
                    add(time,name,Self.meter(u["input_tokens"],u["output_tokens"],u["cache_read_input_tokens"],u["cache_creation_input_tokens"],nil,nil,
                        longWrites:(u["cache_creation"] as? JSON)?["ephemeral_1h_input_tokens"] as? Int ?? 0))
                }
            }
        }
        guard completed else { return [] }
        limits += readings.values
        if let key, key == CountedUsage.key(file,project.id,kind,originalModel) {
            CountedUsage.cache.setObject(CountedUsage(result,Array(readings.values)),forKey:key,cost:max(1,result.count))
        }
        return result
    }
    private static func meter(_ input:Any?, _ output:Any?, _ read:Any?, _ write:Any?, _ extra:Any?, _ cost: Double?, longWrites:Int = 0) -> Meter? {
        guard let a = input as? Int, let b = output as? Int else { return nil }
        let parts = [a,b,read as? Int ?? 0,write as? Int ?? 0,extra as? Int ?? 0]
        guard parts.allSatisfy({ (0...1_000_000_000_000).contains($0) }) else { return nil }
        return Meter(a+parts[2]+parts[3],parts[2],b+parts[4],cost,writes:parts[3],longWrites:longWrites)
    }
    private static func lines(_ file: URL, codex:Bool, consume:(JSON) -> Void) -> Bool {
        let fd = open(file.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var meta = stat()
        guard fstat(fd,&meta) == 0, meta.st_mode & S_IFMT == S_IFREG, meta.st_uid == geteuid() else { return false }
        var decompressor:Process?
        var source = handle
        if codex && file.pathExtension == "zst" {
            let tools = ["/usr/bin/zstd","/opt/homebrew/bin/zstd","/usr/local/bin/zstd"]
            guard let bin = tools.first(where:FileManager.default.isExecutableFile(atPath:)) else { return false }
            let zstd = Process(), pipe = Pipe()
            zstd.executableURL = URL(fileURLWithPath:bin)
            zstd.arguments = ["-dcq","-M128MB"]
            zstd.environment = ["PATH":"/usr/bin:/bin"]
            zstd.standardInput = handle
            zstd.standardOutput = pipe
            zstd.standardError = FileHandle.nullDevice
            do { try zstd.run() } catch { return false }
            decompressor = zstd
            source = pipe.fileHandleForReading
        }
        defer {
            try? source.close()
            if Task.isCancelled,let decompressor,decompressor.isRunning { decompressor.terminate() }
            decompressor?.waitUntilExit()
        }
        // Discard non-meter lines before parsing. The native logs can contain
        // many GB of tool output, which must never become a usage cache.
        let needle = Data("\"token_count\"".utf8), context = Data("\"turn_context\"".utf8)
        var line = Data(), skip = false
        while !Task.isCancelled {
            let data:Data
            do {
                guard let chunk = try source.read(upToCount:131072),!chunk.isEmpty else { break }
                data = chunk
            } catch { return false }
            var offset = data.startIndex
            while offset < data.endIndex {
                let end = data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) -> Int in
                    let base = raw.baseAddress!
                    guard let next = memchr(base.advanced(by:offset-data.startIndex),10,data.endIndex-offset) else { return data.endIndex }
                    return data.startIndex + base.distance(to:UnsafeRawPointer(next))
                }
                if line.count + end - offset > 1_048_576 { skip = true }
                if !skip { line.append(data[offset..<end]) }
                if end == data.endIndex { break }
                if !skip, !codex || line.prefix(512).range(of:needle) != nil || line.prefix(512).range(of:context) != nil,
                   let item = try? JSONSerialization.jsonObject(with:line) as? JSON { consume(item) }
                line.removeAll(keepingCapacity:true)
                skip = false
                offset = end+1
            }
        }

        guard !Task.isCancelled else { return false }
        if let decompressor {
            decompressor.waitUntilExit()
            guard decompressor.terminationStatus == 0 else { return false }
        }
        return true
    }
}
