import Foundation

/// Only retry the clients interrupted by sleep. A second sleep can happen
/// while the network is still down, before a client has a socket again.
@MainActor
final class WakeRecovery {
    enum Target: Hashable {
        case terminal(UUID)
        case worker(project: UUID, session: UUID)
        case reports(UUID)
    }

    private(set) var sleeping = false
    private(set) var pending = Set<Target>()
    private(set) var retry: Task<Void, Never>?

    func suspend(_ targets: Set<Target>) {
        retry?.cancel()
        retry = nil
        sleeping = true
        pending.formUnion(targets)
    }

    /// Returning true retires the target, including a pane the user closed
    /// or left. An in-flight attachment can finish on its own.
    func wake(delays: [Duration] = [.seconds(2), .seconds(5), .seconds(12), .seconds(24), .seconds(30)],
              resolved: @escaping @MainActor (Target) -> Bool) {
        guard sleeping else { return }
        sleeping = false
        guard !pending.isEmpty else { return }
        retry = Task { @MainActor [weak self] in
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                for target in self.pending {
                    if resolved(target) { self.pending.remove(target) }
                }
                if self.pending.isEmpty { break }
            }
            self?.pending.removeAll()
            self?.retry = nil
        }
    }

    func stop() {
        retry?.cancel()
        retry = nil
        pending.removeAll()
    }
}
