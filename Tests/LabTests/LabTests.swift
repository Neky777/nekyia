import WorkspaceKit
import Foundation
import Testing
@testable import TerminalLab

@Test func ranks() {
    let data = Distribution(Array((1...100).map { Double($0) }.reversed()))
    #expect(data.count == 100)
    #expect(data.p50 == 50)
    #expect(data.p95 == 95)
    #expect(data.p99 == 99)
    #expect(Distribution([]).count == 0)
    #expect(Distribution([3.1]).p95 == 3.1)
}

@Test func packets() {
    let output = (0..<Workload.frames).map(Workload.packet).joined()
    #expect(output.hasPrefix("\u{1B}[38;2;138;147;158m0001"))
    #expect(output.contains("0480"))
    #expect(output.contains("Сборка"))
    #expect(output.contains("🧑‍💻"))
    #expect(output.contains("東京"))
    #expect(output.components(separatedBy: "\r\n").count == 481)
    #expect(!output.contains(Workload.signal("done")))
    #expect(Set((0..<Workload.probes).map(Workload.probe)).count == Workload.probes)
}

@Test func largePaste() {
    let bytes = Workload.paste()
    #expect(bytes.count == 262_144)
    #expect(bytes[0] == 65)
    #expect(bytes[22] == 87)
    #expect(bytes[23] == 65)
    #expect(bytes.allSatisfy { $0 >= 65 && $0 <= 87 })
}

@Test(arguments: Array(1...20))
func tileIntegrity(_ count: Int) {
    let size = CGSize(width: 920, height: 481)
    var geometry = Geometry(count: count)
    func verify(_ geometry: Geometry) {
        let frames = geometry.frames(size: size)
        #expect(frames.count == count)
        for (index, f) in frames.enumerated() {
            #expect(f.width >= 169 && f.height >= 105)
            #expect(CGRect(origin: .zero, size: size).contains(f))
            #expect(frames.prefix(index).allSatisfy { !$0.intersects(f) })
        }
    }
    verify(geometry)
    for (divider, rect) in geometry.dividers(size: size) {
        geometry.resize(divider, point: rect.origin, size: size)
        geometry.resize(divider, point: CGPoint(x: -800, y: 8000), size: size)
        verify(geometry)
    }
}

@Test func layoutOfThree() {
    let geometry = Geometry(count: 3)
    let rects = geometry.frames(size: CGSize(width: 1300, height: 700))
    #expect(rects[0].height == 700)
    #expect(rects[1].minX == rects[2].minX)
    #expect(rects[2].minY - rects[1].maxY == Geometry.gutter)
}

@Test func finderShellPath() throws {
    let env = Pane.shellEnvironment(["PATH": "/usr/bin:/bin:/opt/homebrew/bin:.:", "LINES": "20"], home: "/Users/test")
    let paths = try #require(env["PATH"]).split(separator: ":")
    #expect(paths.first == "/Users/test/.local/bin")
    #expect(paths.contains("/opt/homebrew/bin"))
    #expect(paths.contains("/bin"))
    #expect(Set(paths).count == paths.count)
    #expect(!paths.contains("."))
    #expect(env["LINES"] == nil)
    #expect(env["LANG"] == "en_US.UTF-8")
}
