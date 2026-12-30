import Foundation
import SQLite3

/// Exact, bounded metadata queries. Never return a partial result or pick
/// between two threads matching the same shortened terminal title.
enum CodexIndex {
    struct Unavailable: Error {}
    typealias Row = (first: String, second: String?)

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds, modifiedNanos, changedSeconds, changedNanos: Int

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_size > 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
            for suffix in ["-wal", "-shm", "-journal"] {
                guard lstat(path + suffix, &info) == -1, errno == ENOENT else { return nil }
            }
        }
    }

    static func lookup(_ env: [String:String], _ sql: String, _ values: [String]) throws -> Row? {
        guard let root = env["CODEX_SQLITE_HOME"] ?? env["CODEX_HOME"] ?? env["HOME"].map({ $0 + "/.codex" }),
              !root.isEmpty else { throw Unavailable() }
        let file = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("state_5.sqlite")
        func read(_ path: String, uri: Bool = false) -> (Int32, Row?) {
            var match: Row?
            var count = 0
            let status = HistoryStore.select(path, sql + " LIMIT 2", values, uri: uri) { stmt in
                count += 1
                guard count == 1, let value = sqlite3_column_text(stmt, 0) else { return }
                let second = sqlite3_column_count(stmt) > 1 ? sqlite3_column_text(stmt, 1) : nil
                match = (String(cString: value), second.map { String(cString: $0) })
            }
            return (status, count == 1 ? match : nil)
        }
        let (status, row) = read(file.path)
        if status == SQLITE_DONE { return row }

        // macOS SQLite may return CANTOPEN after the last writer checkpoints
        // and removes the WAL. Never create files in the CLI's directory.
        // Immutable reads ignore journals, so reject active or changing stores.
        guard status == SQLITE_CANTOPEN, let before = Stamp(file.path) else { throw Unavailable() }
        let (retry, result) = read(file.absoluteString + "?mode=ro&immutable=1", uri: true)
        guard retry == SQLITE_DONE, Stamp(file.path) == before else { throw Unavailable() }
        return result
    }
}
