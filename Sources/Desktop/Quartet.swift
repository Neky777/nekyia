import AppKit
import CoreText

/// Chrome colors only. The terminal's ANSI table and each CLI's explicit colors stay independent.
struct Quartet: Codable, Equatable {
    enum Theme: String, CaseIterable, Codable {
        case graphite, black, midnight
        var chrome: NSColor {
            switch self {
            case .graphite: NSColor(hex:0x151517)
            case .black: NSColor(hex:0x09090a)
            case .midnight: NSColor(hex:0x171c29)
            }
        }
        var screen: NSColor { NSColor(hex:screenRGB) }
        var screenRGB:Int {
            switch self {
            case .graphite: 0x0c0c0e
            case .black: 0
            case .midnight: 0x0e121c
            }
        }
    }
    var theme: Theme = .graphite
    var colors = true
    var dim = 7
    var contrast = 12
    var reduceMotion = false
    static let key = "Workspace.Appearance.1"
    @MainActor static var current: Quartet = {
        guard isPrism, !isCanvasLab, !isStudioCheck, !isSettingsPreview,
              !CommandLine.arguments.dropFirst().contains(where:{$0.hasPrefix("--check-")}),
              let data = UserDefaults.standard.data(forKey:key),
              let stored = try? JSONDecoder().decode(Quartet.self,from:data),
              (0...55).contains(stored.dim), (5...42).contains(stored.contrast) else { return Quartet() }
        return stored
    }()

    @MainActor static func tint(_ kind: AgentKind) -> NSColor {
        guard current.colors else { return PrismChrome.primary }
        switch kind {
        case .codex: return NSColor(hex:0x91bff2)
        case .claude: return NSColor(hex:0xe39877)
        case .agentastic: return NSColor(hex:0xb9ace7)
        case .daimon: return NSColor(hex:0xe6c78e)
        case .agy: return NSColor(hex:0x88d4c6)
        case .pi: return NSColor(hex:0xc5b8ec)
        case .devin: return NSColor(hex:0x92cce1)
        case .opencode: return NSColor(hex:0xb7cfc4)
        case .cursor, .zsh: return PrismChrome.primary
        }
    }
    @MainActor static func framePanel(_ view:NSView) {
        guard let layer = view.layer else {return}
        layer.masksToBounds = true
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.backgroundColor = current.theme.screen.cgColor
        layer.borderWidth = 1 / (view.window?.backingScaleFactor ?? 2)
        layer.borderColor = NSColor(white:1,alpha:0.06).cgColor
    }
    // Keep the bundled face process-local. Missing fonts fall back to the system face.
    @MainActor private static let family: CTFontDescriptor? = {
        guard let url = Bundle.main.url(forResource:"inter-latin-wght-normal",withExtension:"woff2"),
              let fonts = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
        else {return nil}
        return fonts.first
    }()
    @MainActor private static var fonts: [CGFloat:[Int:NSFont]] = [:]
    @MainActor static func font(_ size:CGFloat, _ weight:NSFont.Weight) -> NSFont {
        guard isPrism, !isCanvasLab, let family else {return .systemFont(ofSize:size,weight:weight)}
        let value = weight.rawValue >= NSFont.Weight.bold.rawValue ? 700 :
            weight.rawValue >= NSFont.Weight.semibold.rawValue ? 600 :
            weight.rawValue >= NSFont.Weight.medium.rawValue ? 500 : 400
        if let saved = fonts[size]?[value] {return saved}
        let axis = CTFontDescriptorCreateCopyWithVariation(family,NSNumber(value:0x77676874),CGFloat(value))
        let font = CTFontCreateWithFontDescriptor(axis,size,nil) as NSFont
        fonts[size,default:[:]][value] = font
        return font
    }
}
