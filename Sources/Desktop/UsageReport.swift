import Foundation

enum UsagePeriod: Int, CaseIterable, Sendable {
    case today, week, month, all

    var title: String {
        switch self {
        case .today: return L("Сегодня", "Today")
        case .week: return L("7 дней", "7 days")
        case .month: return L("30 дней", "30 days")
        case .all: return L("Всё", "All")
        }
    }

    var days: Int? {
        switch self {
        case .today: return 1
        case .week: return 7
        case .month: return 30
        case .all: return nil
        }
    }

    func includes(_ date: Date, through now: Date, calendar: Calendar = .current) -> Bool {
        datePredicate(through:now,calendar:calendar)(date)
    }

    // Resolve civil-day boundaries once per filter pass, including DST transitions.
    fileprivate func datePredicate(through now: Date, calendar: Calendar) -> (Date) -> Bool {
        guard let days else { return { _ in true } }
        guard let start = calendar.date(byAdding:.day,value:1-days,to:calendar.startOfDay(for:now)) else {
            return { _ in false }
        }
        return { $0 >= start && $0 <= now }
    }
}

extension UsageDimension {
    var title: String {
        switch self {
        case .agent: return L("По агентам", "By agent")
        case .model: return L("По моделям", "By model")
        case .device: return L("По устройствам", "By device")
        case .project: return L("По проектам", "By project")
        case .team: return L("По командам", "By team")
        case .role: return L("По ролям", "By role")
        case .roleModel: return L("Роль и модель", "Role and model")
        }
    }
}

extension UsageRole {
    var title: String {
        switch self {
        case .solo: return L("Самостоятельный", "Solo")
        case .orchestrator: return L("Оркестратор", "Orchestrator")
        case .worker: return L("Воркер", "Worker")
        }
    }
}

struct UsageFilter: Equatable, Sendable {
    var period: UsagePeriod
    var projectID: UUID?
    var device: String?
    var agent: AgentKind?
    var role: UsageRole?
    var model: String?

    init(period: UsagePeriod = .week, projectID: UUID? = nil, device: String? = nil,
         agent: AgentKind? = nil, role: UsageRole? = nil, model: String? = nil) {
        self.period = period
        self.projectID = projectID
        self.device = device
        self.agent = agent
        self.role = role
        self.model = model
    }

    func includes(_ row: UsageEntry, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        period.includes(row.date,through:now,calendar:calendar) && matchesDimensions(row)
    }

    fileprivate func matchesDimensions(_ row: UsageEntry) -> Bool {
        if let projectID, row.projectID != projectID { return false }
        if let device, row.device != device { return false }
        if let agent, row.agent != agent { return false }
        if let role, row.role != role { return false }
        if let model, (row.model ?? "—") != model { return false }
        return true
    }
}

enum UsageCostState: Equatable, Sendable {
    case none, unknown, partial, complete
}

extension UsageTotals {
    var tokens: Double { Double(input) + Double(output) }
    func share(of total: UsageTotals) -> Double? {
        guard measured > 0, total.tokens > 0 else { return nil }
        return tokens / total.tokens
    }
    var unmeasured: Int { max(0,count-measured) }
    var unpriced: Int { max(0,measured-priced) }
    var costState: UsageCostState {
        if count == 0 { return .none }
        if priced == 0 { return .unknown }
        return priced >= count ? .complete : .partial
    }

    // Keep the established `fields` API intact, while making partial token
    // coverage visible where the interface explicitly asks for it.
    var coverageFields: [String] {
        var result = fields
        if measured > 0 && measured < count {
            for index in 0..<3 where result[index] != "—" { result[index] += "*" }
        }
        return result
    }
}

struct UsageCoverage: Equatable, Sendable {
    let records: Int
    let measured: Int
    let priced: Int
    let sessionMeasured: Int
    let sessionMissing: Int
    let sessionRemote: Int
    let sessionUnsupported: Int
    let unavailableHosts: [String]

    var unmeasured: Int { max(0,records-measured) }
    var unpriced: Int { max(0,measured-priced) }
    var missingPrices: Int { max(0,records-priced) }
    var sessions: Int { sessionMeasured+sessionMissing+sessionRemote+sessionUnsupported }
    var costState: UsageCostState {
        if records == 0 { return .none }
        if priced == 0 { return .unknown }
        return priced >= records ? .complete : .partial
    }
}

struct UsageDailyActivity: Equatable, Sendable {
    let date: Date
    let totals: UsageTotals
    var totalTokens: Int64 {
        let (value,overflow) = totals.input.addingReportingOverflow(totals.output)
        return overflow ? .max : value
    }
}

extension UsageSnapshot {
    func filtered(_ filter: UsageFilter, now: Date = Date(), calendar: Calendar = .current) -> UsageSnapshot {
        var result = self
        let inPeriod = filter.period.datePredicate(through:now,calendar:calendar)
        result.rows = rows.filter { inPeriod($0.date) && filter.matchesDimensions($0) }
        return result
    }

    func coverage(of rows: [UsageEntry], projects: [Project] = [],
                  filter: UsageFilter = UsageFilter()) -> UsageCoverage {
        let totals = UsageTotals(rows)
        var measured = 0, missing = 0, remote = 0, unsupported = 0
        let needsProjects = filter.projectID != nil || filter.device != nil || filter.agent != nil
        if projects.isEmpty && !needsProjects {
            for value in sessions.values {
                switch value {
                case .measured: measured += 1
                case .missing: missing += 1
                case .remoteSession: remote += 1
                case .unsupported: unsupported += 1
                }
            }
        } else {
            for project in projects {
                if let projectID = filter.projectID, project.id != projectID { continue }
                let device = project.remote?.host ?? L("Этот Mac", "This Mac")
                if let selected = filter.device, selected != device { continue }
                for session in project.sessions where session.kind != .zsh {
                    if let selected = filter.agent, session.kind != selected { continue }
                    guard let value = sessions[session.id] else { continue }
                    switch value {
                    case .measured: measured += 1
                    case .missing: missing += 1
                    case .remoteSession: remote += 1
                    case .unsupported: unsupported += 1
                    }
                }
            }
        }
        var hosts = Array(unavailableHosts).sorted()
        if !projects.isEmpty, let projectID = filter.projectID {
            if let project = projects.first(where: { $0.id == projectID }), let host = project.remote?.host {
                hosts = hosts.filter { $0 == host }
            } else {
                hosts = []
            }
        } else if let device = filter.device {
            hosts = hosts.filter { $0 == device }
        }
        return UsageCoverage(records:totals.count,measured:totals.measured,priced:totals.priced,
            sessionMeasured:measured,sessionMissing:missing,sessionRemote:remote,
            sessionUnsupported:unsupported,unavailableHosts:hosts)
    }
}

struct UsageReport: Sendable {
    let filter: UsageFilter
    let snapshot: UsageSnapshot
    let filtered: UsageSnapshot
    let totals: UsageTotals
    let activities: [UsageDailyActivity]
    let coverage: UsageCoverage
    let loads: [UsageLoad]
    let quotas: [QuotaReading]
    var rows: [UsageEntry] { filtered.rows }
    var unavailableHosts: [String] { coverage.unavailableHosts }

    init(snapshot: UsageSnapshot, projects: [Project] = [], filter: UsageFilter = UsageFilter(),
         now: Date = Date(), calendar: Calendar = .current) {
        self.filter = filter
        self.snapshot = snapshot
        var selected = snapshot.filtered(filter,now:now,calendar:calendar)
        let rows = selected.rows
        totals = UsageTotals(rows)
        if let days = filter.period.days {
            activities = selected.daily(days:days,through:now,calendar:calendar).compactMap { day, values in
                values.measured > 0 ? UsageDailyActivity(date:day,totals:values) : nil
            }
        } else {
            let byDay = Dictionary(grouping:rows) { calendar.startOfDay(for:$0.date) }
            activities = byDay.keys.sorted().compactMap { day in
                let values = UsageTotals(byDay[day] ?? [])
                return values.measured > 0 ? UsageDailyActivity(date:day,totals:values) : nil
            }
        }
        coverage = snapshot.coverage(of:rows,projects:projects,filter:filter)
        loads = Self.filteredLoads(snapshot.loads,filter:filter)
        selected.loads = loads
        filtered = selected
        let current = snapshot.quotas(at:now)
        let quotaAgent = filter.model == nil && (filter.agent == nil || filter.agent == .codex)
        let quotaDevice = filter.device == nil || filter.device == L("Этот Mac", "This Mac")
        quotas = quotaAgent && quotaDevice ? current : []
    }

    func grouped(by dimension: UsageDimension) -> [UsageKey:UsageTotals] {
        filtered.grouped(by:dimension)
    }

    private static func filteredLoads(_ source: [UsageLoad], filter: UsageFilter) -> [UsageLoad] {
        if filter.model != nil { return [] }
        if let role = filter.role, role != .worker { return [] }
        return source.compactMap { load in
            if let projectID = filter.projectID, load.projectID != projectID { return nil }
            if let device = filter.device, load.device != device { return nil }
            guard let agent = filter.agent else { return load }
            guard let match = load.agents.first(where: { $0.agent == agent }) else { return nil }
            let onlyAgent = load.agents.count == 1 && load.agents[0].agent == agent
            return UsageLoad(projectID:load.projectID,projectTitle:load.projectTitle,device:load.device,
                running:match.running,idle:match.idle,capacity:onlyAgent ? load.capacity : nil,agents:[match])
        }
    }
}
