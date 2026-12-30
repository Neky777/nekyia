#if ICHOR
import Foundation

/// Record only the launch time, never terminal data. Treat early termination
/// as a hint, since it can also be caused by a force quit or loss of power.
struct RendererStartup {
    static let grace: TimeInterval = 45
    private let defaults: UserDefaults
    private let key: String
    private let start: TimeInterval
    let recovering: Bool

    init(_ defaults: UserDefaults, build: String, now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        let key = "NEKYIA.ichor.startup"
        self.key = key
        self.start = now
        self.defaults = defaults
        let previous = defaults.dictionary(forKey: key)
        let attempts = previous?["build"] as? String == build
            ? (previous?["attempts"] as? [TimeInterval] ?? []).filter { $0 <= now && now - $0 < 300 }
            : []
        recovering = attempts.count >= 2
        defaults.set(["build": build, "attempts": Array((attempts + [now]).suffix(2))], forKey: key)
    }

    func finish() {
        // A previous instance must not clear a newer launch marker.
        if (defaults.dictionary(forKey: key)?["attempts"] as? [TimeInterval])?.last == start {
            defaults.removeObject(forKey: key)
        }
    }
}
#endif
