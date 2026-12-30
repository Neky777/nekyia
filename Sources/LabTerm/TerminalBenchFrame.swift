#if NEKYIA_TERMINAL_BENCH
import QuartzCore
import os

/// Opt-in benchmark only. The cursor column tags the precise immutable
/// snapshot rendered by SwiftTerm, even on a background render loop.
public enum TerminalBenchFrame {
    public typealias Callback = @Sendable (Int, TimeInterval) -> Void
    private static let callback = OSAllocatedUnfairLock<Callback?>(initialState: nil)
    public static func listen(_ body: Callback?) {
        callback.withLock { $0 = body }
    }
    static func observe(_ drawable: CAMetalDrawable, column: Int?) {
        guard let column, let receive = callback.withLock({ $0 }) else { return }
        drawable.addPresentedHandler { receive(column, $0.presentedTime) }
    }
}
#endif
