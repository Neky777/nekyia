import AppKit

extension TerminalView {
    /// Read only the last live rows. A user reading scrollback must not
    /// accidentally replay old progress indicators or approval requests.
    public func agentFooterRows() -> [String] {
        withTerminal { terminal in
            let buffer = terminal.displayBuffer
            let base = buffer.yBase
            let end = min(buffer.lines.count,base + terminal.rows)
            guard base >= 0, end > base else { return [] }
            // Inline CLIs initially draw near the top of a mostly blank pane.
            // A full-screen CLI can keep its prompt far above a fixed footer.
            let cursorEnd = min(end,base + max(14,buffer.y + 6))
            let nearCursor = max(base,cursorEnd - 14)..<cursorEnd
            let footer = max(cursorEnd,end - 5)..<end
            return (Array(nearCursor) + footer).map {
                terminal.displayText(buffer:buffer,line:$0,columns:min(512,terminal.cols))
            }
        }
    }

    public var acceptsBracketedPaste: Bool { withTerminal { $0.bracketedPasteMode } }
}

#if ICHOR
extension TerminalView {
    public var rendererCellSize: CGSize {
        CGSize(width: cellDimension?.width ?? 0, height: cellDimension?.height ?? 0)
    }

    // AppKit still owns the responder and the PTY geometry while ICHOR is active.
    public func setRendererCovered(_ covered: Bool) {
        if covered { cancelMotionScroll() }
        frameDriver?.coveredByHost = covered
        if !covered { requestRedraw() }
    }

    // Only called on an explicit renderer switch. Export cells and modes,
    // never the original output stream (it could contain queries or OSC).
    public func ichorCheckpoint() -> Data? {
        guard let screen = terminalContentSnapshot(region: .history(maximumScrollbackRows: 1200)) else { return nil }
        let modes = screen.inputState
        func dump(_ buffer: TerminalContentSnapshot) -> String {
            let y = max(1, buffer.cursorRow - buffer.liveTopRow + 1)
            let x = min(buffer.dimensions.cols, buffer.cursorColumn + 1)
            return buffer.ansiRepresentation() + "\u{1b}[\(y);\(x)H"
        }
        var bytes = "\u{18}\u{1b}\\\u{1b}c"
        if modes.isAlternateBuffer {
            guard let normal = terminalContentSnapshot(region: .history(maximumScrollbackRows: 1200), buffer: .normal) else { return nil }
            bytes += dump(normal) + "\u{1b}[?1049h"
        }
        bytes += dump(screen)
        let (hidden, sgr) = withTerminal { ($0.cursorHidden, $0.mouseUsesSGR) }
        if hidden { bytes += "\u{1b}[?25l" }
        if modes.applicationCursor { bytes += "\u{1b}[?1h" }
        if modes.bracketedPasteMode { bytes += "\u{1b}[?2004h" }
        if modes.focusReportingEnabled { bytes += "\u{1b}[?1004h" }
        if sgr { bytes += "\u{1b}[?1006h" }
        switch modes.mouseMode {
        case .off: break
        case .vt200, .x10: bytes += "\u{1b}[?1000h"
        case .buttonEventTracking: bytes += "\u{1b}[?1002h"
        case .anyEvent: bytes += "\u{1b}[?1003h"
        }
        let flags = modes.keyboardEnhancementFlags.rawValue
        if flags != 0 { bytes += "\u{1b}[=\(flags)u" }
        return Data(bytes.utf8)
    }
}
#endif
