import Darwin
import Foundation

// The app opens the listener and connects its first controller before launching
// the holder. Passing the listener as fd 0 avoids discovery polling at startup.
struct SessionSocket {
    enum Issue: LocalizedError {
        case unavailable, permission, protocolError
        var errorDescription: String? {
            switch self {
            case .unavailable: return L("Проверь установку \(productName). Движок сессий недоступен.", "Check the \(productName) installation. The session engine is unavailable.")
            case .permission: return L("Нет доступа к локальной сессии.", "Can't access the local session.")
            case .protocolError: return L("Не удалось подключиться к сессии.", "Couldn't connect to the session.")
            }
        }
    }
    private static var directory: String { "/tmp/art.nekyia.desktop-\(geteuid())" }
    let id: UUID
    private var path: String { Self.directory + "/v1-\(id.uuidString)" }

    private static func check(_ result: Int32) throws {
        if result == -1 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private func status() throws -> Bool {
        var s = stat()
        guard lstat(path, &s) == 0 else {
            if errno == ENOENT { return false }
            throw Issue.permission
        }
        guard s.st_uid == geteuid(), s.st_mode & S_IFMT == S_IFSOCK, s.st_mode & 0o077 == 0 else {
            throw Issue.permission
        }
        return true
    }

    var exists: Bool { (try? status()) == true }

    private func protected<T>(_ body: () throws -> T) throws -> T {
        let root = Self.directory
        if mkdir(root, 0o700) != 0 && errno != EEXIST { throw Issue.permission }
        var s = stat()
        guard lstat(root,&s) == 0, s.st_uid == geteuid(), s.st_mode & S_IFMT == S_IFDIR,
              s.st_mode & 0o777 == 0o700 else { throw Issue.permission }
        let lock = open(root + "/.bind", O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_CREAT, 0o600)
        try Self.check(lock)
        defer { close(lock) }
        try Self.check(flock(lock,LOCK_EX | LOCK_NB))
        return try body()
    }

    private func socket(bind: Bool) throws -> FileHandle {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = path.utf8CString
        try withUnsafeMutableBytes(of: &addr.sun_path) { target in
            guard bytes.count <= target.count else { throw Issue.unavailable }
            bytes.withUnsafeBytes { target.copyMemory(from: $0) }
        }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try Self.check(fd)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try Self.check(fcntl(fd, F_SETFD, FD_CLOEXEC))
        var one: Int32 = 1
        try Self.check(setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        try Self.check(setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))))
        let length = socklen_t(addr.sun_len)
        try withUnsafePointer(to: &addr) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try Self.check(bind ? Darwin.bind(fd, $0, length) : Darwin.connect(fd, $0, length))
            }
        }
        if !bind {
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { throw Issue.permission }
        }
        return handle
    }

    private func existing() throws -> FileHandle? {
        guard try status() else { return nil }
        do { return try socket(bind: false) }
        catch let error as POSIXError where error.code == .ECONNREFUSED || error.code == .ENOENT {
            // An unclean shutdown can leave an orphan socket. Other errors,
            // including permissions and busy listeners, never trigger a spawn.
            if try status() { try Self.check(unlink(path)) }
            return nil
        }
    }

    func stop() throws {
        try protected {
            if let stream = try existing() {
                try stream.write(contentsOf: Data([0x58]))
            }
        }
    }

    // Workers already have a listener by the time they are announced.
    // Attaching needs no bind lock, even when 20 panes appear together.
    func attach(size: TerminalSize) throws -> FileHandle {
        guard try status() else { throw Issue.unavailable }
        let stream = try socket(bind:false)
        try stream.write(contentsOf:Data([0x41] + size.bytes))
        return stream
    }

    func openChannel(size: TerminalSize, launch: () throws -> Process) throws -> (FileHandle, Bool) {
        try protected {
            let attach = Data([0x41] + size.bytes)
            if let stream = try existing() {
                try stream.write(contentsOf: attach)
                return (stream, true)
            }

            let task = try launch()
            guard let executable = Bundle.main.executableURL?.deletingLastPathComponent()
                .appendingPathComponent("nekyia-session"), FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw Issue.unavailable
            }
            task.executableURL = executable
            let server = try socket(bind: true)
            do {
                try Self.check(chmod(path, 0o600))
                try Self.check(listen(server.fileDescriptor, 4))
                let stream = try socket(bind: false)
                try stream.write(contentsOf: attach)
                task.standardInput = server
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                try task.run()
                try? server.close()
                return (stream, false)
            } catch {
                unlink(path)
                throw error
            }
        }
    }
}

struct TerminalSize: Equatable {
    let rows, columns, width, height: Int

    var bytes: [UInt8] {
        [min(max(rows, 1), 512), min(max(columns, 1), 1024), width, height].flatMap {
            let n = UInt16(clamping: $0)
            return [UInt8(n >> 8), UInt8(truncatingIfNeeded: n)]
        }
    }
}
