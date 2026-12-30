import AppKit
import Testing
@testable import Desktop

@Suite struct Prism53Tests {
    @Test func systemAndManualSelection() {
        #expect(PrismLanguage.system.resolve(["ru-RU","en-US"]) == .russian)
        #expect(PrismLanguage.system.resolve(["fr","RU_RU"]) == .russian)
        #expect(PrismLanguage.system.resolve(["en-GB","ru"]) == .english)
        #expect(PrismLanguage.system.resolve(["zh","de"]) == .english)
        #expect(PrismLanguage.system.resolve([]) == .english)
        #expect(PrismLanguage.russian.resolve(["en"]) == .russian)
        #expect(PrismLanguage.english.resolve(["ru"]) == .english)
    }

    @Test func preferencesRemainLocal() throws {
        let domain = "art.nekyia.test-language.\(UUID())"
        let prefs = try #require(UserDefaults(suiteName:domain))
        defer {prefs.removePersistentDomain(forName:domain)}
        #expect(PrismLanguage.selection(in:prefs) == .system)
        for choice in PrismLanguage.allCases {
            prefs.set(choice.rawValue,forKey:PrismLanguage.key)
            #expect(PrismLanguage.selection(in:prefs) == choice)
        }
        prefs.set("unknown",forKey:PrismLanguage.key)
        #expect(PrismLanguage.selection(in:prefs) == .system)
        #expect(prefs.persistentDomain(forName:domain)?["AppleLanguages"] == nil)
    }

    @Test func storedNamesStayVerbatim() throws {
        var w = Workspace()
        #expect(w.desk.name == "Мой стол")
        let renamed = w.renameDesk("Мой стол — Site 1")
        let created = w.newDesk("My work",copy:false)
        #expect(renamed && created)
        let saved = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(w))
        #expect(saved.desk.displayName == "My work")
        #expect(saved.savedDesks?.first?.displayName == "Мой стол — Site 1")
        var newDesk = saved.desk
        newDesk.name = "Мой стол"
        #expect(newDesk.displayName == "Мой стол")
    }

    @Test func paneMovementUsesBoundedOffsets() {
        let frame = CGRect(x:100,y:45,width:600,height:400)
        #expect(PrismMotion.displacement(from:frame,to:frame) == .zero)
        #expect(PrismMotion.displacement(from:.zero,to:frame) == .zero)
        let old = frame.offsetBy(dx:-4,dy:3)
        #expect(PrismMotion.displacement(from:old,to:frame) == CGPoint(x:-4,y:3))
        let far = PrismMotion.displacement(from:frame.offsetBy(dx:800,dy:600),to:frame)
        #expect(abs(hypot(far.x,far.y) - 36) < 0.001)
        #expect(far.x > 0 && far.y > 0)
    }
}
