import Foundation

// Only a validated workspace may become a checkpoint. Never rotate unreadable
// bytes over a known good copy when switching between examples and folders.
struct WorkspaceJournal {
    let prefs: UserDefaults
    let key: String
    private var checkpoint: String { key + ".verified" }
    private func decode(_ bytes: Data?) -> Workspace? {
        guard let bytes, let value = try? JSONDecoder().decode(Workspace.self,from:bytes),
              value.valid else { return nil }
        return value
    }
    func restore() -> Workspace? {
        let bytes = prefs.data(forKey:key)
        if let value = decode(bytes) {
            if prefs.data(forKey:checkpoint) != bytes { prefs.set(bytes,forKey:checkpoint) }
            return value
        }
        if let bytes { prefs.set(bytes,forKey:key + ".unreadable." + UUID().uuidString) }
        guard let backup = prefs.data(forKey:checkpoint), let recovered = decode(backup) else { return nil }
        prefs.set(backup,forKey:key)
        return recovered
    }
    func save(_ workspace: Workspace) throws {
        guard workspace.valid else { throw CocoaError(.fileWriteUnknown) }
        let data = try JSONEncoder().encode(workspace)
        if prefs.data(forKey:key) != data { prefs.set(data,forKey:key) }
        if prefs.data(forKey:checkpoint) != data { prefs.set(data,forKey:checkpoint) }
    }
}
