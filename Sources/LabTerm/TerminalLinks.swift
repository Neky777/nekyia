import AppKit

extension TerminalView {
    /// Resolve against the same locked buffer and OSC 8 payload SwiftTerm uses
    /// for hover. The delegate runs after releasing the lock, through the view's
    /// normal link policy. This lets a host consume a click before a remote TUI.
    public func linkUnderPointer(_ event: NSEvent) -> TerminalLinkRequest? {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return nil }
        let result = withTerminal { _ in
            linkAtPositionLocked(calculateMouseHitLocked(at: point).grid)
        }
        guard let result, allowsLink(isExplicit: result.isExplicit) else { return nil }
        return TerminalLinkRequest(link: result.link, params: result.params, isExplicit: result.isExplicit)
    }

    public func followPointerLink(_ request: TerminalLinkRequest) {
        activateLink(request.link, params: request.params, isExplicit: request.isExplicit)
    }
}
