#if ICHOR
import Foundation
import Testing
@testable import Desktop

@Test @MainActor func ichorMailboxDefersOnlyHiddenBursts() async {
    var foreground = [Data](), background = [Data]()
    let visible = IchorMailbox { foreground.append($0) }
    let hidden = IchorMailbox(isHidden: { true }) { background.append($0) }
    let bytes = Data("京都\u{1b}[0m".utf8)
    visible.submit(bytes)
    hidden.submit(bytes.prefix(2))
    await withCheckedContinuation { done in
        // Queued behind both initial wakes but before the one-shot deadline.
        DispatchQueue.main.async {
            #expect(foreground == [bytes])
            #expect(background.isEmpty)
            hidden.submit(bytes.dropFirst(2))
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) {
                #expect(background == [bytes])
                done.resume()
            }
        }
    }
}

@Test @MainActor func ichorMailboxRevealFlushAndDetach() async {
    var packets = [Data]()
    let mailbox = IchorMailbox(isHidden: { true }) { packets.append($0) }
    mailbox.submit(Data([1]))
    await withCheckedContinuation { done in
        DispatchQueue.main.async {
            #expect(packets.isEmpty)
            mailbox.flushDeferred()
            #expect(packets == [Data([1])])
            mailbox.submit(Data([2]))
            mailbox.drain()
            mailbox.cancel()
            mailbox.submit(Data([3]))
            mailbox.drain()
            #expect(packets == [Data([1]), Data([2])])
            done.resume()
        }
    }
}

@Test @MainActor func ichorMailboxDrainBeforeFirstInputAndAfterSplitQuery() async {
    var output = Data()
    var completeQueries = 0
    let query = Data("\u{1b}[6n".utf8)
    let mailbox = IchorMailbox(isHidden: { true }) { packet in
        output.append(packet)
        if output.suffix(query.count) == query { completeQueries += 1 }
    }

    // Input may arrive before the first scheduled wake, when there is no
    // deferred work item yet. The terminal must see its new mode first.
    let mode = Data("\u{1b}[?2004h".utf8)
    mailbox.submit(mode)
    mailbox.drain()
    #expect(output == mode)

    // A later query may straddle the wake. Drain the entire prefix in order,
    // then make sure neither the earlier wake nor the old deadline replays it.
    mailbox.submit(query.prefix(2))
    await withCheckedContinuation { done in
        DispatchQueue.main.async {
            mailbox.submit(query.dropFirst(2))
            mailbox.drain()
            #expect(output == mode + query)
            #expect(completeQueries == 1)
            mailbox.submit(Data([33]))
            done.resume()
        }
    }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(output == mode + query + Data([33]))
    #expect(completeQueries == 1)
}

@Test @MainActor func ichorMailboxSamplesFinalHiddenPromptAfterParsing() async {
    var frame = ""
    var samples = [AgentActivity]()
    let mailbox = IchorMailbox(isHidden: { true }) { frame = String(decoding: $0, as: UTF8.self) }
    let prompt = Data("Enter to submit, esc to cancel".utf8)
    mailbox.submit(prompt)
    await withCheckedContinuation { done in
        DispatchQueue.main.async {
            // The redraw gate fires before the hidden deadline. No more output follows.
            mailbox.sampleActivity { samples.append(AgentActivity.footer([frame], kind: .codex)) }
            #expect(frame.isEmpty)
            #expect(samples.isEmpty)
            done.resume()
        }
    }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(samples == [.waiting])
}

@Test @MainActor func ichorReplySupersedesOnlyEarlierHiddenReads() async {
    var parsed = Data()
    var reads = [String]()
    let gate = RedrawGate()
    let mailbox = IchorMailbox(isHidden: { true }) { parsed.append($0) }
    mailbox.submit(Data([65]))
    gate.sample(mailbox) { reads.append("before drain") }
    gate.answerArrived()
    mailbox.drain()
    mailbox.submit(Data([66]))
    gate.sample(mailbox) { reads.append("before callback") }
    mailbox.drain()
    gate.answerArrived()
    mailbox.submit(Data([67]))
    gate.sample(mailbox) { reads.append("new output") }
    mailbox.drain()
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(parsed == Data("ABC".utf8))
    #expect(reads == ["new output"])
}

@Test @MainActor func ichorMailboxCoalescesActivityBeforeFirstWake() async {
    var bytes = Data()
    var samples = [Data]()
    let mailbox = IchorMailbox(isHidden: { true }) { bytes.append($0) }
    let query = Data("\u{1b}[6n".utf8)
    mailbox.submit(query.prefix(2))
    mailbox.sampleActivity { samples.append(bytes) }
    mailbox.submit(query.dropFirst(2))
    mailbox.sampleActivity { samples.append(bytes) }
    #expect(bytes.isEmpty && samples.isEmpty)
    mailbox.drain()
    #expect(bytes == query)
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    #expect(samples == [query])
    mailbox.sampleActivity { samples.append(bytes) }
    #expect(samples == [query, query])
}

@Test @MainActor func ichorMailboxBoundsBulkFeedsWithoutLosingBytes() async {
    var output = Data()
    let mailbox = IchorMailbox(isHidden: { true }) { packet in
        #expect(packet.count <= 65_536)
        output.append(packet)
    }
    let input = Data(repeating: 65, count: 65_535) + Data("👩🏽‍💻\u{1b}[31m".utf8)
        + Data(repeating: 66, count: 1_048_576)
    await Task.detached { mailbox.submit(input) }.value
    mailbox.drain()
    #expect(output == input)
}
#endif
