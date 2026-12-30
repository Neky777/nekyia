import Darwin
import Foundation
@testable import LabTerm
import Testing
@testable import Desktop

@Test func mobileRowsKeepIndentationClustersAndBlankLines() {
    let family = "👩🏽‍💻"
    #expect(MobileTerminal.line("  京都 e\u{301} " + family + "   ") == "  京都 e\u{301} " + family)
    #expect(MobileTerminal.line("   ") == "")
    #expect(MobileTerminal.line("a\u{1b}b\u{85}c\u{2028}d") == "a b c d")
    let prefix = String(repeating: "x", count: MobileTerminal.maxLineBytes - 1)
    #expect(MobileTerminal.line(prefix + family) == prefix)
}

@Test func mobileSwiftTermConcealAndWideGlyphs() throws {
    let terminal = HeadlessTerminal { _ in }
    let bytes = "  北\u{1b}[8m秘a\u{1b}[0mB\u{1b}[31;41mx\u{1b}[0mC   "
    terminal.dataReceived(slice: Array(bytes.utf8)[...])
    let screen = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0))
    let row = try #require(screen.rows.first)
    #expect(row.text.contains("秘a"))
    #expect(MobileTerminal.line(row) == "  北   B C")
    #expect(terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) == screen)
}

@Test func mobileAcceptsOneBoundedLineAndOneReturn() {
    let text = "  Привет 京都 👩🏽‍💻  "
    #expect(MobileTerminal.input(text) == Array((text + "\r").utf8))
    let longest = String(repeating: "北", count: MobileTerminal.maxInputUnits)
    #expect(MobileTerminal.input(longest)?.count == longest.utf8.count + 1)
    for invalid in ["", "   ", "\u{200b}", "a\rb", "a\nb", "a\tb", "  !ls", "\0", "\u{1b}[201~", "\u{7f}", "\u{9b}A",
                    "a\u{2028}b", "a\u{2029}b", longest + "a"] {
        #expect(MobileTerminal.input(invalid) == nil)
    }
}

@Test func mobileRejectsBusyApprovalShellAndDrafts() {
    for state in [AgentActivity.working, .waiting, .offline, .failed] {
        #expect(!MobileTerminal.ready(["›"], kind: .codex, activity: state))
    }
    #expect(!MobileTerminal.ready(["›"], kind: .zsh, activity: .idle))
    for rows in [[], ["unrecognized"], ["›", "› draft"], ["›", "  second line", "? for shortcuts"],
                 ["Working (esc to interrupt)", "›"], ["›", "Enter to confirm"],
                 ["Would you like to run this?", "› 1. Yes, proceed (y)", "Enter to confirm or esc to cancel"]] {
        #expect(!MobileTerminal.ready(rows, kind: .codex, activity: .idle))
    }
    #expect(MobileTerminal.ready(["  ›  ", "", "  ? for shortcuts"], kind: .codex, activity: .reply))
    #expect(MobileTerminal.ready(["──────", "❯", "──────"], kind: .claude, activity: .idle))
    #expect(MobileTerminal.ready(["──────", " ", "──────", "/demo"], kind: .pi, activity: .idle))
    #expect(!MobileTerminal.ready(["──────", "x", "──────", "/demo"], kind: .pi, activity: .idle))
    #expect(MobileTerminal.ready(["┃", "┃  Build  Model", "tab agents"], kind: .opencode, activity: .idle))
    #expect(!MobileTerminal.ready(["┃  typed", "┃  Build  Model", "tab agents"], kind: .opencode, activity: .idle))
}

@Test func mobileBlocksLocalInputBeforeEchoAndDoubleSubmission() {
    let start = ContinuousClock.now
    let stale = MobileInput(now: start)
    #expect(stale.offer(true, now: start))
    #expect(!stale.consume(now: start.advanced(by: .seconds(6))))
    let gate = MobileInput(now: start)
    #expect(!gate.consume(now: start))
    #expect(gate.offer(true, now: start))
    #expect(gate.observe(Array("typing".utf8)[...], now: start))
    #expect(!gate.consume(now: start))
    #expect(!gate.offer(true, now: start.advanced(by: .seconds(2))))
    #expect(gate.observe([13], now: start.advanced(by: .seconds(2))))
    #expect(!gate.offer(true, now: start.advanced(by: .milliseconds(2100))))
    #expect(gate.offer(true, now: start.advanced(by: .seconds(4))))
    #expect(gate.consume(now: start.advanced(by: .seconds(4))))
    #expect(!gate.consume(now: start.advanced(by: .seconds(4))))
    gate.submitted(now: start.advanced(by: .seconds(4)))
    #expect(!gate.offer(true, now: start.advanced(by: .seconds(4))))
    #expect(!gate.observe([65], now: start.advanced(by: .seconds(20))))
}

#if ICHOR
import IchorMetal

@Test @MainActor func mobileIchorLiveRowsAreIndependentOfTheHiddenFlag() throws {
    let view = try #require(IchorView(columns: 30, rows: 3, history: 10))
    var replies = [Data]()
    view.sendInput = { replies.append($0) }
    view.isHidden = true
    #expect(view.feed(Data("old\r\n  京都  \r\n\r\n› ".utf8)))
    let frame = view.frame
    for hidden in [true, false] {
        view.isHidden = hidden
        #expect(view.liveRows.map(MobileTerminal.line) == ["  京都", "", "›"])
        #expect(view.historyOffset == 0)
        #expect(view.frame == frame)
        #expect(replies.isEmpty)
    }
}
#endif

@Test func mobileUsesOneExistingInputFrameAndDetectsDisconnect() throws {
    var ends = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
    let channel = SessionChannel(FileHandle(fileDescriptor: ends[0], closeOnDealloc: true))
    channel.start(feed: TerminalFeedSender(), redraw: {}, pid: { _ in }, ended: { _ in })
    defer { channel.detach(); close(ends[1]) }
    try #require(channel.mobileReady)
    let input = try #require(MobileTerminal.input("你好"))
    channel.send(input[...])
    var fd = pollfd(fd: ends[1], events: Int16(POLLIN), revents: 0)
    try #require(poll(&fd, 1, 1000) == 1)
    var received = [UInt8](repeating: 0, count: 64)
    let count = recv(ends[1], &received, 64, MSG_DONTWAIT)
    #expect(Array(received.prefix(max(0, count))) == [0x49, 0, 7] + Array("你好\r".utf8))
    try #require(shutdown(ends[1], SHUT_RDWR) == 0)
    #expect(!channel.mobileReady)
}
