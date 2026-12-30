import Foundation
import Testing
@testable import Desktop

struct ConversationNameTests {
    @Test func shortLabels() {
        #expect(ConversationName.make("эй бро найди исходники nekyia на моем маке будем дорабатывать") == "Исходники NEKYIA")
        #expect(ConversationName.make("Подготовь окружение текущего проекта") == "Настройка окружения")
        #expect(ConversationName.make("Please create a product page") == "Product page")
        #expect(ConversationName.make("token=very-private") == nil)
        #expect(ConversationName.make("open https://example.com/test") == nil)
        #expect(!Session("zsh").canSuggestName)
        #expect(!Session("My terminal",agent:.codex).canSuggestName)
    }

    @Test func originalAndManualNames() throws {
        var w = Workspace()
        let a = Session("Codex",agent:.codex), b = Session("Codex 2",agent:.codex)
        _ = w.include(Project(URL(fileURLWithPath:"/tmp/studio"),color:0,sessions:[a,b]))
        w.suggestName("Landing page",for:a)
        w.suggestName("Landing page",for:b)
        #expect(w.session(a.id)?.displayName == "Landing page")
        #expect(w.session(b.id)?.displayName == "Landing page · 2")
        let stored = try JSONEncoder().encode(w.session(a.id))
        let restored = try JSONDecoder().decode(Session.self,from:stored)
        #expect(restored.title == "Codex")
        #expect(restored.displayName == "Landing page")
        w.restoreName(a.id)
        w.rename(b.id,"Codex 2")
        w.suggestName("Stale label",for:a)
        w.suggestName("Stale label",for:b)
        #expect(w.session(a.id)?.displayName == "Codex")
        #expect(w.session(b.id)?.displayName == "Codex 2")
    }

    @Test func oldHistoryRequiresAnExactMatch() {
        let legacy = "эй бро найди исходники nekyia на моем маке будем дорабатыва…"
        #expect(ConversationName.matchesIndex(legacy, "эй бро найди исходники nekyia на моем маке будем дорабатывать"))
        #expect(!ConversationName.matchesIndex(legacy, "эй бро найди исходники другого проекта"))
        #expect(!ConversationName.matchesIndex("Моё собственное имя сессии","Моё собственное имя сессии Codex"))
        var s = Session("Подготовь окружение текущего проекта",agent:.codex)
        s.history = HistoryLink(source:"s_123456789012",conversation:UUID().uuidString.lowercased(),wasLeader:false)
        let source = ConversationNameSource(store:HistoryStore(["HOME":"/nonexistent"]))
        #expect(source.label(s,path:"/tmp",originals:[:]) == nil)
        #expect(source.label(s,path:"/tmp",originals:["s_123456789012":s.title]) == "Настройка окружения")
        #expect(source.label(s,path:"/tmp",originals:["s_123456789012":"Different"]) == nil)
    }
}
