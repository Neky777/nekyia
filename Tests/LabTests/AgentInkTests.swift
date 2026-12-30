import AppKit
import MetalKit
import Testing
@testable import LabTerm

@Test func agentInkKeepsGreysAndSemanticDistinctions() {
    for n in UInt8.min...UInt8.max {
        let colour = AgentInk.project(n, n, n)
        #expect(colour.0 == n && colour.1 == n && colour.2 == n)
    }
    #expect(AgentInk.codexBackground(.trueColor(red: 30, green: 30, blue: 30)) == .defaultColor)
    #expect(AgentInk.codexBackground(.ansi256(code:235)) == .defaultColor)
    let tint = Attribute.Color.trueColor(red: 34, green: 46, blue: 33)
    #expect(AgentInk.codexBackground(tint) == tint)
    #expect(AgentInk.codexBackground(.defaultInvertedColor) == .defaultInvertedColor)
    let mono = AgentInk.project(0, 117, 255, mono: true)
    #expect(mono.0 == mono.1 && mono.1 == mono.2 && mono.0 > 150)
    let neutral = AgentInk.project(26, 26, 26, mono: true)
    #expect(neutral.0 == 26 && neutral.1 == 26 && neutral.2 == 26)
    let add = AgentInk.project(78, 213, 123)
    let remove = AgentInk.project(244, 78, 100)
    let warn = AgentInk.project(245, 189, 50)
    let accent = AgentInk.project(0, 117, 255)
    #expect(add.1 > add.0 && add.1 > add.2)
    #expect(remove.0 > remove.2 && remove.0 > remove.1)
    #expect(warn.0 > warn.1 && warn.1 > warn.2)
    #expect(accent.2 > accent.0 && accent.0 > 130)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func agentInkRestoresMetalWithoutChangingTerminal() throws {
    _ = NSApplication.shared
    let device = try #require(MTLCreateSystemDefaultDevice())
    let view = TerminalView(frame:NSRect(x:0, y:0, width:540, height:216))
    let sibling = TerminalView(frame:view.frame)
    let scale = try #require(view.captureFrameViewState()?.renderingScale)
    let width = Int(view.bounds.width * scale)
    let height = Int(view.bounds.height * scale)
    let target = MTKView(frame:view.bounds, device:device)
    target.colorPixelFormat = .bgra8Unorm
    target.framebufferOnly = false
    target.isPaused = true
    target.enableSetNeedsDisplay = true
    target.renderContentsScale = scale
    target.renderDrawableSize = CGSize(width:width, height:height)
    let renderer = try MetalTerminalRenderer(target:target)
    renderer.waitForCompletionAfterCommit = true
    renderer.capturesRenderedTexture = true
    func pixels() throws -> [UInt32] {
        let drawn = view.renderSnapshotForMetal(renderer:renderer, target:target)
        try #require(drawn)
        let texture = try #require(renderer.lastRenderedTexture)
        var bytes = [UInt32](repeating:0, count:width * height)
        bytes.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow:width * 4,
                             from:MTLRegionMake2D(0,0,width,height), mipmapLevel:0)
        }
        return bytes
    }
    view.feed(text:"\u{1b}[?25l" + (0..<80).map{"$ echo \($0)\r\n"}.joined())
    for sgr in ["44","48;5;33","48;2;10;120;242","38;2;55;122;255","34;1","38;5;69;7"] {
        view.feed(text:"\u{1b}[2J\u{1b}[H\u{1b}[\(sgr)m$ swift test  •  команда\u{1b}[0m\r\nresult")
        let snapshot = try #require(view.terminalContentSnapshot(region:.all))
        let original = try pixels()
        view.usesAgentInk = true
        let prism = try pixels()
        #expect(!sibling.usesAgentInk)
        #expect(!original.elementsEqual(prism), "Palette did not affect SGR \(sgr)")
        #expect(view.terminalContentSnapshot(region:.all) == snapshot)
        view.usesAgentInk = false
        let restored = try pixels()
        #expect(restored.elementsEqual(original), "Failed to restore SGR \(sgr)")
        #expect(view.terminalContentSnapshot(region:.all) == snapshot)
    }
    // A themed Codex and an unthemed Codex should render the same prompt.
    // Keep the terminal's real background data available in Original.
    func prompt(_ mode:UInt8, _ background:String) throws -> [UInt32] {
        view.agentInkMode = mode
        view.feed(text:"\u{1b}[0m\u{1b}[2J\u{1b}[H\u{1b}[\(background);38;2;45;140;245m> Hello   \u{1b}[0m")
        return try pixels()
    }
    for mode:UInt8 in [5,6] {
        let plain = try prompt(mode,"49")
        let themed = try prompt(mode,"48;2;39;39;39")
        let indexed = try prompt(mode,"48;5;235")
        #expect(plain.elementsEqual(themed))
        #expect(plain.elementsEqual(indexed))
    }
    let original = try prompt(0,"48;2;39;39;39")
    let plain = try prompt(0,"49")
    let soft = try prompt(5,"49")
    let mono = try prompt(6,"49")
    #expect(!original.elementsEqual(plain))
    #expect(!soft.elementsEqual(mono))
}
