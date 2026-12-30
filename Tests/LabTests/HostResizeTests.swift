#if ICHOR
import AppKit
import Testing
@testable import LabTerm

@MainActor
private final class LiveResizeTerminal: TerminalView {
    override var inLiveResize: Bool { true }
}

@MainActor
@Test func coveredViewKeepsTerminalDimensionsCurrentDuringLiveResize() {
    _ = NSApplication.shared
    let start = NSRect(x:0,y:0,width:560,height:260)
    let view = LiveResizeTerminal(frame:start)
    let reference = TerminalView(frame:start)
    view.setRendererCovered(true)
    defer { view.setRendererCovered(false) }
    for size in [NSSize(width:853,height:506), NSSize(width:404,height:197), start.size] {
        reference.setFrameSize(size)
        view.setFrameSize(size)
        let expected = reference.terminalDimensions
        let actual = view.terminalDimensions
        #expect(actual.cols == expected.cols)
        #expect(actual.rows == expected.rows)
    }
}
#endif
