import AppKit

/// A display transform for agent panes. Never written back into terminal
/// attributes, the OSC palette, the selection, or the session stream.
enum AgentInk {
    typealias RGB = (UInt8, UInt8, UInt8)

    // Keep neutral text and subtle greys, give cool UI accents a silvery tone.
    // Leave more chroma in the reds, greens and ambers used in diagnostics.
    // The same projection on both sides keeps matching fg/bg pairs invisible.
    static func project(_ red: UInt8, _ green: UInt8, _ blue: UInt8, mono: Bool = false) -> RGB {
        let r = Int(red), g = Int(green), b = Int(blue)
        let peak = max(r, g, b), range = peak - min(r, g, b)
        if mono {
            // Preserve neutral contrast. Lift saturated text without making
            // a dark background as bright as the text drawn on it.
            let luma = (r * 3 + g * 6 + b) / 10
            let grey = UInt8(luma + (peak - luma) * min(85, max(0, peak - 65)) / 100)
            return (grey, grey, grey)
        }
        guard range > 12 else { return (red, green, blue) }
        let warm = r > b && r >= g
        let greenLead = g > r && g - b > range / 6
        let retention = (warm || greenLead) ? 57 : 15
        // Keep dark backgrounds dark. Mix bright chromatic strokes towards
        // their strongest channel to keep thin glyphs legible against black.
        let grey = (r * 3 + g * 6 + b) / 10
        let lift = min(78, max(0, peak - 64))
        let base = grey + (peak - grey) * lift / 100
        func mix(_ channel: Int) -> UInt8 {
            UInt8((channel * retention + base * (100 - retention) + 50) / 100)
        }
        return (mix(r), mix(g), mix(b))
    }

    // Only Codex Soft and Mono normalize neutral prompt surfaces. Leave inverse
    // selections, diagnostics, and foreground colours to the terminal.
    static func codexBackground(_ color: Attribute.Color) -> Attribute.Color {
        switch color {
        case .trueColor(let r, let g, let b) where r == g && g == b && (18...48).contains(r):
            return .defaultColor
        case .ansi256(233...236): return .defaultColor
        default: return color
        }
    }

    static func native(_ color: Color, mono: Bool = false) -> NSColor {
        let (r,g,b) = project(UInt8(color.red >> 8), UInt8(color.green >> 8), UInt8(color.blue >> 8), mono: mono)
        return .make(red: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: 1)
    }
}

#if ICHOR
/// Both terminal renderers use the same display-only agent palette.
public func agentRGB(_ rgb: UInt32, ink: UInt8, background: Bool) -> UInt32 {
    guard ink != 0 else { return rgb }
    let r = UInt8(truncatingIfNeeded: rgb >> 16), g = UInt8(truncatingIfNeeded: rgb >> 8)
    let b = UInt8(truncatingIfNeeded: rgb)
    if background, ink & 4 != 0, AgentInk.codexBackground(.trueColor(red:r, green:g, blue:b)) == .defaultColor { return 0 }
    let (red, green, blue) = AgentInk.project(r, g, b, mono: ink & 3 == 2)
    return UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
}
#endif
