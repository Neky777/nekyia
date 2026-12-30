import AppKit

extension TeamReport {
    // jobs.rs uses Unix seconds with fractions. team_space::now() records
    // reply events in whole seconds. Never fill an open interval with "now".
    var validStart: TimeInterval? {
        guard let recordedStart, recordedStart > 0,
              recordedStart < Date.distantFuture.timeIntervalSince1970 else { return nil }
        return recordedStart
    }

    var assignmentInterval: ClosedRange<TimeInterval>? {
        guard let start = validStart, !running else { return nil }
        // An idle terminal can stay open long after the worker has replied.
        let reply = status == "idle" || status == "done" ? repliedAt : nil
        guard let end = reply ?? finished, end >= start, end < Date.distantFuture.timeIntervalSince1970,
              finished.map({ end <= $0 }) ?? true else { return nil }
        return start...end
    }
}

/// One observation per loaded report. Turns, usage samples and linked
/// predecessors must not be added a second time.
struct TeamEfficiency: Equatable {
    struct Timing: Equatable {
        let count: Int
        let median, total, active, wall, parallel: TimeInterval

        init?(_ intervals: [ClosedRange<TimeInterval>]) {
            guard !intervals.isEmpty else { return nil }
            let lengths = intervals.map { $0.upperBound - $0.lowerBound }.sorted()
            count = lengths.count
            median = (lengths[(count-1)/2] + lengths[count/2]) / 2
            total = lengths.reduce(0,+)

            // Count each span once, even with three or more concurrent jobs.
            var changes = [TimeInterval:Int]()
            for span in intervals {
                changes[span.lowerBound,default:0] += 1
                changes[span.upperBound,default:0] -= 1
            }
            let times = changes.keys.sorted()
            var previous = times[0], covered = 0.0, overlap = 0.0
            var running = 0
            for time in times {
                if running >= 1 { covered += time - previous }
                if running >= 2 { overlap += time - previous }
                running += changes[time,default:0]
                previous = time
            }
            active = covered
            parallel = overlap
            wall = previous - times[0]
        }
    }

    let count, running, retries, blockers: Int
    let starts: ClosedRange<TimeInterval>?
    let dated: Int
    let timing: Timing?
    let measured: Int
    let tokens: TokenUsage?

    init(_ reports: [TeamReport]) {
        count = reports.count
        running = reports.filter(\.running).count
        retries = reports.filter { $0.retryOf?.isEmpty == false }.count
        blockers = reports.filter { $0.blocker?.isEmpty == false }.count
        let dates = reports.compactMap(\.validStart)
        dated = dates.count
        if let first = dates.min(), let last = dates.max() { starts = first...last }
        else { starts = nil }
        timing = Timing(reports.compactMap(\.assignmentInterval))
        // The validated aggregate already includes the bounded sample history.
        let meters = reports.compactMap(\.meter)
        measured = meters.count
        tokens = meters.isEmpty ? nil : TokenUsage(input:meters.reduce(0) { $0 + $1.input },
                                                  cached:meters.reduce(0) { $0 + $1.cached },
                                                  output:meters.reduce(0) { $0 + $1.output })
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds > 0 && seconds < 1 { return L("<1 с","<1s") }
        let s = Int(seconds.rounded())
        if s < 60 { return L("\(s) с","\(s)s") }
        if s < 3600 { return L("\(s/60) мин \(s%60) с","\(s/60)m \(s%60)s") }
        if s < 86400 { return L("\(s/3600) ч \(s/60%60) мин","\(s/3600)h \(s/60%60)m") }
        return L("\(s/86400) д \(s/3600%24) ч","\(s/86400)d \(s/3600%24)h")
    }
}

@MainActor
final class TeamEfficiencyView: Surface {
    private var rows = [(title:NSTextField, detail:NSTextField)]()
    private var previous: TeamEfficiency?

    init(paint: Paint) {
        super.init()
        frame.size = NSSize(width:752,height:78)
        for index in 0..<3 {
            let title = caption("",12,.medium,paint.secondary)
            let detail = caption("",12,.regular,paint.text)
            title.frame = CGRect(x:0,y:index*23,width:125,height:19)
            detail.frame = CGRect(x:132,y:index*23,width:620,height:19)
            rows.append((title,detail))
            add(title,detail)
        }
    }
    required init?(coder:NSCoder) { fatalError() }

    func update(_ reports: [TeamReport]) {
        isHidden = reports.isEmpty
        guard !reports.isEmpty else { return }
        let data = TeamEfficiency(reports)
        guard previous != data else { return }
        previous = data
        func set(_ index:Int, _ title:String, _ detail:String, _ help:String) {
            let row = rows[index]
            row.title.stringValue = title
            row.detail.stringValue = detail
            row.detail.font = Prism.font(12)
            if row.detail.intrinsicContentSize.width > row.detail.frame.width {
                row.detail.stringValue = detail.replacingOccurrences(of:"   ·   ",with:" · ")
                if row.detail.intrinsicContentSize.width > row.detail.frame.width {
                    row.detail.font = Prism.font(11)
                }
            }
            row.title.setAccessibilityLabel(title)
            row.detail.setAccessibilityLabel(detail)
            row.detail.setAccessibilityHelp(help)
            row.title.toolTip = help
            row.detail.toolTip = detail + "\n" + help
        }
        let range = data.starts.map { bounds in
            let first = Date(timeIntervalSince1970:bounds.lowerBound)
            let last = Date(timeIntervalSince1970:bounds.upperBound)
            let date = first.formatted(date:.numeric,time:.omitted)
            if !Calendar.current.isDate(first,inSameDayAs:last) {
                return date + " – " + last.formatted(date:.numeric,time:.omitted)
            }
            let from = first.formatted(date:.omitted,time:.shortened)
            let to = last.formatted(date:.omitted,time:.shortened)
            return date + " " + (from == to ? from : from + "–" + to)
        } ?? "—"
        let n = data.count
        set(0, L("Загружено  \(n)","Tasks loaded  \(n)"),
            L("Старт \(range)   ·   В работе \(data.running)   ·   Повторы и передачи \(data.retries)   ·   Блокировки \(data.blockers)",
              "Starts \(range)   ·   Running \(data.running)   ·   Retries and handoffs \(data.retries)   ·   Blockers \(data.blockers)"),
            L("Только загруженные задания проекта. Известно время старта у \(data.dated) из \(n). Считаются задания с отметкой о блокировке или ссылкой на предыдущее задание.",
              "Loaded project tasks only. \(data.dated) of \(n) have a start time. Counts reflect recorded blocker flags and links to previous tasks."))
        let timing = data.timing.map { value in
            let format = TeamEfficiency.duration
            let overlap = value.count >= 2 ? format(value.parallel) : "—"
            return L("Медиана \(format(value.median))   ·   Сумма \(format(value.total))   ·   Активно \(format(value.active))   ·   Период \(format(value.wall))   ·   Параллельно \(overlap)",
                     "Median \(format(value.median))   ·   Sum \(format(value.total))   ·   Active \(format(value.active))   ·   Wall \(format(value.wall))   ·   Parallel \(overlap)")
        } ?? L("—  Нет полных интервалов","—  No complete intervals")
        let timed = data.timing?.count ?? 0
        set(1, L("Время  \(timed)/\(n)","Timing  \(timed)/\(n)"), timing,
            L("От старта до последнего ответа или завершения, включая паузы между ответами. Активно — хотя бы одно задание, параллельно — два и более. Период — от начала первого задания до окончания последнего в выборке.",
              "Start to last reply or exit, including pauses between turns. Active covers at least one task, parallel covers two or more. Wall spans the earliest start to the latest end of these intervals."))
        let usage = data.tokens.map { u in
            L("Вход \(u.input.formatted()) (из кеша \(u.cached.formatted()))   ·   Выход \(u.output.formatted())",
              "Input \(u.input.formatted()) (including \(u.cached.formatted()) cached)   ·   Output \(u.output.formatted())")
        } ?? L("—  Нет данных о токенах","—  No token data")
        set(2, L("Токены  \(data.measured)/\(n)","Tokens  \(data.measured)/\(n)"), usage,
            L("Только измеренные токены. Доля показывает число заданий со счётчиками. Данные отдельных ходов могут отсутствовать.",
              "Measured tokens only. The fraction counts tasks with counters. Individual turns may be missing."))
    }
}
