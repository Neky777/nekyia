import Foundation
import Testing
@testable import Desktop

@Test @MainActor func wakeRetriesOnlyUnresolvedClients() async {
    let recovery = WakeRecovery()
    let project = UUID()
    let terminal = WakeRecovery.Target.terminal(UUID())
    let reports = WakeRecovery.Target.reports(project)
    let worker = WakeRecovery.Target.worker(project: project, session: UUID())
    var attempts: [WakeRecovery.Target: Int] = [:]
    recovery.suspend([terminal, reports, worker])
    recovery.wake(delays: [.zero, .zero, .zero, .zero]) { target in
        attempts[target, default: 0] += 1
        return target == terminal || (target == reports && attempts[target] == 2)
    }
    await recovery.retry?.value
    #expect(attempts == [terminal: 1, reports: 2, worker: 4])
    #expect(recovery.pending.isEmpty)
    #expect(!recovery.sleeping)
}

@Test @MainActor func secondSleepKeepsOutstandingClientsAndCancelsOldRetries() async {
    let recovery = WakeRecovery()
    let first = WakeRecovery.Target.terminal(UUID())
    let next = WakeRecovery.Target.reports(UUID())
    var obsolete = 0
    recovery.suspend([first])
    recovery.wake(delays: [.seconds(10)]) { _ in obsolete += 1; return true }
    let old = recovery.retry
    recovery.suspend([next])
    #expect(recovery.sleeping)
    var seen = Set<WakeRecovery.Target>()
    recovery.wake(delays: [.zero]) { seen.insert($0); return true }
    recovery.wake(delays: [.zero]) { _ in obsolete += 1; return true }
    await old?.value
    await recovery.retry?.value
    #expect(seen == [first, next])
    #expect(obsolete == 0)
    recovery.suspend([])
    recovery.wake { _ in false }
    #expect(recovery.retry == nil)
}
