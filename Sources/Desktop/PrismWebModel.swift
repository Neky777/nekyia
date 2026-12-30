import CoreGraphics
import Foundation

// Pure browser rules and values. Navigation, external-site approval, zoom,
// find state and canvas geometry live here so they can be exercised offline
// without starting WebKit, a loopback server or a window.
enum PrismWebDestination: Equatable {
    case local(URL)
    case external(URL)
    case invalid
}

enum PrismWebAddressField {
    static func parse(_ raw: String) -> PrismWebDestination {
        guard let url = WebAddress.parse(raw, fromField: true) else { return .invalid }
        return WebAddress.local(url) ? .local(url) : .external(url)
    }
}

enum PrismWebNavigationKind: Equatable {
    case linkActivated
    case other
    case formSubmitted
    case backForward
    case reload
    case formResubmitted
}

// Mirrors the existing classic browser rules and keeps canvas navigation
// stricter: a canvas can only visit a non-local site after an explicit
// address-bar approval for that exact target. Scripts, popups, redirects and
// page links never launch another application.
enum PrismWebPolicy {
    enum Decision: Equatable {
        case allow
        case cancel
        case openExternal(URL)
        case openNewTab(URL)
        case blockExternal(canvas: Bool, remember: URL?)
    }

    static let canvasExternalMessage = L("Внешний сайт можно открыть из адресной строки.", "External sites can be opened from the address bar.")
    static let classicExternalMessage = L("Переход на внешний сайт остановлен. Открой адрес в браузере Mac.", "External navigation stopped. Open the address in the browser on your Mac.")

    static func decide(url: URL, targetIsMainFrame: Bool, targetIsNil: Bool,
                       kind: PrismWebNavigationKind, local: Bool, canvas: Bool,
                       granted: Bool) -> Decision {
        if local {
            if targetIsNil {
                return kind == .linkActivated ? .openNewTab(url) : .cancel
            }
            return .allow
        }
        if canvas {
            if granted && targetIsMainFrame && !targetIsNil { return .allow }
            return .blockExternal(canvas: true, remember: nil)
        }
        if granted && targetIsMainFrame && !targetIsNil { return .allow }
        if kind == .linkActivated { return .openExternal(url) }
        if targetIsMainFrame && !targetIsNil { return .blockExternal(canvas: false, remember: url) }
        return .cancel
    }
}

// A typed address authorizes the first external load. Once in a web tab,
// links and redirects stay in that tab. A local navigation clears the grant.
struct PrismWebExternalGate: Equatable {
    private(set) var approved: URL? = nil
    private(set) var loaded: URL? = nil
    private(set) var explicit: URL? = nil

    init() {}

    mutating func approve(_ url: URL) {
        approved = url
        loaded = nil
        explicit = url
    }

    mutating func clear() {
        approved = nil
        loaded = nil
        explicit = nil
    }

    mutating func recordLocal() {
        approved = nil
        loaded = nil
        explicit = nil
    }

    mutating func grant(for url: URL, reload: Bool) -> Bool {
        if let approved, Self.sameTarget(approved, url) {
            self.approved = nil
            loaded = url
            return true
        }
        if reload, let loaded, Self.sameTarget(loaded, url) { return true }
        return false
    }

    mutating func continueVisit(to url:URL,kind:PrismWebNavigationKind) -> Bool {
        guard loaded != nil, explicit != nil,
              WebAddress.parse(url.absoluteString) != nil, !WebAddress.local(url) else {return false}
        loaded = url
        return true
    }

    // A local preview revokes ordinary external navigation. Going back to a
    // previously visited site in this tab restores that site's navigation.
    mutating func revisit(_ url: URL, history: [URL]) -> Bool {
        guard !WebAddress.local(url), WebAddress.parse(url.absoluteString) != nil,
              history.contains(where: { Self.sameTarget($0, url) }) else { return false }
        approve(url)
        return grant(for: url, reload: false)
    }

    func isExplicit(_ url: URL) -> Bool {
        explicit.map { Self.sameTarget($0, url) } ?? false
    }

    static func sameTarget(_ a: URL, _ b: URL) -> Bool {
        guard let left = canonical(a), let right = canonical(b) else { return false }
        return left == right
    }

    private static func canonical(_ url: URL) -> String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(),
              ["http", "https"].contains(scheme), !host.isEmpty else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.fragment = nil
        if parts.path.isEmpty { parts.path = "/" }
        if (scheme == "http" && parts.port == 80) || (scheme == "https" && parts.port == 443) {
            parts.port = nil
        }
        return parts.string
    }
}

struct PrismWebNavigationOrder: Equatable {
    private(set) var latest: UInt64 = 0

    @discardableResult mutating func begin() -> UInt64 {
        latest &+= 1
        return latest
    }

    func isCurrent(_ token: UInt64) -> Bool {
        token == latest
    }
}

struct PrismWebZoom: Equatable {
    static let minimum: CGFloat = 0.5
    static let maximum: CGFloat = 2
    static let levels: [CGFloat] = [0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]
    let value: CGFloat

    init(_ value: CGFloat = 1) {
        self.value = Self.clamp(value)
    }

    static func clamp(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(maximum, max(minimum, (value * 100).rounded() / 100))
    }

    var percent: Int { Int((value * 100).rounded()) }
    var label: String { "\(percent)%" }
    var canIncrease: Bool { value < Self.maximum - 0.001 }
    var canDecrease: Bool { value > Self.minimum + 0.001 }

    func increased() -> Self {
        Self(Self.levels.first { $0 > value + 0.001 } ?? Self.maximum)
    }

    func decreased() -> Self {
        Self(Self.levels.last { $0 < value - 0.001 } ?? Self.minimum)
    }

    func stepped(_ direction: Int) -> Self {
        guard direction != 0 else { return self }
        return direction > 0 ? increased() : decreased()
    }
}

struct PrismWebFindState: Equatable {
    var query = ""
    private(set) var matched: Bool?

    init() {}

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isActive: Bool { !trimmedQuery.isEmpty }

    mutating func update(query: String) {
        self.query = query
        matched = nil
    }

    mutating func result(found: Bool) { matched = found }
    mutating func resetResult() { matched = nil }

    var status: String? {
        guard isActive, let matched else { return nil }
        return matched ? L("Найдено", "Found") : L("Не найдено", "Not found")
    }
}

// Geometry for the flat canvas chrome. Widths from 480 pt keep navigation,
// address, zoom, find, new tab and close controls on one row without overlap.
struct PrismWebLayout: Equatable {
    static let minimumCanvasWidth: CGFloat = 480
    static let tabRowHeight: CGFloat = 34
    static let toolbarHeight: CGFloat = 43
    static let findHeight: CGFloat = 34
    static let zoomWidth: CGFloat = 96
    static let zoomThreshold: CGFloat = 460
    static let toolWidth: CGFloat = 29
    static let toolSlot: CGFloat = 30
    static let sideInset: CGFloat = 6
    static let toolTop: CGFloat = 7
    static let canvasTabMinimum: CGFloat = 108
    static let canvasTabMaximum: CGFloat = 220

    let width: CGFloat

    var showsZoom: Bool { width >= Self.zoomThreshold }

    var leftTools: [CGRect] {
        (0..<3).map {
            CGRect(x: Self.sideInset + CGFloat($0) * Self.toolSlot, y: Self.toolTop,
                   width: Self.toolWidth, height: Self.toolWidth)
        }
    }

    // Find, new tab, close from left to right.
    var rightTools: [CGRect] {
        [2, 1, 0].map {
            CGRect(x: width - Self.sideInset - Self.toolWidth - CGFloat($0) * Self.toolSlot,
                   y: Self.toolTop, width: Self.toolWidth, height: Self.toolWidth)
        }
    }

    var zoomFrame: CGRect? {
        guard showsZoom else { return nil }
        return CGRect(x: rightTools[0].minX - 8 - Self.zoomWidth, y: Self.toolTop,
                      width: Self.zoomWidth, height: Self.toolWidth)
    }

    var bannerFrame: CGRect {
        let left = leftTools[2].maxX + 8
        let right = (zoomFrame?.minX ?? rightTools[0].minX) - 8
        return CGRect(x: left, y: Self.toolTop, width: max(1, right - left), height: Self.toolWidth)
    }

    var headerHeight: CGFloat { Self.tabRowHeight + Self.toolbarHeight }

    func contentTop(findVisible: Bool) -> CGFloat {
        headerHeight + (findVisible ? Self.findHeight : 0)
    }

    func tabWidth(count: Int) -> CGFloat {
        guard count > 0 else { return Self.canvasTabMaximum }
        return min(Self.canvasTabMaximum,
                   max(Self.canvasTabMinimum, floor((width - 12) / CGFloat(count))))
    }
}
