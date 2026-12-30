import AppKit
import Testing
@testable import Desktop

@MainActor
struct PrismIconTests {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/PrismIcons")

    @Test func completeIconCatalog() throws {
        let urls = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let files = Set(urls.compactMap { item -> String? in
            guard let url = item as? URL, ["svg", "png"].contains(url.pathExtension) else { return nil }
            return String(url.path.dropFirst(root.path.count + 1))
        })
        let expected = Set(PrismIcons.assets.values.map { $0 + ".svg" })
        #expect(files == expected)
        for file in files {
            let url = root.appendingPathComponent(file)
            let image = try #require(NSImage(contentsOf: url), "Invalid icon \(file)")
            #expect(image.isValid)
            #expect(image.size.width == image.size.height)
            #expect(image.size.width > 0)
        }
    }

    @Test func agentsAndNavigationHaveDistinctMarks() {
        let glyphs = PrismIcons.assets
        let marks = AgentKind.allCases.compactMap { glyphs[$0.symbol] }
        #expect(marks == ["Agents/codex", "Agents/pi", "Agents/opencode", "Agents/antigravity",
                          "Agents/claude", "Agents/cursor", "Agents/devin", "Agents/agentastic",
                          "Agents/daimon", "terminal"])
        let settings = SettingsSection.allCases.compactMap { glyphs[$0.icon] }
        #expect(Set(settings).count == SettingsSection.allCases.count)
        #expect(glyphs["rectangle.3.group"] != glyphs["arrange"])
        #expect(glyphs["sparkles"] == "team")
        #expect(glyphs["doc.text"] == "book")
        #expect(glyphs["pin"] != glyphs["pin.fill"])
        #expect(glyphs["eye"] != glyphs["eye.slash"])
    }
}
