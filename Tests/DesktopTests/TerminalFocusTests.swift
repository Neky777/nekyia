import AppKit
import Testing
@testable import Desktop

private final class TerminalFocusSink: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
@Test func paneActivationClickFocusesItsTerminal() throws {
    _ = NSApplication.shared
    let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                            styleMask: [.titled], backing: .buffered, defer: false)
    let host = Desktop.Host()
    let pane = SessionView(Session("Shell"), folder: URL(fileURLWithPath: "/tmp", isDirectory: true), host: host)
    pane.frame = window.contentView?.bounds ?? .zero
    window.contentView?.addSubview(pane)
    pane.isHidden = false
    let sink = TerminalFocusSink(frame: .zero)
    window.contentView?.addSubview(sink)
    try #require(window.makeFirstResponder(sink))
    #expect(!window.isKeyWindow)
    #expect(pane.acceptsFirstMouse(for: nil))

    let event = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown, location: NSPoint(x: 8, y: 8), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    pane.mouseDown(with: event)
    #expect(window.firstResponder === pane.term)
}
