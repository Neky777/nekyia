import Foundation

struct Run: Decodable {
    struct Timing: Decodable {
        let count: Int
        let p50, p95, p99: Double
    }
    let renderer: String
    let panes, stalledPasteBytes: Int
    let viewport: [String]
    let foreground, geometryStable, verified: Bool
    let echoMs, scheduledToEchoMs, mainDisplayCallbackGapMs: Timing
    let applicationCPUPercent, finalRSSMiB: Double
    let bytesParsed: [Int]
    let renderCalls: [Int]
    var name: String { stalledPasteBytes > 0 ? "paste" : String(panes) }
}

guard CommandLine.arguments.count == 2 else { exit(64) }
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let all = try JSONDecoder().decode([Run].self, from: data)
let cases = ["1","5","10","20","paste"]
var valid = all.count == 30

func middle(_ values: [Double]) -> Double {
    values.sorted()[values.count / 2]
}
func f(_ x: Double) -> String { String(format: "%.2f", x) }

print("PTY | Renderer | runs | echo p50 | p95 [min, max] | p99 | scheduled p95 | display link p95 | CPU % | RSS MiB")
for name in cases {
    let same = all.filter { $0.name == name }
    let comparable = Set(same.map(\.viewport)).count == 1 && Set(same.map(\.bytesParsed)).count == 1
    if !comparable { print("Inconsistent viewport or byte count for \(name)"); valid = false }
    for renderer in ["Metal", "Core Graphics"] {
        let runs = same.filter { $0.renderer == renderer }
        let good = runs.filter {
            $0.foreground && $0.geometryStable && $0.verified && $0.echoMs.count == 100 &&
            $0.mainDisplayCallbackGapMs.count > 0 && $0.renderCalls.count == $0.panes &&
            $0.renderCalls.allSatisfy { $0 > 0 } && $0.bytesParsed.allSatisfy { $0 > 0 }
        }
        guard good.count == 3, runs.count == 3 else {
            print("\(name) \(renderer): \(good.count) of \(runs.count) usable")
            valid = false
            continue
        }
        let p95 = good.map(\.echoMs.p95)
        let row = [
            name, renderer, String(good.count), f(middle(good.map(\.echoMs.p50))),
            "\(f(middle(p95))) [\(f(p95.min()!)), \(f(p95.max()!))]",
            f(middle(good.map(\.echoMs.p99))), f(middle(good.map(\.scheduledToEchoMs.p95))),
            f(middle(good.map(\.mainDisplayCallbackGapMs.p95))), f(middle(good.map(\.applicationCPUPercent))),
            f(middle(good.map(\.finalRSSMiB)))
        ]
        print(row.joined(separator: " | "))
    }
}
exit(valid ? 0 : 1)
