import Foundation

enum UsageMetric: Int, CaseIterable {
    case tokens, output, cost, records
    var title:String { [L("Токены","Tokens"),L("Выход","Output"),L("Цена API","API Cost"),L("Записи","Records")][rawValue] }
    func value(_ totals: UsageTotals) -> Double? {
        switch self {
        case .tokens: return totals.measured > 0 ? totals.tokens : nil
        case .output: return totals.measured > 0 ? Double(totals.output) : nil
        case .cost: return totals.knownCost
        case .records: return totals.count > 0 ? Double(totals.count) : nil
        }
    }
    func detail(_ totals: UsageTotals) -> String {
        guard let n = value(totals) else {return totals.count == 0 ? L("Нет записей", "No records") : L("Нет данных", "No data")}
        if self == .cost { return totals.fields[3] }
        let partial = self != .records && totals.measured != totals.count
        return Int64(clamping:UInt64(min(n,Double(Int64.max)))).formatted() + (partial ? "*" : "")
    }
}

struct UsageTrend {
    let unit: Calendar.Component
    let bins: [UsageDailyActivity]
    init(rows:[UsageEntry],period:UsagePeriod,now:Date,calendar:Calendar) {
        let today = calendar.startOfDay(for:now)
        var start:Date
        if let length = period.days {
            start = calendar.date(byAdding:.day,value:1-length,to:today) ?? today
        } else {
            start = calendar.startOfDay(for:min(rows.map(\.date).min() ?? now,now))
        }
        let span = calendar.dateComponents([.day],from:start,to:today).day ?? 0
        let step:Calendar.Component = period == .today ? .hour : (span > 90 ? .month : .day)
        unit = step
        func bucket(_ date: Date) -> Date {
            if step == .day { return calendar.startOfDay(for:date) }
            return calendar.dateInterval(of:step,for:date)?.start ?? date
        }
        let group = Dictionary(grouping:rows.filter { $0.date >= start && $0.date <= now }) { bucket($0.date) }
        start = bucket(start)
        // A day may have 23 or 25 hours. Missing meters stay unknown, including
        // days with reports but no prices.
        let end = calendar.date(byAdding:.day,value:1,to:today) ?? now
        var bins:[UsageDailyActivity] = []
        while start < end && bins.count < 1200 {
            bins.append(UsageDailyActivity(date:start,totals:UsageTotals(group[start] ?? [])))
            guard let next=calendar.date(byAdding:step,value:1,to:start),next>start else {break}
            start = next
        }
        self.bins = bins
    }
}

// Uniform time steps. A separate span per pair makes a missing meter a gap.
// Harmonic mean tangents meet smoothly without adding peaks between readings.
enum UsageCurve {
    struct Span: Equatable {
        let first: Double
        let second: Double
    }

    static func controls(_ values: [Double?]) -> [Span?] {
        func slope(_ index: Int) -> Double? {
            guard index >= 0, index+1 < values.count,
                  let a = values[index], let b = values[index+1] else { return nil }
            return b-a
        }
        func tangent(_ index: Int) -> Double {
            let a = slope(index-1), b = slope(index)
            guard let a, let b else { return a ?? b ?? 0 }
            guard a*b > 0 else { return 0 }
            return 2*a*b/(a+b)
        }
        return values.indices.dropLast().map { i in
            guard let a = values[i], let b = values[i+1] else {return nil}
            return Span(first:a+tangent(i)/3, second:b-tangent(i+1)/3)
        }
    }
}
