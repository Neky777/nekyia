import Foundation

/// USD per million tokens. The catalog is a versioned comparison against
/// public text API rates, never a subscription invoice or the price of a proxy.
struct APIRate: Equatable, Sendable {
    let input: Double
    let cached: Double
    let output: Double
    let write: Double
    let longWrite: Double

    init(_ input: Double, _ cached: Double, _ output: Double, write:Double? = nil, longWrite:Double? = nil) {
        self.input = input
        self.cached = cached
        self.output = output
        self.write = write ?? input
        self.longWrite = longWrite ?? self.write
    }

    func charge(_ m: Meter) -> Double {
        let plain = Double(m.input - m.cached - m.writes) * input
        let creation = Double(m.writes - m.longWrites) * write + Double(m.longWrites) * longWrite
        return (plain + Double(m.cached)*cached + Double(m.output)*output + creation)/1_000_000
    }
    var label: String {
        [input,cached,output].map { String(format:"%.5g",locale:Locale(identifier:"en_US_POSIX"),$0) }.joined(separator:" / ")
    }
}

enum APIPriceBook {
    static let edition = "25.12.2026"
    static let openAI = "https://developers.openai.com/api/docs/pricing"
    static let anthropic = "https://platform.claude.com/docs/en/about-claude/pricing"
    static let miniMax = "https://platform.minimax.io/docs/pricing/overview"
    static let deepSeek = "https://api-docs.deepseek.com/quick_start/pricing/"

    enum Plan: Sendable {
        case flat(APIRate)
        case length(Int, APIRate, APIRate)
        case hours(APIRate, APIRate)

        func rate(input: Int, at date: Date, aggregate: Bool = false) -> APIRate? {
            switch self {
            case .flat(let base): return base
            case .length(let threshold,let base,let long):
                // If the total crosses the boundary, per-request lengths are essential.
                if input <= threshold { return base }
                return aggregate ? nil : long
            case .hours(let low,let high):
                guard !aggregate, let peak = APIPriceBook.peakTime(date) else { return nil }
                return peak ? high : low
            }
        }
        func charge(_ total: Meter, for row: UsageEntry) -> Double? {
            guard row.aggregate, let split = row.over272k,
                  case .length(272_000,let short,let long) = self else {
                return rate(input:total.input,at:row.date,aggregate:row.aggregate)?.charge(total)
            }
            // Only the server sees each request before it is rolled up. The
            // cached input is a subset of each tier's input, not extra tokens.
            guard total.writes == 0,
                  let large = Meter(split.input,split.cached,split.output),
                  large.input > 272_000 || (large.input == 0 && large.output == 0),
                  let small = Meter(total.input-large.input,total.cached-large.cached,
                                    total.output-large.output) else { return nil }
            return short.charge(small) + long.charge(large)
        }

        var description: String {
            switch self {
            case .flat(let r): return r.label
            case .length(let threshold,let a,let b):
                return a.label + "   ·   " + L("свыше \(threshold/1000) тыс. на входе", "over \(threshold/1000)k input tokens") + "   " + b.label
            case .hours(let a,let b): return a.label + "   ·   " + L("в часы пик", "at peak hours") + "   " + b.label
            }
        }
    }

    // Exact identifiers only. Model-specific details for earlier OpenAI models
    // are at https://developers.openai.com/api/docs/models/<model-id>.
    static let rates: [String:Plan] = {
        var t = [String:Plan]()
        func open(_ ids:[String], _ i:Double, _ c:Double, _ o:Double, writes:Bool = true) {
            let s = APIRate(i,c,o,write:writes ? i*1.25 : i,longWrite:writes ? i*2.5 : i)
            let l = APIRate(i*2,c*2,o*1.5,write:s.write*2,longWrite:s.longWrite*2)
            for id in ids { t[id] = .length(272_000,s,l) }
        }
        open(["gpt-6.3-astra","gpt-6.2-astra"],8,0.40,40)
        open(["gpt-6.2-sol","gpt-6.1-sol"],2,0.10,10)
        open(["gpt-6.1-terra"],1,0.05,5)
        open(["gpt-6-luna"],0.10,0.01,0.50)
        open(["gpt-6-astra"],10,1,50)
        open(["gpt-6-sol"],2,0.20,10)
        open(["gpt-5.6-sol"],5,0.5,30)
        open(["gpt-5.6-luna"],0.2,0.02,1.2,writes:false)
        open(["gpt-5.5"],5,0.5,30,writes:false)
        open(["gpt-5.4"],2.5,0.25,15,writes:false)
        t["gpt-5.4-mini"] = .flat(APIRate(0.75,0.075,4.50))
        t["gpt-5.4-nano"] = .flat(APIRate(0.20,0.02,1.25))
        for id in ["gpt-5.3-codex","gpt-5.2","gpt-5.2-codex"] {
            t[id] = .flat(APIRate(1.75,0.175,14))
        }
        t["gpt-5.1-codex-max"] = .flat(APIRate(1.25,0.125,10))
        func claude(_ i:Double,_ c:Double,_ o:Double) -> APIRate {
            APIRate(i,c,o,write:i*1.25,longWrite:i*2)
        }
        func add(_ models:[String],_ plan: Plan) {
            for m in models { t["claude-"+m] = plan }
        }
        add(["opus-5-6","opus-5-5"],.flat(claude(4,0.20,20)))
        add(["opus-5","opus-4-8","opus-4-7","opus-4-6","opus-4-5"],.flat(claude(5,0.50,25)))
        add(["opus-4-1","opus-4"],.flat(claude(15,1.50,75)))
        add(["sonnet-5-6","sonnet-5-5"],.flat(claude(2,0.10,10)))
        add(["sonnet-5"],.flat(claude(2,0.20,10)))
        add(["sonnet-4-6","sonnet-4-5","sonnet-4"],.flat(claude(3,0.30,15)))
        add(["haiku-4-5"],.flat(claude(1,0.10,5)))
        add(["haiku-5-5"],.length(100_000,claude(0.10,0.01,0.5),claude(0.5,0.05,2.5)))
        add(["fable-5-2","mythos-5-2"],.flat(claude(8,0.20,40)))
        add(["fable-5-1","mythos-5-1"],.flat(claude(10,0.25,50)))
        add(["fable-5","mythos-5"],.flat(claude(10,1,50)))
        // Keep the free route visible under its own ID. The comparison is
        // always to the model vendor's standard API, including on free plans.
        t["minimax-m3.1-flash"] = .flat(APIRate(0.15,0.015,0.60))
        t["minimax-m3.1-flash-free"] = t["minimax-m3.1-flash"]
        t["minimax-m4"] = .flat(APIRate(0.80,0.05,3.10))
        t["minimax-m4-highspeed"] = .flat(APIRate(1.60,0.10,6.20))
        t["deepseek-v4.1-flash"] = .hours(APIRate(0.15,0.003,0.60),APIRate(0.30,0.006,1.20))
        t["deepseek-v4-pro"] = .hours(APIRate(0.66,0.022,1.98),APIRate(1.32,0.044,3.96))
        return t
    }()

    static func modelKey(_ raw: String?) -> String {
        guard let text = raw?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty else { return "—" }
        var id = String(text.split(separator:"/").last ?? "").lowercased()
        if id.hasPrefix("claude-") {
            id = id.replacingOccurrences(of:".",with:"-")
            if id.count > 9, id.dropLast(8).last == "-", id.suffix(8).allSatisfy(\.isNumber) { id.removeLast(9) }
        } else if id.hasPrefix("gpt-"),id.count>11,
                  id.suffix(11).enumerated().allSatisfy({ [0,5,8].contains($0.offset) ? $0.element == "-" : $0.element.isNumber }) {
            id.removeLast(11)
        }
        switch id {
        case "deepseek-flash","deepseek-v4-flash","deepseek-v4-flash-vision-exp","deepseek-v4.1-flash-1214": return "deepseek-v4.1-flash"
        case "deepseek-v4-pro-0813": return "deepseek-v4-pro"
        default: return rates[id] == nil ? text : id
        }
    }

    static func source(_ id: String) -> String? {
        guard rates[id] != nil else { return nil }
        if id.hasPrefix("claude-") { return anthropic }
        if id.hasPrefix("deepseek-") { return deepSeek }
        if id.hasPrefix("minimax-") { return miniMax }
        return "https://developers.openai.com/api/docs/models/" + id
    }

    // Peak windows end before 18:00 Beijing time, so the UTC date of any
    // candidate is also its Chinese civil date. Published State Council holidays:
    // https://www.beijing.gov.cn/zhengce/zhengcefagui/202511/t20251104_4258873.html
    // https://english.www.gov.cn/policies/latestreleases/202611/06/content_WS6aed74dcc6d00ca5f9a0e22e.html
    private static let holidays: [Int:[ClosedRange<Int>]] = [
        2026:[101...103,215...223,404...406,501...505,619...621,925...927,1001...1007],
        2027:[101...103,205...213,403...405,501...505,609...609,915...915,1001...1007]
    ]
    static func peakTime(_ date:Date) -> Bool? {
        var utc = Calendar(identifier:.gregorian)
        utc.timeZone = TimeZone(secondsFromGMT:0)!
        let d = utc.dateComponents([.weekday,.hour,.day,.month,.year],from:date)
        guard let weekday=d.weekday, let hour=d.hour, let year=d.year,let month=d.month,let day=d.day else {return nil}
        guard (2...6).contains(weekday), (1..<4).contains(hour) || (6..<10).contains(hour) else {return false}
        guard let days = holidays[year] else {return nil}
        return !days.contains { $0.contains(month*100+day) }
    }
}

extension UsageSnapshot {
    /// Price each request once in the background. The original CLI meters stay
    /// intact for team reports. An unavailable tariff never falls back to CLI cost.
    func apiEstimates() -> Self {
        var result = self
        var ids = [String:String]()
        for index in result.rows.indices {
            if Task.isCancelled { return Self() }
            let row = rows[index]
            let raw = row.model ?? ""
            let id = ids[raw] ?? APIPriceBook.modelKey(raw)
            ids[raw] = id
            result.rows[index].model = id
            guard var m = row.meter else { continue }
            m.price = APIPriceBook.rates[id]?.charge(m,for:row)
            result.rows[index].meter = m
        }
        // Claude Code emits zero-token synthetic markers for local events.
        // They are not model calls. Keep every real or unmeasured record.
        result.rows.removeAll {
            $0.model == "<synthetic>" && $0.meter?.input == 0 && $0.meter?.output == 0
        }
        return result
    }
}
