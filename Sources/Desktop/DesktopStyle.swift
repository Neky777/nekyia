import AppKit
import LabTerm

enum Palette: String, CaseIterable {
    case graphite, ink, midnight, violet, mocha
    var title: String {
        switch self {
        case .graphite: L("Графит", "Graphite")
        case .ink: L("Уголь", "Charcoal")
        case .midnight: L("Полночь", "Midnight")
        case .violet: L("Ирис", "Iris")
        case .mocha: L("Мокко", "Mocha")
        }
    }
    var colors: (base: Int, panel: Int, text: Int, secondary: Int) {
        switch self {
        case .graphite: (0x141417, 0x202025, 0xf2f1f6, 0xb5b4bf)
        case .ink:      (0x050506, 0x131315, 0xf3f3f4, 0xababaf)
        case .midnight: (0x0c1424, 0x17253d, 0xe6efff, 0xa7bbd8)
        case .violet:   (0x191423, 0x30243f, 0xf4ebff, 0xbfb0d3)
        case .mocha:    (0x1e1816, 0x332925, 0xfff0e0, 0xcdb6aa)
        }
    }
}

enum TypeChoice: String, CaseIterable {
    case system = "SF Mono", menlo = "Menlo", monaco = "Monaco", courier = "Courier"
}

enum GlassMaterial: String, CaseIterable {
    case regular, clear
    var native: NSGlassEffectView.Style { self == .clear ? .clear : .regular }
}

enum BackgroundRegion: String, CaseIterable {
    case window = "BackgroundTransparency"
    case sidebar = "SidebarTransparency"
    case terminal = "TerminalTransparency"
}

struct DesktopStyle: Equatable {
    static let swatches: [(name: String, hex: Int)] = [
        (L("Сирень", "Lilac"), 0xb9a4ff), (L("Голубой", "Sky"), 0x82baff), (L("Лёд", "Ice"), 0x86d8f6),
        (L("Серебро", "Silver"), 0xd2d5df), (L("Золото", "Gold"), 0xedcf83), (L("Персик", "Peach"), 0xffab82),
        (L("Коралл", "Coral"), 0xff8b91), (L("Розовый", "Pink"), 0xf59fce), (L("Мята", "Mint"), 0x83e4c7)
    ]
    var palette: Palette = .graphite
    var accent = Self.swatches[0].hex
    var multicolor = true
    var font: TypeChoice = .system
    var fontSize = 13
    var motion: TerminalMotion = .soft
    var glass = true
    var material: GlassMaterial = .regular
    var windowTransparency = 22
    var sidebarTransparency = 65
    var terminalTransparency = 22

    subscript(region: BackgroundRegion) -> Int {
        get {
            switch region {
            case .window: windowTransparency
            case .sidebar: sidebarTransparency
            case .terminal: terminalTransparency
            }
        }
        set {
            let percent = min(100,max(0,newValue))
            switch region {
            case .window: windowTransparency = percent
            case .sidebar: sidebarTransparency = percent
            case .terminal: terminalTransparency = percent
            }
        }
    }

    func backgroundAlpha(for region: BackgroundRegion, reduced: Bool) -> CGFloat {
        if reduced { return 1 }
        let opacity = 1 - CGFloat(min(100,max(0,self[region]))) / 100
        // A fully clear window can pass clicks through its empty drag areas.
        return region == .window ? max(0.01,opacity) : opacity
    }

    // Tint is independent of the optical effect. Fading the entire glass view
    // blends sharp wallpaper back into the blurred image. Only dissolve the
    // optics over the last 10% of the slider to reach a fully clear panel.
    func layers(for region:BackgroundRegion, reduced:Bool) -> (tint:CGFloat, material:CGFloat) {
        let tint = backgroundAlpha(for:region,reduced:reduced)
        guard !reduced, tint < 1, region == .sidebar || (region == .terminal && glass) else {
            return (tint,0)
        }
        return (tint,self[region] <= 90 ? 1 : tint / 0.10)
    }

    var floatingPanels: Self {
        var result = self
        result.windowTransparency = 97
        result.sidebarTransparency = 67
        result.terminalTransparency = 22
        result.material = .clear
        result.glass = true
        return result
    }

    var terminalFont: NSFont {
        let size = CGFloat(fontSize)
        if font != .system, let face = NSFont(name: font.rawValue, size: size) { return face }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func load(from prefs: UserDefaults) -> Self {
        var result = Self()
        result.palette = Palette(rawValue: prefs.string(forKey: "Look") ?? "") ?? .graphite
        if let value = prefs.object(forKey: "Accent") as? Int, (0...0xffffff).contains(value) {
            result.accent = value
        }
        result.multicolor = prefs.object(forKey: "ProjectColors") as? Bool ?? true
        result.font = TypeChoice(rawValue: prefs.string(forKey: "TerminalFont") ?? "") ?? .system
        let size = prefs.integer(forKey: "FontSize")
        if (10...22).contains(size) { result.fontSize = size }
        result.motion = TerminalMotion(rawValue: prefs.string(forKey: "Motion") ?? "") ?? .soft
        result.glass = prefs.object(forKey: "Glass") as? Bool ?? true
        result.material = GlassMaterial(rawValue:prefs.string(forKey:"GlassMaterial") ?? "") ?? .regular
        for region in BackgroundRegion.allCases {
            if let value = prefs.object(forKey:region.rawValue) as? Int, (0...100).contains(value) {
                result[region] = value
            }
        }
        // Only Preview 9 stored one percentage. Never derive the sidebar from
        // either of the other two settings, including at zero transparency.
        if prefs.object(forKey:BackgroundRegion.terminal.rawValue) == nil {
            if !result.glass { result.windowTransparency = 0 }
            result.terminalTransparency = result.windowTransparency
        }
        return result
    }

    func save(to prefs: UserDefaults) {
        prefs.set(palette.rawValue, forKey: "Look")
        prefs.set(accent, forKey: "Accent")
        prefs.set(multicolor, forKey: "ProjectColors")
        prefs.set(font.rawValue, forKey: "TerminalFont")
        prefs.set(fontSize, forKey: "FontSize")
        prefs.set(motion.rawValue, forKey: "Motion")
        prefs.set(glass, forKey: "Glass")
        prefs.set(material.rawValue, forKey: "GlassMaterial")
        for region in BackgroundRegion.allCases { prefs.set(self[region], forKey:region.rawValue) }
    }
}

struct Paint {
    let style: DesktopStyle
    var solid: NSColor { isPrism ? .black : NSColor(hex: style.palette.colors.base) }
    var panel: NSColor { isPrism ? NSColor(white:0.075,alpha:1) : NSColor(hex: style.palette.colors.panel) }
    var text: NSColor { isPrism ? NSColor(white:0.93,alpha:1) : NSColor(hex: style.palette.colors.text) }
    var secondary: NSColor { isPrism ? NSColor(white:0.625,alpha:1) : NSColor(hex: style.palette.colors.secondary) }
    var line: NSColor { text.withAlphaComponent(0.10) }
    var selection: NSColor { accent.withAlphaComponent(0.14) }
    var accent: NSColor { isPrism ? .white : NSColor(hex: style.accent) }
    func color(_ n: Int) -> NSColor {
        guard !isPrism, style.multicolor else { return accent }
        let values = [style.accent] + [0xf5b885,0x87c4fe,0xf792b5,0xe0d681,0xb7a1ff,0x86d8f6].filter { $0 != style.accent }
        return NSColor(hex: values[values.indices.contains(n) ? n : 0])
    }
    // The prompt uses ANSI bright magenta, so changing the accent recolors
    // even an already running zsh. Truecolor output remains the CLI's choice.
    var ansiRGB: [Int] {
        [0x353540,0xff848e,0x99c69a,0xe6bf79,0x83abf4,0xd9a2ed,0x83ccd9,0xd4d5dc,
                      0x878797,0xff969e,0xb5d9a9,0xffd88f,0xa3caff,isPrism ? 0xffb7e7 : style.accent,0x9bdef4,style.palette.colors.text]
    }
    var ansi: [LabTerm.Color] {
        ansiRGB.map { LabTerm.Color(red8: UInt16($0 >> 16), green8: UInt16(($0 >> 8) & 255), blue8: UInt16($0 & 255)) }
    }
}
