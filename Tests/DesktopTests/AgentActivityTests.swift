import Foundation
import Testing
@testable import Desktop

@Test @MainActor func replySupersedesQueuedActivityButPreservesPreviewAndLaterOutput() async {
    let gate = RedrawGate()
    let first = await withCheckedContinuation { done in
        gate.submit { done.resume(returning: $0) }
        gate.answerArrived()
    }
    #expect(!first)
    let second = await withCheckedContinuation { done in
        gate.submit { done.resume(returning: $0) }
        gate.answerArrived()
        gate.submit { _ in Issue.record("Expected the existing wake to handle new output") }
    }
    #expect(second)
}

@Test func progressNeedsARealCLISignal() {
    #expect(AgentActivity.footer(["Working from home", "› check the test logs"],kind:.codex) == .idle)
    #expect(AgentActivity.footer(["› print esc to interrupt"],kind:.codex) == .idle)
    #expect(AgentActivity.footer(["• Working (11s • esc to interrupt)"],kind:.zsh) == .idle)
    #expect(AgentActivity.footer(["• Working (11s • esc to interrupt)", "Worked for 12s"],kind:.codex) == .idle)
    #expect(AgentActivity.footer(["• Working (11s • esc to interrupt)"] + Array(repeating:"",count:14),kind:.codex) == .working)
    for agent in [AgentKind.codex, .pi, .claude, .agy, .cursor] {
        #expect(AgentActivity.footer(["• Working (11s • esc to interrupt)", "›"],kind:agent) == .working)
    }
    #expect(AgentActivity.footer(["⠙ Working..."],kind:.pi) == .working)
    #expect(AgentActivity.footer(["tab agents   esc interrupt"],kind:.opencode) == .working)
}

@Test func approvalHasPriorityAndNeedsMoreThanOnePhrase() {
    #expect(AgentActivity.footer(["Would you like to run this? discussion"],kind:.codex) == .idle)
    #expect(AgentActivity.footer(["• Working (esc to interrupt)", "Would you like to run the following command?",
        "› 1. Yes, proceed (y)", "Enter to confirm or esc to cancel"],kind:.codex) == .waiting)
    #expect(AgentActivity.aggregate([.working,.reply,.failed,.waiting]) == .waiting)
    #expect(AgentActivity.aggregate([.idle,.working]) == .working)
    #expect(AgentActivity.aggregate([]) == .idle)
    #expect(AgentActivity.badge(.idle,runningTeam:true,unread:false) == .working)
    #expect(AgentActivity.badge(.idle,runningTeam:true,unread:true) == .reply)
    #expect(AgentActivity.badge(.offline,runningTeam:true,unread:true) == .offline)
}

@Test func bannersAreOptInAndScopedToAttention() {
    for state in [AgentActivity.working,.idle,.failed,.offline,.waiting,.reply] {
        #expect(!AgentActivity.banner(for:state,leader:true,enabled:false,background:true))
        #expect(!AgentActivity.banner(for:state,leader:true,enabled:true,background:false))
        #expect(AgentActivity.banner(for:state,leader:false,enabled:true,background:true) == (state == .waiting))
        #expect(AgentActivity.banner(for:state,leader:true,enabled:true,background:true) == (state == .waiting || state == .reply))
    }
    let name = "Prism.Agents.\(UUID().uuidString)"
    guard let prefs = UserDefaults(suiteName:name) else { Issue.record("test defaults");return }
    defer {prefs.removePersistentDomain(forName:name)}
    var options = WorkspacePreferences.load(prefs)
    #expect(!options.agentBanners)
    options.agentBanners = true
    options.save(prefs)
    #expect(WorkspacePreferences.load(prefs).agentBanners)
}

@Test func activitySwitchCyclesWithoutJumpingToIdleShells() {
    let a=UUID(), b=UUID(), c=UUID(), d=UUID()
    let items:[(UUID,AgentActivity)] = [(a,.working),(b,.waiting),(c,.idle),(d,.working)]
    #expect(AgentActivity.next(items,after:c) == b)
    #expect(AgentActivity.next(items,after:b) == a)
    #expect(AgentActivity.next(items,after:a) == d)
    #expect(AgentActivity.next(items,after:d) == b)
    #expect(AgentActivity.next([(a,.idle)],after:nil) == nil)
}

@Test func footerReadsOnlyTheCurrentRowsInOrder() {
    var reader = AgentFooter()
    let working = "• Working (7s • esc to interrupt)"
    let done = "Worked for 7s"
    let question = "Подтвердить выполнение?"
    let menu = "Enter для подтверждения"
    #expect(reader.classify([question,menu,working],kind:.codex) == .waiting)
    #expect(reader.classify([working,menu,question],kind:.codex) == .waiting)
    #expect(reader.classify([working,menu],kind:.codex) == .working)
    #expect(reader.classify([working,question],kind:.codex) == .working)
    #expect(reader.classify([working,done],kind:.codex) == .idle)
    #expect(reader.classify([done,working],kind:.codex) == .working)
    #expect(reader.classify([done,working,done],kind:.codex) == .idle)
    #expect(reader.classify(["Enter to submit  •  esc to go back"],kind:.codex) == .waiting)
    #expect(reader.classify([],kind:.codex) == .idle)
    #expect(reader.classify(["⠙Working"],kind:.pi) == .working)
    #expect(reader.classify(["⠙Working"],kind:.codex) == .idle)
    #expect(reader.classify(["esc interrupt"],kind:.opencode) == .working)
    #expect(reader.classify(["esc interrupt"],kind:.zsh) == .idle)
    #expect(reader.classify(["esc interrupt"],kind:.pi) == .idle)
    let overflow = (0..<40).map { "output \($0)" } + [working]
    #expect(reader.classify(overflow,kind:.codex) == .working)
    #expect(reader.classify(overflow + [done],kind:.codex) == .idle)
}
