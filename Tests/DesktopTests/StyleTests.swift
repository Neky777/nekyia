import Foundation
import Testing
@testable import Desktop

@Test func onlyDarkPalettesAndOldDefaults() throws {
    let key = "art.nekyia.appearance-test.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName: key))
    defer { prefs.removePersistentDomain(forName: key) }
    for old in ["light","system","dark","unknown"] {
        prefs.set(old, forKey: "Look")
        prefs.set(980, forKey: "FontSize")
        prefs.set(-1, forKey: "Accent")
        #expect(DesktopStyle.load(from: prefs) == DesktopStyle())
    }
    for theme in Palette.allCases {
        let v = theme.colors.base
        #expect((v >> 16) < 50 && ((v >> 8) & 255) < 50 && (v & 255) < 50)
    }
}

@Test func customAppearanceSurvivesRelaunch() throws {
    let key = "art.nekyia.appearance-test.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName: key))
    defer { prefs.removePersistentDomain(forName: key) }
    for palette in Palette.allCases {
        let style = DesktopStyle(palette: palette, accent: 0xff88bb, multicolor: false,
                                 font: .monaco, fontSize: 17, motion: .direct, glass: false, material:.clear,
                                 windowTransparency: 65, sidebarTransparency: 39, terminalTransparency: 8)
        style.save(to: prefs)
        #expect(DesktopStyle.load(from: prefs) == style)
        let paint = Paint(style: style)
        #expect(paint.ansi.count == 16)
        #expect(paint.accent == paint.color(5))
    }
}

@Test func terminalResizePacket() {
    #expect(TerminalSize(rows: 32, columns: 96, width: 768, height: 512).bytes == [0,32,0,96,3,0,2,0])
    #expect(TerminalSize(rows: 0, columns: 8192, width: -1, height: 90000).bytes == [0,1,4,0,0,0,255,255])
}

@Test func independentBackgroundsAndReducedTransparency() {
    var style = DesktopStyle()
    for glass in [false,true] {
        style.glass = glass
        for a in [0,22,60,99,100] {
            style[.window] = a
            for b in [100,65,0] {
                style[.sidebar] = b
                for c in [100,55,7,0] {
                    style[.terminal] = c
                    #expect(style.backgroundAlpha(for:.window,reduced:false) == max(0.01,1-CGFloat(a)/100))
                    #expect(style.backgroundAlpha(for:.sidebar,reduced:false) == 1-CGFloat(b)/100)
                    #expect(style.backgroundAlpha(for:.terminal,reduced:false) == 1-CGFloat(c)/100)
                    for region in BackgroundRegion.allCases {
                        #expect(style.backgroundAlpha(for:region,reduced:true) == 1)
                    }
                }
            }
        }
    }
}

@Test func glassDiffusesIndependentlyOfTintUntilNearlyClear() {
    var style = DesktopStyle()
    for glass in [true,false] {
        style.glass = glass
        for region in BackgroundRegion.allCases {
            for n in 0...100 {
                style[region] = n
                let layers = style.layers(for:region,reduced:false)
                #expect(layers.tint == style.backgroundAlpha(for:region,reduced:false))
                let enabled = region == .sidebar || (region == .terminal && glass)
                if !enabled || n == 0 || n == 100 {
                    #expect(layers.material == 0)
                } else if n <= 90 {
                    #expect(abs(layers.material - 1) < 0.00001)
                } else {
                    #expect(abs(layers.material - CGFloat(100 - n)/10) < 0.00001)
                }
                let reduced = style.layers(for:region,reduced:true)
                #expect(reduced.tint == 1 && reduced.material == 0)
            }
        }
    }
}

@Test func independentSidebarOnUpgradeFromPreview10() throws {
    let key = "art.nekyia.sidebar-test.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName:key))
    defer { prefs.removePersistentDomain(forName:key) }
    prefs.set(95,forKey:"BackgroundTransparency")
    prefs.set(13,forKey:"TerminalTransparency")
    prefs.set(false,forKey:"Glass")
    for prior in [-5,101,500] {
        prefs.set(prior,forKey:"SidebarTransparency")
        #expect(DesktopStyle.load(from:prefs).sidebarTransparency == DesktopStyle().sidebarTransparency)
    }
    prefs.removeObject(forKey:"SidebarTransparency")
    var style = DesktopStyle.load(from:prefs)
    #expect(style.windowTransparency == 95 && style.sidebarTransparency == 65 && style.terminalTransparency == 13)
    style[.sidebar] = -5
    style.save(to:prefs)
    #expect(DesktopStyle.load(from:prefs).sidebarTransparency == 0)
    style[.sidebar] = 102
    style.save(to:prefs)
    #expect(DesktopStyle.load(from:prefs).sidebarTransparency == 100)
    #expect(DesktopStyle.load(from:prefs).windowTransparency == 95)
    #expect(DesktopStyle.load(from:prefs).terminalTransparency == 13)
}

@Test func oldSliderMigratesOnlyOnce() throws {
    let key = "art.nekyia.migration-test.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName:key))
    defer { prefs.removePersistentDomain(forName:key) }
    prefs.set(100,forKey:"BackgroundTransparency")
    var old = DesktopStyle.load(from:prefs)
    #expect(old.windowTransparency == 100 && old.terminalTransparency == 100)
    prefs.set(false,forKey:"Glass")
    let off = DesktopStyle.load(from:prefs)
    #expect(off.windowTransparency == 0 && off.terminalTransparency == 0)
    old.terminalTransparency = 0
    old.material = .clear
    old.save(to:prefs)
    prefs.set(43,forKey:"BackgroundTransparency")
    let current = DesktopStyle.load(from:prefs)
    #expect(current.windowTransparency == 43 && current.terminalTransparency == 0 && current.material == .clear)
}

@Test func workspaceOptionDefaultsAndRoundTrip() throws {
    let key = "art.nekyia.options-test.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName:key))
    defer { prefs.removePersistentDomain(forName:key) }
    prefs.set("no-such-cli",forKey:"FirstAgent")
    prefs.set(20.0,forKey:"BrowserWidth")
    prefs.set(-1,forKey:"TerminalScrollback")
    #expect(WorkspacePreferences.load(prefs) == WorkspacePreferences())
    #expect(WorkspacePreferences.load(prefs).isolatedWorkers)
    prefs.set(false,forKey:"NewTeamWorktrees")
    #expect(!WorkspacePreferences.load(prefs).isolatedWorkers)
    prefs.set("claude",forKey:"Favorite")
    var options = WorkspacePreferences(autoRepository:false,completionSound:false,firstAgent:.pi,
        isolatedWorkers:true,scrollback:50000,browserWidth:0.73,newLocalTab:false)
    options.save(prefs)
    #expect(WorkspacePreferences.load(prefs) == options)
    options.firstAgent = nil
    options.save(prefs)
    #expect(WorkspacePreferences.load(prefs).firstAgent == nil && prefs.string(forKey:"Favorite") == "claude")
}
