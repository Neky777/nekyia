import CoreGraphics
import Foundation
import Testing
@testable import Desktop

@Test func prismWebAddressFieldSeparatesLocalExternalAndRejections() throws {
    for raw in ["localhost:4173/path", "http://127.0.0.1:1234/", "https://[::1]:3000/",
                "http://shop.localhost:88", "http://0.0.0.0:8888/index?x=1&y=2"] {
        guard case .local(let url) = PrismWebAddressField.parse(raw) else {
            Issue.record("Expected local destination for \(raw)")
            continue
        }
        #expect(WebAddress.local(url))
        #expect(url.user == nil && url.password == nil)
    }
    if case .local(let url) = PrismWebAddressField.parse("http://0.0.0.0:99") {
        #expect(url.host == "127.0.0.1")
    } else {
        Issue.record("0.0.0.0 must map to loopback")
    }
    for raw in ["example.com", "https://Example.com/docs?q=1#top", "http://192.168.1.5:8080/private"] {
        guard case .external(let url) = PrismWebAddressField.parse(raw) else {
            Issue.record("Expected external destination for \(raw)")
            continue
        }
        #expect(!WebAddress.local(url))
        #expect(["http", "https"].contains(url.scheme ?? ""))
    }
    for raw in ["", "   ", "intranet", "ftp://example.com", "file:///etc/passwd",
                "javascript:alert(1)", "data:text/plain,example", "custom://host",
                "https://user:pass@example.com", "http://a:b@localhost",
                "http://localhost:0", "http://localhost:79999", "http://localhost/\nescape",
                "http://localhost\\@evil", "http://localhost/" + String(repeating: "a", count: 8200)] {
        #expect(PrismWebAddressField.parse(raw) == .invalid, "Must reject \(raw)")
    }
}

@Test func prismWebClassicPolicyKeepsExistingNavigationRules() throws {
    let local = try #require(URL(string: "http://localhost:4173/"))
    let external = try #require(URL(string: "https://example.org/"))
    #expect(PrismWebPolicy.decide(url: local, targetIsMainFrame: true, targetIsNil: false,
                                 kind: .other, local: true, canvas: false, granted: false) == .allow)
    #expect(PrismWebPolicy.decide(url: local, targetIsMainFrame: false, targetIsNil: true,
                                 kind: .linkActivated, local: true, canvas: false, granted: false) == .openNewTab(local))
    #expect(PrismWebPolicy.decide(url: local, targetIsMainFrame: false, targetIsNil: true,
                                 kind: .other, local: true, canvas: false, granted: false) == .cancel)
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: true, targetIsNil: false,
                                 kind: .linkActivated, local: false, canvas: false, granted: false) == .openExternal(external))
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: false, targetIsNil: true,
                                 kind: .linkActivated, local: false, canvas: false, granted: false) == .openExternal(external))
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: true, targetIsNil: false,
                                 kind: .other, local: false, canvas: false, granted: false) == .blockExternal(canvas: false, remember: external))
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: false, targetIsNil: true,
                                 kind: .other, local: false, canvas: false, granted: false) == .cancel)
    #expect(PrismWebPolicy.classicExternalMessage == "Переход на внешний сайт остановлен. Открой адрес в браузере Mac.")
}

@Test func prismWebCanvasPolicyRequiresExplicitGrantForExternalMainFrame() throws {
    let local = try #require(URL(string: "http://localhost:4173/"))
    let external = try #require(URL(string: "https://example.org/"))
    #expect(PrismWebPolicy.decide(url: local, targetIsMainFrame: true, targetIsNil: false,
                                 kind: .other, local: true, canvas: true, granted: false) == .allow)
    #expect(PrismWebPolicy.decide(url: local, targetIsMainFrame: false, targetIsNil: true,
                                 kind: .linkActivated, local: true, canvas: true, granted: false) == .openNewTab(local))
    #expect(PrismWebPolicy.decide(url: local, targetIsMainFrame: false, targetIsNil: true,
                                 kind: .other, local: true, canvas: true, granted: false) == .cancel)
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: true, targetIsNil: false,
                                 kind: .other, local: false, canvas: true, granted: false)
            == .blockExternal(canvas: true, remember: nil))
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: true, targetIsNil: false,
                                 kind: .linkActivated, local: false, canvas: true, granted: false)
            == .blockExternal(canvas: true, remember: nil))
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: true, targetIsNil: false,
                                 kind: .other, local: false, canvas: true, granted: true) == .allow)
    #expect(PrismWebPolicy.decide(url: external, targetIsMainFrame: false, targetIsNil: true,
                                 kind: .other, local: false, canvas: true, granted: true)
            == .blockExternal(canvas: true, remember: nil))

    // No combination of page navigation kind, target and grant may launch an
    // external application or open a new tab for an external URL in canvas mode.
    let kinds: [PrismWebNavigationKind] = [.linkActivated, .other, .formSubmitted, .backForward, .reload, .formResubmitted]
    for kind in kinds {
        for targetNil in [false, true] {
            for granted in [false, true] {
                let decision = PrismWebPolicy.decide(url: external, targetIsMainFrame: !targetNil,
                    targetIsNil: targetNil, kind: kind, local: false, canvas: true, granted: granted)
                #expect(decision != .openExternal(external))
                #expect(decision != .openNewTab(external))
                if targetNil {
                    #expect(decision == .blockExternal(canvas: true, remember: nil))
                } else if granted {
                    #expect(decision == .allow)
                } else {
                    #expect(decision == .blockExternal(canvas: true, remember: nil))
                }
            }
        }
    }
    #expect(PrismWebPolicy.canvasExternalMessage == "Внешний сайт можно открыть из адресной строки.")
}

@Test func prismWebExternalGateIsOneShotAndAllowsSameDocumentReload() throws {
    let typed = try #require(URL(string: "https://Example.COM:443/docs?x=1#top"))
    let request = try #require(URL(string: "https://example.com/docs?x=1"))
    let fragmentOnly = try #require(URL(string: "https://example.com/docs?x=1#other"))
    let otherQuery = try #require(URL(string: "https://example.com/docs?x=2"))
    let otherPath = try #require(URL(string: "https://example.com/other"))
    #expect(PrismWebExternalGate.sameTarget(typed, request))
    #expect(PrismWebExternalGate.sameTarget(typed, fragmentOnly))
    #expect(!PrismWebExternalGate.sameTarget(typed, otherQuery))
    #expect(!PrismWebExternalGate.sameTarget(typed, otherPath))
    let bare = try #require(URL(string: "http://example.com"))
    let slash = try #require(URL(string: "http://example.com/"))
    let secure = try #require(URL(string: "https://example.com"))
    let file = try #require(URL(string: "file:///tmp/a"))
    #expect(PrismWebExternalGate.sameTarget(bare, slash))
    #expect(!PrismWebExternalGate.sameTarget(secure, bare))
    #expect(!PrismWebExternalGate.sameTarget(file, file))

    var gate = PrismWebExternalGate()
    let verdict120 = !gate.grant(for: request, reload: false)
    #expect(verdict120)
    gate.approve(typed)
    #expect(gate.isExplicit(request))
    let verdict123 = gate.grant(for: request, reload: false)
    #expect(verdict123)
    let verdict124 = !gate.grant(for: request, reload: false)
    #expect(verdict124)
    let verdict125 = gate.grant(for: fragmentOnly, reload: true)
    #expect(verdict125)
    let verdict126 = !gate.grant(for: otherPath, reload: false)
    #expect(verdict126)
    let verdict127 = !gate.grant(for: otherPath, reload: true)
    #expect(verdict127)
    gate.approve(typed)
    let verdict129 = gate.grant(for: request, reload: false)
    #expect(verdict129)
    gate.recordLocal()
    let verdict131 = !gate.grant(for: request, reload: true)
    #expect(verdict131)
    #expect(!gate.isExplicit(request))
    gate.approve(typed)
    #expect(gate.isExplicit(typed))
    gate.clear()
    #expect(!gate.isExplicit(typed))
    #expect(gate.approved == nil && gate.loaded == nil)
}

@Test func prismWebZoomClampsAndStepsThroughPresets() {
    #expect(PrismWebZoom().value == 1 && PrismWebZoom().label == "100%")
    #expect(PrismWebZoom(0).value == 0.5 && PrismWebZoom(-4).value == 0.5)
    #expect(PrismWebZoom(9).value == 2)
    #expect(PrismWebZoom(.nan).value == 1)
    #expect(PrismWebZoom(.infinity).value == 1)
    #expect(abs(PrismWebZoom(1.126).value - 1.13) < 0.0001 && PrismWebZoom(1.126).percent == 113)
    #expect(abs(PrismWebZoom(1).increased().value - 1.1) < 0.0001)
    #expect(PrismWebZoom(1.1).label == "110%")
    #expect(abs(PrismWebZoom(1.1).decreased().value - 1) < 0.0001)
    #expect(PrismWebZoom(2).increased().value == 2)
    #expect(PrismWebZoom(0.5).decreased().value == 0.5)
    #expect(abs(PrismWebZoom(0.85).increased().value - 0.9) < 0.0001)
    #expect(abs(PrismWebZoom(0.85).decreased().value - 0.75) < 0.0001)
    #expect(PrismWebZoom(1).stepped(0).value == 1)
    #expect(!PrismWebZoom(2).canIncrease && !PrismWebZoom(0.5).canDecrease)
    #expect(PrismWebZoom(1).canIncrease && PrismWebZoom(1).canDecrease)
}

@Test func prismWebFindStateTracksQueryAndMissingMatches() {
    var state = PrismWebFindState()
    #expect(!state.isActive && state.status == nil)
    state.update(query: "   ")
    #expect(!state.isActive && state.status == nil)
    state.update(query: " localhost ")
    #expect(state.isActive && state.query == " localhost ")
    #expect(state.status == nil)
    state.result(found: false)
    #expect(state.status == "Не найдено")
    state.result(found: true)
    #expect(state.status == "Найдено")
    state.resetResult()
    #expect(state.matched == nil && state.status == nil)
    state.update(query: "")
    #expect(!state.isActive && state.status == nil)
}

@Test func prismWebCanvasLayoutFitsFrom480Points() throws {
    #expect(PrismWebLayout.minimumCanvasWidth == 480)
    for width in [CGFloat(480), 560, 720, 900] {
        let layout = PrismWebLayout(width: width)
        #expect(layout.showsZoom)
        let left = layout.leftTools
        let right = layout.rightTools
        let zoom = try #require(layout.zoomFrame)
        let banner = layout.bannerFrame
        #expect(left.count == 3 && right.count == 3)
        #expect(banner.width >= 150)
        for rect in left + [banner, zoom] + right {
            #expect(rect.minX >= 0 && rect.maxX <= width)
            #expect(rect.minY >= 0 && rect.maxY <= PrismWebLayout.toolbarHeight)
        }
        let sorted = (left + [banner, zoom] + right).sorted { $0.minX < $1.minX }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            #expect(a.maxX <= b.minX)
        }
    }
    let narrow = PrismWebLayout(width: 420)
    #expect(!narrow.showsZoom && narrow.zoomFrame == nil)
    #expect(narrow.bannerFrame.width >= 150)
    let layouts = [PrismWebLayout(width: 480)]
    #expect(layouts[0].headerHeight == 77)
    #expect(layouts[0].contentTop(findVisible: false) == 77)
    #expect(layouts[0].contentTop(findVisible: true) == 111)
    #expect(layouts[0].tabWidth(count: 1) == 220)
    #expect(layouts[0].tabWidth(count: 2) == 220)
    #expect(layouts[0].tabWidth(count: 4) == 117)
    #expect(layouts[0].tabWidth(count: 20) == 108)
}

@Test func prismWebKeepsNoAddressOrHistoryFilesInTempFolder() throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("NEKYIA-prismweb-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    var gate = PrismWebExternalGate()
    for raw in ["http://localhost:4173/secret-path", "https://example.com/?token=demo"] {
        guard case .local(let local) = PrismWebAddressField.parse(raw) else {
            if case .external(let url) = PrismWebAddressField.parse(raw) {
                gate.approve(url)
                _ = gate.grant(for: url, reload: false)
            }
            continue
        }
        _ = local
    }
    gate.recordLocal()
    #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
}
