import Foundation
import Testing
@testable import Desktop

private final class GraphIndexFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GraphIndexTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func write(_ path: String, _ text: String) throws -> URL {
        try write(path, data: Data(text.utf8))
    }

    @discardableResult
    func write(_ path: String, data: Data) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }
}

private extension GraphIndex {
    func entry(_ path: String) -> Entry? {
        files.first { $0.path == path }
    }
}

private let talosGraphFixture = ProcessInfo.processInfo.environment["NEKYIA_TALOS_FIXTURE"]

@Test(.enabled(if: talosGraphFixture != nil))
func graphIndexScansTALOSPackageImports() throws {
    let root = URL(fileURLWithPath: try #require(talosGraphFixture), isDirectory: true)
    let index = try GraphIndex.scan(root: root)

    #expect(!index.truncated)
    let driver = try #require(index.entry("compiler/driver.py"))
    #expect(Set(driver.dependencies).isSuperset(of: [
        "compiler/flow.py", "compiler/loops.py", "compiler/specialize.py",
        "compiler/stack.py", "compiler/tables.py", "compiler/text.py", "compiler/units.py"
    ]))
    #expect(driver.symbols.contains("run") && driver.symbols.contains("main"))
    #expect(driver.summary == "TALOS native compiler. Blood owns language checks and ABI.")

    let testWeights = try #require(index.entry("tests/test_weights.py"))
    #expect(testWeights.dependencies.contains("compiler/driver.py"))

    #expect(index.files.map(\.path) == index.files.map(\.path).sorted())
    #expect(index.files.map(\.path).allSatisfy { path in
        !path.hasPrefix("/") && !path.hasPrefix(".work/") && !path.hasPrefix("build/")
    })
}

@Test func graphIndexResolvesPythonRelativeAbsoluteAndPackageImports() throws {
    let fixture = try GraphIndexFixture()
    try fixture.write("src/pkg/__init__.py", "")
    try fixture.write("src/pkg/a.py", """
    \"\"\"Coordinates package helpers.\"\"\"
    from . import sibling
    from ..shared import VALUE
    from pkg.other import Other

    class Coordinator:
        pass

    def run():
        pass
    """)
    try fixture.write("src/pkg/sibling.py", "def sibling():\n    pass\n")
    try fixture.write("src/pkg/other.py", "class Other:\n    pass\n")
    try fixture.write("src/shared.py", "VALUE = 1\n")

    let index = try GraphIndex.scan(root: fixture.root)
    let entry = try #require(index.entry("src/pkg/a.py"))
    #expect(Set(entry.dependencies).isSuperset(of: [
        "src/pkg/sibling.py", "src/shared.py", "src/pkg/other.py"
    ]))
    #expect(Set(entry.symbols) == ["Coordinator", "run"])
    #expect(entry.summary == "Coordinates package helpers.")
    #expect(entry.lines == 10)
}

@Test func graphIndexExtractsSwiftWebRustAndBloodDependencies() throws {
    let fixture = try GraphIndexFixture()
    try fixture.write("Package.swift", """
    import Utility

    /// Application entry point.
    struct App {
        func run() {}
    }
    """)
    try fixture.write("Utility.swift", "func utility() {}\n")

    try fixture.write("web/main.ts", """
    /** Small web module. */
    import { value } from './util'
    export { extra } from "./extra"
    const legacy = require('./legacy')
    import('./lazy')
    """)
    try fixture.write("web/util.ts", "export const value = 1\n")
    try fixture.write("web/extra.ts", "export const extra = 1\n")
    try fixture.write("web/legacy.js", "module.exports = 1\n")
    try fixture.write("web/lazy.mjs", "export default 1\n")
    try fixture.write("web/index.html", """
    <link rel="stylesheet" href="./theme.css">
    <script src="./main.ts"></script>
    """)
    try fixture.write("web/theme.css", "@import \"./base.css\";\n")
    try fixture.write("web/base.css", ".base { color: black; }\n")

    try fixture.write("rust/src/lib.rs", "mod foo;\n")
    try fixture.write("rust/src/foo.rs", "use crate::bar::Thing;\n")
    try fixture.write("rust/src/bar.rs", "//! Shared Rust module.\npub struct Thing;\n")

    try fixture.write("blood/lib.blood", "namespace lib\npub fn help() -> u8 { 0u8 }\n")
    try fixture.write("blood/main.blood", """
    /// Coordinates the example command.
    namespace example
    use lib
    pub fn main() -> u8 { lib.help() }
    """)

    let index = try GraphIndex.scan(root: fixture.root)
    let swift = try #require(index.entry("Package.swift"))
    #expect(swift.dependencies == ["Utility.swift"])
    #expect(swift.symbols.contains("App") && swift.symbols.contains("run"))
    #expect(swift.summary == "Application entry point.")

    let web = try #require(index.entry("web/main.ts"))
    #expect(Set(web.dependencies) == [
        "web/util.ts", "web/extra.ts", "web/legacy.js", "web/lazy.mjs"
    ])
    #expect(web.summary == "Small web module.")

    let markup = try #require(index.entry("web/index.html"))
    #expect(Set(markup.dependencies) == ["web/theme.css", "web/main.ts"])
    #expect(index.entry("web/theme.css")?.dependencies == ["web/base.css"])

    #expect(index.entry("rust/src/lib.rs")?.dependencies == ["rust/src/foo.rs"])
    #expect(index.entry("rust/src/foo.rs")?.dependencies == ["rust/src/bar.rs"])
    #expect(index.entry("rust/src/bar.rs")?.summary == "Shared Rust module.")

    let blood = try #require(index.entry("blood/main.blood"))
    #expect(blood.dependencies == ["blood/lib.blood"])
    #expect(blood.symbols.contains("main"))
    #expect(blood.summary == "Coordinates the example command.")
}

@Test func graphIndexSkipsHiddenBuildDependencySecretBinaryAndSymlinkContent() throws {
    let fixture = try GraphIndexFixture()
    let outside = try GraphIndexFixture()
    let outsideFile = try outside.write("outside.swift", "func outside() {}\n")
    let outsideDirectory = try outside.write("dir/nested.swift", "func nested() {}\n")

    try fixture.write("src/Visible.swift", "struct Visible {}\n")
    try fixture.write(".hidden/Ignored.swift", "struct Hidden {}\n")
    try fixture.write("node_modules/pkg/index.js", "export const dependency = 1\n")
    try fixture.write("build/Generated.swift", "struct Generated {}\n")
    try fixture.write("vendor/lib.rs", "pub fn dependency() {}\n")
    try fixture.write("dist/app.js", "export const bundle = 1\n")
    try fixture.write("target/generated.rs", "pub fn generated() {}\n")
    try fixture.write("Secrets.swift", "let value = 1\n")
    try fixture.write("credentials.py", "value = 1\n")
    try fixture.write("private.pem", "not indexed\n")
    try fixture.write("Binary.swift", data: Data("struct Binary {}\n".utf8) + Data([0]))
    try fixture.write("Invalid.swift", data: Data([0xFF, 0xFE, 0xFD]))

    try FileManager.default.createSymbolicLink(
        at: fixture.root.appendingPathComponent("linked.swift"),
        withDestinationURL: outsideFile
    )
    try FileManager.default.createSymbolicLink(
        at: fixture.root.appendingPathComponent("linked-directory"),
        withDestinationURL: outsideDirectory.deletingLastPathComponent()
    )

    let index = try GraphIndex.scan(root: fixture.root)
    #expect(index.files.map(\.path) == ["src/Visible.swift"])
    #expect(!index.truncated)
}

@Test func graphIndexBoundsLargeFilesAndReusesUnchangedEntries() throws {
    let fixture = try GraphIndexFixture()
    try fixture.write("App.swift", "struct App {}\n")
    try fixture.write("Helper.swift", "func helper() {}\n")

    let first = try GraphIndex.scan(root: fixture.root)
    let second = try GraphIndex.scan(root: fixture.root, previous: first)
    #expect(first.files.count == 2)
    #expect(second.files.map(\.path) == first.files.map(\.path))
    for (old, new) in zip(first.files, second.files) {
        #expect(old.symbols == new.symbols)
        #expect(old.dependencies == new.dependencies)
        #expect(old.summary == new.summary)
        #expect(old.lines == new.lines)
    }

    try fixture.write("Oversized.swift", String(repeating: "a", count: 384 * 1_024 + 1))
    let bounded = try GraphIndex.scan(root: fixture.root, previous: second)
    #expect(bounded.truncated)
    #expect(!bounded.files.map(\.path).contains("Oversized.swift"))

    let other = try GraphIndexFixture()
    try other.write("Other.swift", "struct Other {}\n")
    let differentRoot = try GraphIndex.scan(root: other.root, previous: first)
    #expect(differentRoot.files.map(\.path) == ["Other.swift"])
}

@Test func graphIndexStopsWhenCancelled() async throws {
    let fixture = try GraphIndexFixture()
    try fixture.write("App.swift", "struct App {}\n")
    let root = fixture.root

    let task = Task<GraphIndex, Error> {
        while !Task.isCancelled {
            await Task.yield()
        }
        return try GraphIndex.scan(root: root)
    }
    task.cancel()

    var cancelled = false
    do {
        _ = try await task.value
    } catch is CancellationError {
        cancelled = true
    } catch {
        Issue.record("Expected CancellationError, got \(error)")
    }
    #expect(cancelled)
}

@Test func graphResolvesNewImportsAndDropsRemovedFilesOnRefresh() throws {
    let fixture = try GraphIndexFixture()
    try fixture.write("entry.ts", "import { run } from './lib/main'\n")
    let old = try GraphIndex.scan(root: fixture.root)
    #expect(old.entry("entry.ts")?.dependencies == [])
    let newFile = try fixture.write("lib/main.ts", "export function run() { return 42 }\n")
    let refreshed = try GraphIndex.scan(root: fixture.root, previous: old)
    let map = GraphMap(root:fixture.root, index:refreshed)
    #expect(map.links("entry.ts") == ["lib/main.ts"])
    #expect(map.consumers["lib/main.ts"] == ["entry.ts"])
    #expect(map.children[""] == ["lib","entry.ts"])
    #expect(map.counts["lib"] == 1)
    #expect(map.results("rUn") == ["lib/main.ts"])
    try FileManager.default.removeItem(at:newFile)
    let last = try GraphIndex.scan(root:fixture.root,previous:refreshed)
    #expect(last.entry("entry.ts")?.dependencies == [])
}

@Test func graphLayoutPreservesAllNodesInCyclesAndPartialPlans() {
    func node(_ id:String, _ parents:[String]) -> GraphNode {
        GraphNode(id:id,name:id,subtitle:"",kind:.task,parents:parents)
    }
    let nodes = [node("a",["missing"]),node("b",["a"]),node("c",["d"]),node("d",["c"])]
    #expect(GraphLayers.rows(nodes,columns:2) == [["a"],["b"],["c","d"]])
    #expect(GraphLayers.rows(nodes,columns:0) == [["a"],["b"],["c"],["d"]])
}

@Test func graphContextIsBoundedAndCannotSubmitThePrompt() throws {
    let text = try #require(GraphMap.context(["lib/a.swift","a \"quoted\" path.md"]))
    #expect(!text.contains("\n") && text.contains("lib/a.swift"))
    for invalid in ["..","a/../b","/private/data","a\r","a\n","a\u{1b}[0m","a\u{2028}b"] {
        #expect(GraphMap.context([invalid]) == nil)
    }
    #expect(GraphMap.context([]) == nil)
    #expect(GraphMap.context(Array(repeating:"file",count:33)) == nil)
    #expect(GraphMap.context([String(repeating:"x",count:4097)]) == nil)
}
