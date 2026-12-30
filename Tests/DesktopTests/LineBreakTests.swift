import AppKit
import Testing
@testable import Desktop

@Test @MainActor func shiftedReturnDoesNotSubmitADraft() {
    for key:UInt16 in [36,76] {
        for agent:AgentKind in [.codex,.pi] {
            for bracketed in [false,true] {
                #expect(InputTerminal.lineBreak(kind:agent,key:key,flags:[.shift,.numericPad,.capsLock],
                    composing:false,bracketed:bracketed) == "\u{1b}[13;2u")
            }
        }
    }
    for flags:NSEvent.ModifierFlags in [[],.command,[.command,.shift],[.option,.shift],[.control,.shift]] {
        #expect(InputTerminal.lineBreak(kind:.codex,key:36,flags:flags,composing:false,bracketed:true)==nil)
    }
    #expect(InputTerminal.lineBreak(kind:.codex,key:36,flags:.shift,composing:true,bracketed:true)==nil)
    #expect(InputTerminal.lineBreak(kind:.codex,key:2,flags:.shift,composing:false,bracketed:true)==nil)
    #expect(InputTerminal.lineBreak(kind:.zsh,key:36,flags:.shift,composing:false,bracketed:false)==nil)
    #expect(InputTerminal.lineBreak(kind:.claude,key:36,flags:.shift,composing:false,bracketed:true)=="\u{1b}[200~\n\u{1b}[201~")
}
