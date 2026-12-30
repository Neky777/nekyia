import AppKit
import MetalKit
import Testing
@testable import LabTerm

/// Read only the texture of this throwaway terminal. The reference for a
/// partial scroll is a splice of two independently drawn full viewports.
@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func intermediateFramesIncludeTheBottomRow() throws {
    _ = NSApplication.shared
    let device = try #require(MTLCreateSystemDefaultDevice())
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
    view.motionMode = .smooth
    let cell = view.motionCellHeight
    try #require(cell > 0)
    let size = NSSize(width: 320, height: 9 * cell)
    view.setFrameSize(size)
    let lines = (0..<40).map { i in
        "\u{1b}[48;2;\(i * 6);40;85m row \(i)  ·  Привет  \u{1b}[0m\r\n"
    }.joined()
    view.feed(text: "\u{1b}[?25l" + lines)
    let scale = try #require(view.captureFrameViewState()?.renderingScale)
    let rowHeight = Int((cell * scale).rounded())
    let width = Int(size.width * scale)
    let height = Int(size.height * scale)

    func pixels(row: Int, shift: Int) throws -> [UInt32] {
        view.applyMotionScroll(row: row, fraction: CGFloat(shift) / scale, notifyAccessibility: false)
        let target = MTKView(frame: view.bounds, device: device)
        target.colorPixelFormat = .bgra8Unorm
        target.framebufferOnly = false
        target.isPaused = true
        target.enableSetNeedsDisplay = true
        target.renderContentsScale = scale
        target.renderDrawableSize = CGSize(width: width, height: height)
        let renderer = try MetalTerminalRenderer(target: target)
        renderer.waitForCompletionAfterCommit = true
        renderer.capturesRenderedTexture = true
        let drawn = view.renderSnapshotForMetal(renderer: renderer, target: target)
        try #require(drawn)
        let texture = try #require(renderer.lastRenderedTexture)
        try #require(texture.width == width && texture.height == height)
        var bytes = [UInt32](repeating: 0, count: width * height)
        bytes.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow: width * 4,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return bytes
    }

    let a = try pixels(row: 3, shift: 0)
    let b = try pixels(row: 4, shift: 0)
    try #require(Set(a).count > 9 && !a.elementsEqual(b))
    for shift in [1, rowHeight / 2, rowHeight - 1] {
        let actual = try pixels(row: 3, shift: shift)
        let above = a.dropFirst(shift * width)
        let below = b.dropFirst((height - rowHeight) * width).prefix(shift * width)
        #expect(actual.prefix(above.count).elementsEqual(above), "content shift \(shift)")
        #expect(actual.suffix(below.count).elementsEqual(below), "bottom edge shift \(shift)")
    }
}
