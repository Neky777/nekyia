import Testing
@testable import Desktop

@Test func usageCurveDoesNotInventReadings() {
    #expect(UsageCurve.controls([]).isEmpty)
    #expect(UsageCurve.controls([12]).isEmpty)
    let spans = UsageCurve.controls([nil,0,12,nil,3,0,nil])
    #expect(spans.count == 6)
    #expect(spans[0] == nil && spans[2] == nil && spans[3] == nil && spans[5] == nil)
    #expect(spans[1] == .init(first:4,second:8))
    #expect(spans[4] == .init(first:2,second:1))
}

@Test func usageCurveStaysWithinEachPairOfSamplesAndHasContinuousTangents() throws {
    let values:[Double] = [0,0,10,11,9000,3,2,0,6,6,6,2000,2000,1]
    let spans = UsageCurve.controls(values)
    #expect(spans.count == values.count-1)
    for i in spans.indices {
        let span = try #require(spans[i])
        let bounds = min(values[i],values[i+1])...max(values[i],values[i+1])
        // A Bezier curve stays within the convex hull of its controls.
        #expect(bounds.contains(span.first) && bounds.contains(span.second))
        if i > 0 {
            let previous = try #require(spans[i-1])
            #expect(abs((values[i]-previous.second)-(span.first-values[i])) < 1e-10)
        }
    }
    #expect(spans[3]?.second == 9000 && spans[4]?.first == 9000)
}
