import Foundation

struct WorkerUsagePoint: Decodable, Equatable {
    let time: TimeInterval
    let usage: TokenUsage
    let costUSD: Double?
    let model: String?
}

enum UsageRole: String, Sendable { case solo, orchestrator, worker }
enum UsageDimension: Sendable { case agent, model, device, project, team, role, roleModel }
struct UsageKey: Hashable, Sendable {
    let label: String
    let identity: UUID?
    let role: UsageRole?
    init(_ label: String, _ identity: UUID? = nil, role: UsageRole? = nil) {
        self.label = label; self.identity = identity; self.role = role
    }
}

struct QuotaReading: Equatable, Sendable {
    let limit: String
    let period: String
    let windowMinutes: Int?
    let usedPercent: Double
    let observed: Date
    let resets: Date?
    var remainingPercent: Double { max(0,100-usedPercent) }

    static func read(_ limits: [String:Any], time: Date) -> [Self] {
        let key = limits["limit_id"] as? String ?? "codex"
        guard key.count <= 80, key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return [] }
        return ["primary","secondary"].compactMap { period in
            guard let slot = limits[period] as? [String:Any], let used = slot["used_percent"] as? Double,
                  (0...100).contains(used) else { return nil }
            let span = (slot["window_minutes"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            let reset = (slot["resets_at"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970:$0) : nil }
            return Self(limit:key,period:period,windowMinutes:span,usedPercent:used,observed:time,resets:reset)
        }
    }
}

extension UsageTotals {
    var cacheShare: Double? { input > 0 ? Double(cached) / Double(input) : nil }
    var knownCost: Double? { priced > 0 ? cost : nil }
    var missingPrices: Int { count-priced }
}

struct UsageAgentLoad: Equatable, Sendable {
    let agent: AgentKind
    let running: Int
    let idle: Int
    var active: Int { running + idle }
}

struct UsageLoad: Equatable, Sendable {
    let projectID: UUID?
    let projectTitle: String
    let device: String
    let running: Int
    let idle: Int
    let capacity: Int?
    let agents: [UsageAgentLoad]
    var active: Int { running + idle }
    var free: Int? { capacity.map { max(0, $0 - active) } }
}

struct UsageSnapshot: Sendable {
    var rows = [UsageEntry]()
    var limits = [QuotaReading]()
    var unavailableHosts = Set<String>()
    // Inventory is separate from the series. A terminal with no readable
    // counters must not create a fictitious zero-token turn on today's chart.
    enum Coverage: Sendable { case measured, missing, remoteSession, unsupported }
    var sessions = [UUID:Coverage]()
    var loads = [UsageLoad]()

    // A quota snapshot is an observation, not a charge per turn.
    func quotas(at now: Date) -> [QuotaReading] {
        var newest = [String:QuotaReading]()
        for q in limits where q.observed <= now {
            let key = q.limit + "/" + q.period
            if newest[key].map({ $0.observed > q.observed }) != true { newest[key] = q }
        }
        return newest.keys.sorted().compactMap { key in
            guard let q = newest[key], q.resets.map({ $0 <= now }) != true else { return nil }
            return q
        }
    }

    func grouped(by dimension: UsageDimension, in range: Range<Date>? = nil) -> [UsageKey:UsageTotals] {
        let selected = range.map { span in rows.filter { span.contains($0.date) } } ?? rows
        return Dictionary(grouping:selected) { row -> UsageKey in
            switch dimension {
            case .device: return UsageKey(row.device)
            case .project: return UsageKey(row.project,row.projectID)
            case .agent: return UsageKey(row.agent.rawValue)
            case .role: return UsageKey(row.role.rawValue)
            case .roleModel: return UsageKey(row.model ?? "—",role:row.role)
            case .team: return row.role == .solo ? UsageKey("solo") : UsageKey(row.project,row.leaderID ?? row.projectID)
            case .model: return UsageKey(row.model ?? "—")
            }
        }.mapValues(UsageTotals.init)
    }

    // Calendar days can be 23 or 25 hours. Always return empty days too.
    func daily(days: Int, through now: Date, calendar: Calendar = .current) -> [(Date, UsageTotals)] {
        guard (1...3660).contains(days),
              let first = calendar.date(byAdding:.day,value:1-days,to:calendar.startOfDay(for:now)) else { return [] }
        let daysByDate = Dictionary(grouping:rows.filter { $0.date >= first && $0.date <= now }) {
            calendar.startOfDay(for:$0.date)
        }
        return (0..<days).compactMap { i in
            guard let date = calendar.date(byAdding:.day,value:i,to:first) else { return nil }
            let day = calendar.startOfDay(for:date)
            return (day,UsageTotals(daysByDate[day] ?? []))
        }
    }
}

extension UsageReader {
    // Requested explicitly. A normal refresh stays offline, using feed data.
    func includingRemoteHistory() -> UsageSnapshot {
        var jobs = remote
        var stationUsage = self.stationUsage
        var offline = Set<String>()
        for project in projects {
            if Task.isCancelled { return UsageSnapshot() }
            if let station = project.station {
                var loaded = false
                do {
                    jobs[project.id] = try PrismStationData.stationReports(station)
                    loaded = true
                } catch {}
                do {
                    stationUsage[project.id] = try PrismStationData.stationUsage(station)
                    loaded = true
                } catch {}
                if !loaded { offline.insert(project.remote?.host ?? station.target) }
                continue
            }
            guard let target = project.remote else { continue }
            do {
                let (header, stream) = try RemoteSSH(target).call("usage",["project":project.id.uuidString])
                defer { try? stream.close() }
                guard let n = header["bytes"] as? Int, (2...8*1024*1024).contains(n) else { throw SSHIssue() }
                jobs[project.id] = try JSONDecoder().decode([TeamReport].self,from: OpenSSH.read(stream,n))
            } catch { offline.insert(target.host) }
        }
        var snapshot = UsageReader(env:env,projects:projects,reports:reports,remote:jobs,stationUsage:stationUsage).snapshot()
        snapshot.unavailableHosts = offline
        return snapshot
    }
}
