import AppKit

/// The model and its input path always use real grid coordinates. Only the
/// presentation of a local Metal viewport and its insertion point is animated.
public enum TerminalMotion: String, Sendable, CaseIterable {
    case direct, smooth, soft

    var cursorDuration: Double {
        switch self {
        case .direct: return 0
        case .smooth: return 0.073
        case .soft: return 0.115
        }
    }
    func scrollTime(precise: Bool) -> Double {
        switch self {
        case .direct: return 0
        case .smooth: return precise ? 0.030 : 0.058
        case .soft: return precise ? 0.057 : 0.092
        }
    }
}

public enum MotionSample: Sendable {
    case cursor(actual: CGFloat, target: CGFloat)
    case scroll(pixels: Float, overscan: Int)
}

/// Published with the grid under its existing lock. A row change by the CLI
/// or the scrollbar invalidates the fractional part of the previous viewport.
struct MotionPlane: Sendable {
    var mode: TerminalMotion = .direct
    var observer: (@Sendable (MotionSample) -> Void)?
    var row = 0
    var fraction: CGFloat = 0

    func offset(row: Int, alternate: Bool) -> CGFloat {
        !alternate && self.row == row && mode != .direct ? fraction : 0
    }
}

struct CursorGlide {
    private var start = 0.0
    private var from: CGFloat = 0
    private var target: CGFloat = 0
    private var line: Int?
    private var cell: CGFloat = 0
    private var duration = 0.0

    private func position(at now: Double) -> CGFloat {
        guard duration > 0 else { return target }
        let remaining = CGFloat(1 - min(1, max(0, (now - start) / duration)))
        return target + (from - target) * remaining * remaining * remaining
    }

    mutating func sample(x: CGFloat, row: Int, width: CGFloat, mode: TerminalMotion,
                         at now: Double) -> CGFloat {
        guard mode != .direct, line == row, width == cell, width > 0,
              abs(target - x) <= width * 4 else {
            line = row
            cell = width
            target = x
            duration = 0
            return x
        }
        if x != target {
            // Retarget from the presented position, never from a queued key.
            from = position(at: now)
            target = x
            duration = mode.cursorDuration
            start = now
        }
        let value = position(at: now)
        if abs(value - x) < 0.5 { duration = 0; return x }
        return value.rounded()
    }
}

struct ScrollGlide {
    private(set) var position: CGFloat
    private(set) var goal: CGFloat
    private var tau = 0.0
    init(_ position: CGFloat) {
        self.position = position
        self.goal = position
    }
    mutating func push(points: CGFloat, limit: CGFloat, precise: Bool, mode: TerminalMotion) {
        guard points.isFinite, points != 0 else { return }
        // macOS already sends inertial deltas. Discard accumulated travel on
        // reversal, and never bank deltas beyond an edge.
        if (goal - position) * points < 0 { goal = position }
        goal = min(limit, max(0, goal + points))
        tau = mode.scrollTime(precise: precise)
    }
    var moving: Bool { goal != position }
    mutating func advance(seconds: Double, scale: CGFloat) {
        let delta = goal - position
        let damping = tau > 0 ? exp(-max(0, seconds) / tau) : 0
        // Bound visual lag on a fast flick even if one display tick was late.
        let lag = min(96, max(-96, delta * CGFloat(damping)))
        position = abs(lag) <= 0.5 / max(scale, 1) ? goal : goal - lag
    }
}

/// Short-lived display link. No idle ticks, extrapolation or synthetic wheel
/// events. The scroll position is in points, independent of display scale.
@MainActor
final class ScrollDriver: NSObject {
    private weak var view: TerminalView?
    private var link: CADisplayLink?
    private var glide = ScrollGlide(0)
    private var lastTick: Double = 0
    private var anchor = 0
    private var height: CGFloat = 0
    private var trimmed = 0
    private var mode: TerminalMotion = .direct

    init(_ view: TerminalView) { self.view = view }
    func stop() {
        link?.invalidate()
        link = nil
    }

    private func state(_ view: TerminalView) -> (row: Int, max: Int, fraction: CGFloat, trimmed: Int, mode: TerminalMotion)? {
        view.withTerminal { terminal in
            let b = terminal.displayBuffer
            guard !terminal.isDisplayBufferAlternate, terminal.motion.mode != .direct else { return nil }
            return (b.yDisp, max(0, b.lines.count - b.rows),
                    terminal.motion.offset(row: b.yDisp, alternate: false),
                    Int(b.totalLinesTrimmed), terminal.motion.mode)
        }
    }
    func push(delta: CGFloat, cell: CGFloat, precise: Bool) -> Bool {
        guard let view, view.isUsingMetalRenderer, cell > 0, delta.isFinite, delta != 0,
              let s = state(view) else { return false }
        guard s.max > 0 else { stop(); return true }
        if link == nil || anchor != s.row || height != cell || trimmed != s.trimmed {
            glide = ScrollGlide(CGFloat(s.row) * cell + s.fraction)
            height = cell
            anchor = s.row
            trimmed = s.trimmed
        }
        mode = s.mode
        let travel = precise ? -delta : -(delta > 0 ? 1 : -1) * max(1, abs(delta.rounded())) * cell
        glide.push(points: travel, limit: CGFloat(s.max) * cell, precise: precise, mode: mode)
        guard link == nil, glide.moving else { return true }
        lastTick = CACurrentMediaTime()
        let driver = view.displayLink(target: self, selector: #selector(tick(_:)))
        link = driver
        driver.add(to: .main, forMode: .common)
        return true
    }
    @objc private func tick(_ link: CADisplayLink) {
        guard let view, view.window != nil, !view.isHiddenOrHasHiddenAncestor,
              view.isUsingMetalRenderer, let s = state(view), mode == s.mode,
              anchor == s.row, trimmed == s.trimmed,
              view.cellDimension?.height == height else { stop(); return }
        let now = link.targetTimestamp
        let scale = view.window?.backingScaleFactor ?? 1
        glide.advance(seconds: max(0, now - lastTick), scale: scale)
        lastTick = now
        let value = min(CGFloat(s.max) * height, max(0, (glide.position * scale).rounded() / scale))
        let row = Int(floor(value / height))
        let fraction = value - CGFloat(row) * height
        anchor = row
        view.applyMotionScroll(row: row, fraction: fraction, notifyAccessibility: !glide.moving)
        if !glide.moving { stop() }
    }
}

extension TerminalView {
    public var motionMode: TerminalMotion {
        get { withTerminal { $0.motion.mode } }
        set {
            scrollDriver?.stop()
            withTerminal {
                $0.motion = MotionPlane(mode: newValue, observer: $0.motion.observer)
            }
            requestRedraw()
        }
    }
    public func observeMotion(_ observer: (@Sendable (MotionSample) -> Void)?) {
        withTerminal { $0.motion.observer = observer }
    }
    public var motionCellHeight: CGFloat { cellDimension?.height ?? 0 }
    public var motionPosition: (row: Int, fraction: CGFloat) {
        withTerminal { t in
            let row = t.displayBuffer.yDisp
            return (row, t.motion.offset(row: row, alternate: t.isDisplayBufferAlternate))
        }
    }
    func cancelMotionScroll() {
        scrollDriver?.stop()
        guard terminal != nil else { return }
        let needsReset = withTerminal { t in
            let reset = t.motion.fraction != 0
            t.motion.fraction = 0
            return reset
        }
        if needsReset { requestRedraw() }
    }
    func handleMotionScroll(delta: CGFloat, height: CGFloat, precise: Bool) -> Bool {
        guard isUsingMetalRenderer, motionMode != .direct else { return false }
        if scrollDriver == nil { scrollDriver = ScrollDriver(self) }
        return scrollDriver!.push(delta: delta, cell: height, precise: precise)
    }
}
