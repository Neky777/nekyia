import Foundation

/// Fact-only return-to-work brief assembled from reports already loaded by the
/// worker feeds. It performs no I/O, never infers approval or completion from
/// silence, and keeps unknown facts unknown. Every item maps to an existing
/// Overview action so the page can drill into the exact job or project.
struct OverviewBrief: Encodable, Equatable {
    enum Group: String, Encodable {
        case needs, stopped, ongoing, done, unknown
    }

    struct Item: Encodable, Equatable {
        let group: Group
        let id: UUID
        let job: String?
        let action: String
        let icon: String
        let task: String?
        let state: String
        let context: String?
        let time: Double?
        let live: Bool
        let request: String?
        // Local ordering helpers. They never leave the app.
        let rank: Int
        let order: Int

        private enum CodingKeys: String, CodingKey {
            case group, id, job, action, icon, task, state, context, time, live, request
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(group, forKey: .group)
            try values.encode(id, forKey: .id)
            try values.encodeIfPresent(job, forKey: .job)
            try values.encode(action, forKey: .action)
            try values.encode(icon, forKey: .icon)
            try values.encodeIfPresent(task, forKey: .task)
            try values.encode(state, forKey: .state)
            try values.encodeIfPresent(context, forKey: .context)
            try values.encodeIfPresent(time, forKey: .time)
            try values.encode(live, forKey: .live)
            try values.encodeIfPresent(request, forKey: .request)
        }
    }

    private(set) var items = [Item]()

    // Follow the event timestamps the Overview already trusts: reject missing,
    // non-positive and far-future values instead of presenting them as facts.
    private static func valid(_ value: TimeInterval?, now: TimeInterval) -> Double? {
        guard let value, value.isFinite, value > 0, value <= now + 120 else { return nil }
        return value
    }

    private static func task(_ job: TeamReport) -> String {
        let raw = job.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let clean = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            .map(String.init).joined().trimmingCharacters(in: .whitespacesAndNewlines).prefix(84))
        return clean.isEmpty ? job.profileTitle : clean
    }

    private static func priority(_ group: Group) -> Int {
        switch group {
        case .needs: return 0
        case .stopped: return 1
        case .ongoing: return 2
        case .done: return 3
        case .unknown: return 4
        }
    }

    private static func open(_ job: TeamReport) -> Bool {
        job.status == "running" || job.status == "idle"
    }

    private static func statusContext(_ status: String) -> String? {
        switch status {
        case "running": return L("В работе", "Running")
        case "idle": return L("Ответил · сеанс открыт", "Replied · session open")
        default: return nil
        }
    }

    mutating func add(_ project: OverviewData.ProjectInfo, jobs: [TeamReport], loaded: Bool,
                      now: Double, availability: ReportAvailability? = nil) {
        let id = project.id
        func append(_ group: Group, job: String?, action: String, icon: String = "team",
                    task: String?, state: String, context: String? = nil,
                    time: Double?, live: Bool, rank: Int = 0, request: String? = nil) {
            items.append(Item(group: group, id: id, job: job, action: action, icon: icon,
                              task: task, state: state, context: context, time: time,
                              live: live, request: request, rank: rank, order: items.count))
        }

        // A leader-backed project without a WorkerFeed is unknown, not idle.
        if project.leaderID != nil && !loaded {
            let remote = project.remote
            let retry = availability?.phase == .disconnected
            append(.unknown, job: nil, action: retry ? "reconnect" : "project",
                   icon: remote ? "server" : "team", task: nil,
                   state: availability?.notice(remote:remote) ?? L("Отчёты не загружены", "Reports not loaded"),
                   time: nil, live: true)
        }
        guard loaded else { return }

        // Paired stations keep their own project view, like the activity feed.
        let station = project.station
        let reportAction = station ? "project" : "reports"
        for job in jobs where job.replacement == nil {
            let task = Self.task(job)
            let blocked = job.needsHelp
            let open = Self.open(job)
            let blocker = blocked ? (job.blockerLabel ?? L("Заблокировано", "Blocked")) : nil
            let requestContext = blocker ?? Self.statusContext(job.status)

            let merged = job.mergedLabel
            if !station && merged == nil {
                if let time = Self.valid(job.messageAt, now: now) {
                    append(.needs, job: job.id, action: "messages", task: task,
                           state: L("Сообщение для тебя", "Message for you"),
                           context: requestContext, time: time, live: open, rank: 1)
                }
                if let time = Self.valid(job.helpAt, now: now) {
                    append(.needs, job: job.id, action: "messages", task: task,
                           state: L("Просьба о помощи", "Help request"),
                           context: requestContext, time: time, live: open, rank: 2)
                }
                // A blocker also stamps resourceAt; show it once, as the blocker.
                if !blocked, let time = Self.valid(job.resourceAt, now: now) {
                    append(.needs, job: job.id, action: "resources", task: task,
                           state: L("Запрос ресурсов", "Resource request"),
                           context: requestContext, time: time, live: open, rank: 3)
                }
            }
            if let blocker {
                let time = Self.valid(job.hintTime, now: now)
                    ?? Self.valid(job.resourceAt, now: now)
                    ?? Self.valid(job.finished, now: now)
                    ?? Self.valid(job.repliedAt, now: now)
                append(.needs, job: job.id, action: reportAction, task: task, state: blocker,
                       context: job.hint != nil ? job.profile.title : Self.statusContext(job.status),
                       time: time, live: true, rank: 0,
                       request: station ? nil : job.blockerRequest(now:now))
                continue
            }

            if let decision = job.decisionLabel {
                append(.needs, job: job.id, action: reportAction, task: task, state: decision,
                       context: job.profile.title,
                       time: Self.valid(job.repliedAt, now: now) ?? Self.valid(job.finished, now: now),
                       live: open, rank: 1)
                continue
            }
            if let merged {
                append(.done, job: job.id, action: reportAction, task: task, state: merged,
                       context: job.profile.title,
                       time: Self.valid(job.finished, now: now) ?? Self.valid(job.repliedAt, now: now),
                       live: open)
                continue
            }
            switch job.status {
            case "running":
                append(.ongoing, job: job.id, action: reportAction, task: task,
                       state: L("В работе", "Running"),
                       time: Self.valid(job.recordedStart, now: now), live: true, rank: 0)
            case "idle":
                append(.ongoing, job: job.id, action: reportAction, task: task,
                       state: L("Ответил · сеанс открыт", "Replied · session open"),
                       time: Self.valid(job.repliedAt, now: now)
                           ?? Self.valid(job.recordedStart, now: now),
                       live: true, rank: 1)
            case "done":
                if let time = Self.valid(job.finished, now: now) {
                    append(.done, job: job.id, action: reportAction, task: task,
                           state: L("Готово", "Done"), time: time, live: false)
                } else {
                    append(.unknown, job: job.id, action: reportAction, task: task,
                           state: L("Готово · время неизвестно", "Done · time unknown"),
                           time: Self.valid(job.repliedAt, now: now), live: false)
                }
            case "failed", "interrupted", "cancelled":
                append(.stopped, job: job.id, action: reportAction, task: task,
                       state: job.stateLabel, time: Self.valid(job.finished, now: now), live: false)
            default:
                append(.unknown, job: job.id, action: reportAction, task: task,
                       state: L("Неизвестный статус", "Unknown state"),
                       time: Self.valid(job.finished, now: now) ?? Self.valid(job.repliedAt, now: now),
                       live: false)
            }
        }
    }

    mutating func finish() {
        items.sort { a, b in
            let left = Self.priority(a.group), right = Self.priority(b.group)
            if left != right { return left < right }
            // Active work first; newer facts first; deterministic fallback.
            if a.group == .ongoing && a.rank != b.rank { return a.rank < b.rank }
            let at = a.time ?? -Double.infinity, bt = b.time ?? -Double.infinity
            if at != bt { return at > bt }
            if a.rank != b.rank { return a.rank < b.rank }
            return a.order < b.order
        }
    }
}
