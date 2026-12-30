import Foundation
import Testing
@testable import Desktop

private let utcCalendar: Calendar = {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT:0)!
    return calendar
}()

private func day(_ d:Int = 25, _ hour:Int = 2, month:Int = 12) -> Date {
    utcCalendar.date(from:DateComponents(year:2026,month:month,day:d,hour:hour))!
}

private func entry(_ id:String?, _ meter:Meter?, date:Date = day(), aggregate:Bool = false) -> UsageEntry {
    UsageEntry(date:date,device:"Mac",project:"Prism",agent:.codex,model:id,worker:false,meter:meter,aggregate:aggregate)
}

@Test func estimatesBillLongContextPerRequestWithCachedTokens() throws {
    let id = "gpt-6.3-astra"
    let normal = entry(id,Meter(272000,270000,1000,300))
    let large = entry(id,Meter(272001,270000,1000))
    let batch = entry(id,Meter(544000,540000,2000),aggregate:true)
    let raw = UsageSnapshot(rows:[normal,normal,large,batch])
    let priced = raw.apiEstimates()
    let a = try #require(priced.rows[0].meter?.price)
    let b = try #require(priced.rows[2].meter?.price)
    #expect(abs(a - 0.164) < 0.00000001)
    #expect(abs(b - 0.308016) < 0.00000001)
    #expect(priced.rows[3].meter?.price == nil)
    #expect(abs(UsageTotals(priced.rows).cost - (2*a + b)) < 0.00000001)
    #expect(raw.rows[0].meter?.price == 300)
}

@Test func estimatesSeparateCacheWritesAndReads() throws {
    let meter = try #require(Meter(1000,500,80,writes:300,longWrites:200))
    let model = "anthropic/claude-opus-5-5-20261101"
    let snapshot = UsageSnapshot(rows:[entry(model,meter)]).apiEstimates()
    let price = try #require(snapshot.rows.first?.meter?.price)
    // 200 regular + 500 hits + 100 five-minute + 200 one-hour + 80 output.
    #expect(abs(price - 0.0046) < 0.00000001)
    #expect(snapshot.rows.first?.model == "claude-opus-5-5")
    #expect(Meter(1000,500,80,writes:700) == nil)
    #expect(Meter(1000,500,80,writes:200,longWrites:300) == nil)
}

@Test func estimatesDeepSeekUseUtcTimeHolidaysAndKnownAliases() throws {
    let id = "opencode-go/deepseek-v4.1-flash"
    let meter = Meter(1000000,500000,1000000)
    let rows = [entry(id,meter),entry("deepseek-flash",meter,date:day(25,4)),
                entry("deepseek-v4.1-flash-1214",meter,date:day(26,2)),
                entry(id,meter,date:day(1,2,month:10)),entry(id,meter,aggregate:true)]
    let snapshot = UsageSnapshot(rows:rows).apiEstimates()
    #expect(snapshot.grouped(by:.model).count == 1)
    for (index,usd) in [1.353,0.6765,0.6765,0.6765].enumerated() {
        let price = try #require(snapshot.rows[index].meter?.price)
        #expect(abs(price-usd) < 0.00000001)
    }
    #expect(snapshot.rows.last?.meter?.price == nil)
    #expect(APIPriceBook.peakTime(day(25,1)) == true)
    #expect(APIPriceBook.peakTime(day(25,6)) == true)
    #expect(APIPriceBook.peakTime(day(25,10)) == false)
}

@Test func unpricedModelsHaveUsageAndShareButNeverBorrowCliPrices() throws {
    let snapshot = UsageSnapshot(rows:[
        entry("openai/gpt-6.3-astra-2026-12-15",Meter(100,80,20)),
        entry("gpt-6.3-astra-experimental",Meter(100,20,20,42)),
        entry(nil,nil)
    ]).apiEstimates()
    let report = UsageReport(snapshot:snapshot,now:day(),calendar:utcCalendar)
    #expect(report.totals.costState == .partial)
    #expect(report.totals.priced == 1)
    #expect(report.totals.coverageFields[3].hasSuffix("*"))
    let unknown = try #require(report.grouped(by:.model)[UsageKey("gpt-6.3-astra-experimental")])
    #expect(unknown.share(of:report.totals) == 0.5)
    #expect(unknown.knownCost == nil)
    #expect(unknown.coverageFields[3] == "—")
    #expect(APIPriceBook.source("gpt-6.3-astra-experimental") == nil)
    let single = UsageReport(snapshot:snapshot,filter:UsageFilter(model:"gpt-6.3-astra"),now:day(),calendar:utcCalendar)
    #expect(single.totals.tokens == 120)
    #expect(single.totals.costState == .complete)
    #expect(single.rows.count == 1)
    #expect(UsageTotals([]).share(of:report.totals) == nil)
}

@Test func usageGraphKeepsEmptyAndUnpricedHoursDistinct() {
    let rows = [entry("gpt-6-luna",Meter(100,60,25),date:day(25,1)),
                entry("unknown",Meter(150,10,40)),entry(nil,nil,date:day(25,3))]
    let priced = UsageSnapshot(rows:rows).apiEstimates()
    let trend = UsageTrend(rows:priced.rows,period:.today,now:day(25,5),calendar:utcCalendar)
    #expect(trend.unit == .hour)
    #expect(trend.bins.count == 24)
    #expect(UsageMetric.tokens.value(trend.bins[0].totals) == nil)
    #expect(UsageMetric.tokens.value(trend.bins[1].totals) == 125)
    #expect(UsageMetric.cost.value(trend.bins[1].totals) != nil)
    #expect(UsageMetric.cost.value(trend.bins[2].totals) == nil)
    #expect(UsageMetric.output.value(trend.bins[2].totals) == 40)
    #expect(UsageMetric.tokens.value(trend.bins[3].totals) == nil)
    #expect(UsageMetric.records.value(trend.bins[3].totals) == 1)
    let week = UsageTrend(rows:priced.rows,period:.week,now:day(25,5),calendar:utcCalendar)
    #expect(week.bins.count == 7)
    #expect(week.bins.last?.totals.costState == .partial)
    let all = UsageTrend(rows:[entry(nil,nil,date:day(1,2,month:6))],period:.all,now:day(),calendar:utcCalendar)
    #expect(all.unit == .month)
    #expect(all.bins.count == 7)
}

@Test func freeRoutesShowVendorEquivalentWithoutCountingSyntheticMarkers() throws {
    let free = "minimax-m3.1-flash-free"
    let snapshot = UsageSnapshot(rows:[
        entry("opencode/" + free,Meter(1000000,900000,10000,0)),
        entry("<synthetic>",Meter(0,0,0)),entry("<synthetic>",Meter(3,2,1)),
        entry(nil,nil)
    ]).apiEstimates()
    #expect(snapshot.rows.count == 3)
    #expect(snapshot.rows.first?.model == free)
    let price = try #require(snapshot.rows.first?.meter?.price)
    #expect(abs(price - 0.0345) < 0.00000001)
    #expect(APIPriceBook.source(free) == APIPriceBook.miniMax)
    #expect(UsageTotals(snapshot.rows).unmeasured == 1)
    #expect(UsageTotals(snapshot.rows).priced == 1)
}
