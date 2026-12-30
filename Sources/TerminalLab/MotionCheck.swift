import AppKit
import LabTerm
import os

extension Application {
    /// Runs against an isolated cat PTY. Nothing is posted to other windows.
    func verifyMotion() async {
        let host = windows[0]
        let term = host.desk.all[0].terminal
        guard term.isUsingMetalRenderer else { failed("Metal unavailable"); return }
        _ = host.window.makeFirstResponder(term)
        let samples = OSAllocatedUnfairLock(initialState: [MotionSample]())
        term.observeMotion { sample in samples.withLock { $0.append(sample) } }
        defer { term.observeMotion(nil) }
        func take() -> [MotionSample] {
            samples.withLock { log in defer { log.removeAll(keepingCapacity: true) }; return log }
        }
        func wheel(_ points: Int32) -> CGFloat {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: points, wheel2: 0, wheel3: 0),
                  let native = NSEvent(cgEvent: event), native.hasPreciseScrollingDeltas else { return 0 }
            term.scrollWheel(with: native)
            return native.scrollingDeltaY
        }
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

        term.motionMode = .smooth
        term.feed(text: "\r\n\u{1b}[2 q\u{1b}[?25h> ")
        await pause(250)
        let baseline = take().compactMap { if case .cursor(let x, _) = $0 { return x }; return nil }.last
        term.send(txt: "Ж")
        await pause(320)
        let frames = take().compactMap { if case .cursor(let x, let t) = $0 { return (x, t) }; return nil }
        print("metal cursor initial=\(String(describing: baseline)) samples=\(frames.prefix(14)) key=\(host.window.isKeyWindow)")
        guard term.terminalStateSnapshot().visibleRows.contains(where: { $0.text.contains("> Ж") }),
              let start = baseline, let (actual, target) = frames.last, actual == target,
              frames.contains(where: { $0.0 > start && $0.0 < target }) else {
            failed("expected cursor travel after PTY echo"); return
        }

        term.feed(text: (0..<200).map { "\r\nLine \($0)" }.joined())
        await pause(250)
        _ = take()
        let cell = term.motionCellHeight
        let end = term.motionPosition.row
        let delta = wheel(Int32(cell * 3 + 5))
        await pause(430)
        let stop = term.motionPosition
        let distance = CGFloat(end - stop.row) * cell - stop.fraction
        let scrolls = take().compactMap { if case .scroll(let px, let n) = $0, px > 0 { return (px, n) }; return nil }
        print("metal scroll cell=\(cell) delta=\(delta) distance=\(distance) frames (px, overscan)=\(scrolls.prefix(18))")
        guard delta > 0, abs(distance - delta) <= 0.5, stop.fraction > 0,
              Set(scrolls.map(\.0)).count >= 2, scrolls.allSatisfy({ $0.1 == 1 }) else {
            failed("expected fractional scroll and overscan"); return
        }

        _ = wheel(60)
        await pause(35)
        term.scroll(toPosition: 1)
        await pause(220)
        guard term.motionPosition == (end, 0) else { failed("scroll cancellation"); return }
        term.motionMode = .soft
        _ = wheel(5)
        await pause(500)
        let soft = term.motionPosition
        guard soft.row == end - 1, abs(soft.fraction - (cell - 5)) < 0.51 else {
            failed("soft scroll \(soft)"); return
        }
        term.motionMode = .direct
        term.scroll(toPosition: 1)
        _ = wheel(3)
        await pause(110)
        guard term.motionPosition == (end, 0) else { failed("direct movement"); return }
        term.motionMode = .smooth
        term.feed(text: "\u{1b}[?1049h")
        await pause(100)
        _ = wheel(44)
        await pause(100)
        guard term.motionPosition == (0, 0) else { failed("alternate screen"); return }
        term.feed(text: "\u{1b}[?1049l")
        await pause(120)
        guard term.motionPosition == (end, 0) else { failed("return from alternate screen"); return }
        print("Metal motion: UTF-8 PTY echo, cursor glide, scroll, cancel, presets, alternate screen OK")
        finish(0)
    }
}
