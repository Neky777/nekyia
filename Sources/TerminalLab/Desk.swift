import WorkspaceKit
import AppKit

final class Desk: Canvas {
    private(set) var all: [Pane] = []
    private(set) var visible: [Pane] = []
    private(set) var parked: [Pane] = []
    private(set) var solo: Pane?
    private var geometry = Geometry(count: 1)
    private var divider: Geometry.Divider?
    private weak var dropTarget: Pane?
    var didChange: (() -> Void)?
    var interactive = true
    var focused: Pane? {
        visible.first { $0.terminal === window?.firstResponder || window?.firstResponder === $0 } ?? solo ?? visible.first
    }

    func focusChanged() {
        let current = focused
        for pane in visible where pane.selected != (pane === current) { pane.selected = pane === current }
    }
    func insert(_ pane: Pane) {
        all.append(pane)
        addSubview(pane)
        visible.append(pane)
        pane.grip.drag = { [weak self, weak pane] point in
            guard let self, let pane, self.solo == nil else { return }
            if let point {
                let p = self.convert(point, from: nil)
                self.dropTarget?.target = false
                self.dropTarget = self.visible.first { $0 !== pane && $0.frame.contains(p) }
                self.dropTarget?.target = true
            } else {
                if let other = self.dropTarget { self.swap(pane, other) }
                self.dropTarget?.target = false
                self.dropTarget = nil
            }
        }
        pane.onZoom = { [weak self, weak pane] in if let pane { self?.zoom(pane) } }
        pane.onHide = { [weak self, weak pane] in if let pane { self?.hide(pane) } }
        solo = nil
        reflow()
    }
    func swap(_ a: Pane, _ b: Pane) {
        guard let i = visible.firstIndex(of: a), let j = visible.firstIndex(of: b) else { return }
        visible.swapAt(i, j)
        refresh(a)
    }
    func zoom(_ pane: Pane) {
        solo = solo == nil ? pane : nil
        refresh(pane)
    }
    func hide(_ pane: Pane) {
        guard visible.count > 1, let index = visible.firstIndex(of: pane) else { return }
        parked.append(visible.remove(at: index))
        solo = nil
        reflow()
    }
    func restore(_ pane: Pane) {
        guard let index = parked.firstIndex(of: pane) else { return }
        visible.append(parked.remove(at: index))
        solo = nil
        reflow()
        refresh(pane)
    }
    func arrange() {
        visible = all
        parked = []
        solo = nil
        reflow()
    }
    private func reflow() {
        geometry = Geometry(count: visible.count)
        refresh(visible.first)
    }
    private func refresh(_ focus: Pane?) {
        for pane in all {
            pane.isHidden = !visible.contains(pane) || (solo != nil && solo !== pane)
        }
        needsLayout = true
        if let focus, interactive { window?.makeFirstResponder(focus.terminal) }
        focusChanged()
        didChange?()
    }
    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if let solo { solo.frame = bounds }
        else {
            for (pane, rect) in zip(visible, geometry.frames(size: bounds.size)) where pane.frame != rect { pane.frame = rect }
        }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        guard solo == nil && interactive else { return }
        for (edge, rect) in geometry.dividers(size: bounds.size) {
            switch edge {
            case .column: addCursorRect(rect, cursor: .resizeLeftRight)
            case .row: addCursorRect(rect, cursor: .resizeUpDown)
            }
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard interactive && solo == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        divider = geometry.dividers(size: bounds.size).first { $0.1.contains(point) }?.0
    }
    override func mouseDragged(with event: NSEvent) {
        guard let divider else { return }
        geometry.resize(divider, point: convert(event.locationInWindow, from: nil), size: bounds.size)
        needsLayout = true
    }
    override func mouseUp(with event: NSEvent) { divider = nil }

    func setRenderer(_ mode: Renderer) throws {
        let original = all.map { $0.terminal.isUsingMetalRenderer }
        do {
            for pane in all { try pane.terminal.setUseMetal(mode.metal) }
        } catch {
            for (pane, flag) in zip(all, original) { try? pane.terminal.setUseMetal(flag) }
            throw error
        }
    }

    func close() {
        for pane in all {
            pane.terminal.processDelegate = nil
            if pane.terminal.process.running { pane.terminal.terminate() }
            try? pane.terminal.setUseMetal(false)
            pane.removeFromSuperview()
        }
        visible = []
        parked = []
        all = []
        solo = nil
    }
}
