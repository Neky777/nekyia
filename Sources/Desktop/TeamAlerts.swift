import Foundation

// Only opaque routing IDs and a fixed event kind may leave the app.
struct TeamAlert: Equatable {
    enum Kind: String {
        case completed, failed, interrupted, blocked, message, help, resource
        case setup, login, permission, possibleLimit = "possible_limit", quiet

        var hint: WorkerHint? { WorkerHint(rawValue:rawValue) }

        var body: String {
            switch self {
            case .setup, .login, .permission, .possibleLimit, .quiet:
                return hint?.label ?? L("Проверь терминал", "Check the worker terminal")
            case .completed: return L("Исполнитель завершил задание", "A worker finished a task")
            case .failed: return L("Ошибка при выполнении задания", "A worker task failed")
            case .interrupted: return L("Выполнение задания прервано", "A worker task was interrupted")
            case .blocked: return L("Исполнитель не может продолжить работу", "A worker is blocked")
            case .message: return L("У тебя новое сообщение от исполнителя", "A worker sent you a message")
            case .help: return L("В команде просят о помощи", "New team help request")
            case .resource: return L("Исполнитель запросил ресурсы", "A worker requested resources")
            }
        }

        var inboxSection: Int? {
            switch self {
            case .message, .help: return 2
            case .resource: return 1
            default: return nil
            }
        }
    }

    let job: String
    let kind: Kind

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 24 && id.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

// One cursor per feed. Refresh it even while banners are muted or the app is
// active, so enabling notifications or switching apps cannot replay old events.
struct TeamAlerts {
    private struct Cursor {
        var outcome: TeamAlert.Kind?
        var reply: TimeInterval = 0
        var message: TimeInterval = 0
        var help: TimeInterval = 0
        var resource: TimeInterval = 0
    }
    private var cursors = [String:Cursor]()
    private var since: TimeInterval?

    mutating func observe(_ jobs: [TeamReport], baseline: Bool, now: TimeInterval, help: [TeamAlert] = [], remote: Bool = false) -> [TeamAlert] {
        let seed = baseline || since == nil
        if seed { since = now.rounded(.down) }
        var alerts = seed ? [] : help
        for job in jobs where TeamAlert.validID(job.id) {
            let old = cursors[job.id]
            var cursor = old ?? Cursor()
            // A short task can start and finish between two directory events.
            // History rotating into the 40-row window must stay quiet.
            func fresh(_ time: TimeInterval?) -> Bool {
                guard let time else { return old != nil }
                return time > 0 && time <= now + 120 && (old != nil || time >= (since ?? now))
            }
            func advance(_ time: TimeInterval?, _ last: inout TimeInterval) -> Bool {
                guard let time, time > last, time <= now + 120 else { return false }
                last = time
                return fresh(time)
            }

            let message = advance(job.messageAt, &cursor.message)
            // Local feeds read unanswered requests from the inbox, including older holders.
            let request = remote && advance(job.helpAt, &cursor.help)
            let resource = advance(job.resourceAt, &cursor.resource)
            let reply = advance(job.repliedAt, &cursor.reply)
            let outcome: TeamAlert.Kind?
            if job.blocker != nil { outcome = .blocked }
            else if let hint = job.hint { outcome = TeamAlert.Kind(rawValue:hint.rawValue) }
            else {
                switch job.status {
                case "idle", "done": outcome = .completed
                case "failed": outcome = .failed
                case "interrupted": outcome = .interrupted
                default: outcome = nil
                }
            }
            cursor.outcome = outcome
            cursors[job.id] = cursor
            guard !seed, job.replacement == nil else { continue }

            // A blocker also writes resourceAt. Releasing an idle worker
            // changes its status to done without producing another reply.
            let askingForHelp = request || help.contains { $0.job == job.id && $0.kind == .help }
            if request { alerts.append(TeamAlert(job:job.id, kind:.help)) }
            if message { alerts.append(TeamAlert(job:job.id, kind:.message)) }
            if resource && outcome != .blocked { alerts.append(TeamAlert(job:job.id, kind:.resource)) }
            guard let outcome else { continue }
            let changed = old?.outcome != outcome
            let notify: Bool
            switch outcome {
            case .setup, .login, .permission, .possibleLimit, .quiet:
                notify = changed && fresh(job.hintTime ?? job.recordedStart)
            case .blocked: notify = !askingForHelp && (resource || (changed && fresh(job.resourceAt ?? job.started)))
            case .completed:
                notify = !request && !message && !resource && !help.contains(where: { $0.job == job.id }) &&
                    (reply || (changed && fresh(job.repliedAt ?? job.finished)))
            default: notify = changed && fresh(job.finished ?? job.started)
            }
            if notify { alerts.append(TeamAlert(job:job.id, kind:outcome)) }
        }
        if cursors.count > 160 {
            let current = Set(jobs.map(\.id))
            cursors = cursors.filter { current.contains($0.key) }
            since = now.rounded(.down)
        }
        return alerts
    }
}

// Directed help is recorded in the local inbox, independently of the worker
// report. Its writer atomically replaces the file. Check it on the existing
// directory refresh, off the main thread, and decode only routing metadata.
struct TeamAlertInbox {
    private struct Entry: Decodable {
        let seq: UInt64
        let kind: String
        let type, from, to: String?
        let ref: UInt64?
    }

    private var inode: ino_t?
    private var modified: timespec?
    private var sequence: UInt64?

    mutating func refresh(_ directory: URL) -> [TeamAlert] {
        let file = directory.appendingPathComponent(".inbox-v1")
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT && sequence == nil { sequence = 0 }
            return []
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_uid == geteuid(), st.st_nlink == 1,
              st.st_mode & S_IFMT == S_IFREG, st.st_mode & 0o077 == 0,
              st.st_size > 0, st.st_size <= 2 << 20 else { return [] }
        if inode == st.st_ino, modified?.tv_sec == st.st_mtimespec.tv_sec,
           modified?.tv_nsec == st.st_mtimespec.tv_nsec { return [] }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard let data = try? handle.read(upToCount:Int(st.st_size)), data.count == st.st_size,
              let rows = try? JSONDecoder().decode([Entry].self,from:data), rows.count <= 512 else { return [] }
        inode = st.st_ino
        modified = st.st_mtimespec
        let previous = sequence
        sequence = max(previous ?? 0, rows.last?.seq ?? 0)
        guard let previous, previous < (sequence ?? 0) else { return [] }

        let answered = Set(rows.compactMap { $0.type == "reply" ? $0.ref : nil })
        var seen = Set<String>()
        return rows.compactMap { row in
            guard row.seq > previous, row.kind == "message", row.type == "help",
                  !answered.contains(row.seq), let from = row.from, let to = row.to, from != to,
                  to == "lead" || TeamAlert.validID(to) else { return nil }
            let job = from == "lead" ? to : from
            guard TeamAlert.validID(job), seen.insert(job).inserted else { return nil }
            return TeamAlert(job:job,kind:.help)
        }
    }
}
