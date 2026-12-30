// Compile with compare-files.py. The project factory and remote gate refer
// to these app-level types. Only the local backend and parser run here.
import Foundation
import CryptoKit

struct Project {
    let workspaceStation: (any PrismFileBackend)?
    let station: String?
    let remote: String?
    let url: URL
    var path: String { url.path }
}

func L(_ ru: String, _ en: String) -> String { en }

@main
struct ProjectFileProbe {
    static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let backend = try PrismLocalFileBackend(root: folder)
        var times = [String: Double]()
        var output = [String: String]()
        for (query, expected) in [("needle", 40), ("file", 200), ("missing swift", 0),
                                  ("module-16 swift", 200), ("normal", 200)] {
            let start = now()
            let result = try backend.search(query, limit: 200)
            times["search " + query] = now() - start
            precondition(result.results.count == expected && result.truncated)
            let rows = result.results.map { "\($0.path) | \($0.isDirectory) | \($0.size ?? -1)" }
            output["search " + query] = digest(rows.joined(separator: "\n") + " \(result.truncated)")
        }

        for (name, content) in [("ascii", "Another release of the terminal engine."),
                                ("unicode", "Обновление терминала 🖥. 漢字 क.")] {
            let header = "diff --git a/features.txt b/features.txt\n--- a/features.txt\n+++ b/features.txt\n"
            let pair = "-before \(content)\n+after  \(content)\n"
            let n = (2048 * 1024 - 160) / pair.utf8.count
            let data = Data((header + "@@ -1,\(n) +1,\(n) @@\n" + String(repeating: pair, count: n)).utf8)
            let start = now()
            let diff = PrismGitDiffParser.parse(data)
            let key = "diff " + name
            times[key] = now() - start
            precondition(diff.additions == n && diff.deletions == n && !diff.truncated && !diff.isBinary)
            let rows = diff.lines.map { "\($0.kind) | \($0.oldNumber ?? -1) | \($0.newNumber ?? -1) | \($0.text)" }
            output[key] = digest(rows.joined(separator: "\n"))
            output[key + " bytes"] = String(data.count)
        }
        let report = try JSONSerialization.data(withJSONObject: ["ms": times, "result": output],
                                                options: [.sortedKeys])
        FileHandle.standardOutput.write(report)
    }
}
