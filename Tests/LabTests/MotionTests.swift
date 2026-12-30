import Foundation
import Testing
@testable import LabTerm

@Test func cursorGlideRespectsInputTimingAndDirection() {
    var cursor = CursorGlide()
    func x(_ target: CGFloat, _ time: Double, row: Int = 8, width: CGFloat = 16,
           mode: TerminalMotion = .smooth) -> CGFloat {
        cursor.sample(x: target, row: row, width: width, mode: mode, at: time)
    }
    #expect(x(64, 0) == 64)
    #expect(x(80, 1) == 64)
    let mid = x(80, 1.015)
    #expect(mid > 64 && mid < 80)
    #expect(x(96, 1.015) == mid)
    #expect(x(96, 1.1) == 96)
    #expect(x(80, 2) == 96)
    #expect(x(80, 2.02) < 96)
    #expect(x(64, 2.021, mode: .direct) == 64)
    #expect(x(48, 3, row: 9) == 48)
    #expect(x(192, 3.01, row: 9) == 192)
    #expect(x(168, 3.02, row: 9, width: 14) == 168)
}

@Test func scrollingIsTimeBased() {
    func sample(_ rate: Int, _ mode: TerminalMotion) -> CGFloat {
        var glide = ScrollGlide(50)
        glide.push(points: 60, limit: 200, precise: true, mode: mode)
        for _ in 0..<(rate/20) { glide.advance(seconds: 1.0 / Double(rate), scale: 2) }
        return glide.position
    }
    let normal = sample(60, .smooth)
    #expect(abs(normal - sample(120, .smooth)) < 1e-6)
    #expect(normal > sample(120, .soft))
    #expect(normal < 110)
    #expect(sample(60, .direct) == 110)
}

@Test func scrollCancelsReversalsAndReachesBothEnds() {
    var glide = ScrollGlide(10)
    glide.push(points: 3000, limit: 500, precise: true, mode: .soft)
    glide.advance(seconds: 1.0 / 120, scale: 2)
    let first = glide.position
    #expect(first >= 404)
    glide.push(points: -1, limit: 500, precise: true, mode: .soft)
    #expect(glide.goal == first - 1)
    glide.advance(seconds: 0.5, scale: 2)
    #expect(glide.position == first - 1)
    for edge: CGFloat in [0, 500] {
        glide.push(points: edge == 0 ? -999 : 999, limit: 500, precise: false, mode: .smooth)
        for _ in 0..<90 { glide.advance(seconds: 1.0 / 120, scale: 2) }
        #expect(glide.position == edge)
        #expect(!glide.moving)
    }
}

@Test func staleOffsetsNeverReachTheAlternateScreen() {
    var plane = MotionPlane(mode: .smooth, row: 100, fraction: 4.5)
    #expect(plane.offset(row: 100, alternate: false) == 4.5)
    #expect(plane.offset(row: 101, alternate: false) == 0)
    #expect(plane.offset(row: 100, alternate: true) == 0)
    plane.mode = .direct
    #expect(plane.offset(row: 100, alternate: false) == 0)
}
