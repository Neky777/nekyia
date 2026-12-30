import AppKit
import Darwin

extension HistoryStore {
    // NEKYIA 1 shortens long socket paths to fit sockaddr_un. Read only the
    // local records. An idle status alone never authorizes a second owner.
    var legacyHolders: URL {
        let directory = legacy.appendingPathComponent("holders")
        let bytes = directory.path.utf8
        if bytes.count + 46 < 100 { return directory }
        let hash = bytes.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return URL(fileURLWithPath: "/tmp/dirijor-holders/" + String(hash, radix: 16))
    }

    func abandonedLocalCodex(_ row: Record, link: HistoryLink, cwd: String) -> Bool {
        guard link.valid(.codex), row["id"] as? String == link.source,
              row["agentSessionID"] as? String == link.conversation,
              row["cwd"] as? String == cwd, let created = row["createdAt"] as? NSNumber,
              let status = row["status"] as? Record, status.count == 1, status["idle"] != nil else { return false }
        let lock = open(legacy.appendingPathComponent("daemon.lock").path,
                        O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        guard flock(lock, LOCK_SH | LOCK_NB) == 0 else { return false }
        let dir = legacy.appendingPathComponent("sessions").appendingPathComponent(link.source)
        let base = legacyHolders.appendingPathComponent(link.source)
        guard let metadata = Self.read(dir.appendingPathComponent("recovery.json"), limit: 64*1024),
              metadata["sessionId"] as? String == link.source,
              metadata["agentSessionID"] as? String == link.conversation, metadata["cwd"] as? String == cwd,
              metadata["createdAt"] as? NSNumber == created,
              let run = Self.read(dir.appendingPathComponent("completed-run.json"), limit: 64*1024),
              run["sessionId"] as? String == link.source, run["recordCreatedAt"] as? NSNumber == created,
              let identity = run["child"] as? NSDictionary, let pid = identity["pid"] as? Int32,
              let child = Self.read(base.appendingPathExtension("child"), limit: 64*1024),
              child["childPID"] as? Int32 == pid, child["childIdentity"] as? NSDictionary == identity,
              let offset = run["epochOffset"] as? NSNumber, child["epochOffset"] as? NSNumber == offset else { return false }
        let fd = open(base.appendingPathExtension("pid").path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        var bytes = [UInt8](repeating: 0, count: 20)
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size < bytes.count, Darwin.read(fd, &bytes, bytes.count) == info.st_size,
              let owner = Int32(String(decoding: bytes.prefix(Int(info.st_size)), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        // Even a reused PID or a permission error is grounds to stay blocked.
        return [owner, pid].allSatisfy { $0 > 1 && kill($0, 0) == -1 && errno == ESRCH }
    }
}

extension Workspace {
    // Exact, visible, previously imported local conversations from one project.
    // Resolve the entire selection before launching anything.
    func soloImports(_ keys: [String]) -> (project: UUID, ids: [UUID])? {
        let ids = keys.compactMap(UUID.init(uuidString:))
        guard !ids.isEmpty, ids.count == keys.count, ids.count == Set(ids).count,
              let project = owner(ids[0]), project.remote == nil, project.station == nil, project.team == nil,
              ids.allSatisfy({ id in
                  guard project.board.displayed.contains(id), let s = project.sessions.first(where: { $0.id == id }),
                        s.kind == .codex, let h = s.history, h.valid(.codex) else { return false }
                  return s.codexMarker == h.conversation
              }) else { return nil }
        return (project.id, ids)
    }
}

extension Host {
    func resumeImports(_ keys: [String]) {
        guard !testing, !examples, let selection = workspace.soloImports(keys) else { return }
        show(.project(selection.project), focus: selection.ids.first, animate: false)
        root.layoutSubtreeIfNeeded()
        for id in selection.ids {
            guard let pane = windows[id], !pane.started, window.attachedSheet == nil else { continue }
            pane.resumeImported()
        }
        if let id = selection.ids.first, let pane = windows[id], pane.started {
            _ = window.makeFirstResponder(pane.term)
        }
    }
}
