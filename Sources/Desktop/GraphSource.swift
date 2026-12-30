import Darwin
import Foundation

struct GraphSource: Sendable {
    let code: String
    let history: [String]
    let truncated: Bool

    private static let sourceByteLimit = 64 * 1024
    private static let historyLimit = 6
    private static let historyOutputLimit = 32 * 1024
    private static let historyTimeout: TimeInterval = 2

    private static let sensitiveNames: Set<String> = [
        "auth.json", "aws_credentials", "credentials", "credentials.json",
        "id_dsa", "id_ecdsa", "id_ed25519", "id_rsa", "netrc",
        "private-key", "private.key", "private_key", "secrets.json",
        "secrets.toml", "secrets.yaml", "secrets.yml", "service-account.json"
    ]

    private static let sensitiveExtensions = [
        ".age", ".cer", ".crt", ".der", ".env", ".gpg", ".jks", ".key",
        ".kdbx", ".keystore", ".mobileprovision", ".p12", ".pem", ".pfx",
        ".secret", ".secrets"
    ]

    private static let binaryExtensions: Set<String> = [
        ".a", ".app", ".bin", ".bmp", ".bz2", ".class", ".dmg", ".dylib", ".exe",
        ".framework", ".gif", ".gz", ".heic", ".ico", ".jar", ".jpeg", ".jpg",
        ".mov", ".mp3", ".mp4", ".o", ".otf", ".pdf", ".png", ".rar", ".so",
        ".sqlite", ".sqlite3", ".tar", ".tiff", ".ttf", ".wasm", ".webp", ".woff",
        ".woff2", ".xz", ".zip", ".7z"
    ]

    static func read(root: URL, path: String) throws -> GraphSource {
        guard root.isFileURL else { throw PrismFileError.unavailableRoot }
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let (data, truncated) = try readBytes(resolvedRoot: resolvedRoot, path: path, limit: sourceByteLimit)
        let code = try decodeBounded(data, truncated: truncated)
        let history = readHistory(root: resolvedRoot, path: path)
        return GraphSource(code: code, history: history, truncated: truncated)
    }

    // The index and the inspector enforce the same bounded, no-follow path walk.
    static func readBytes(resolvedRoot: URL, path: String, limit: Int) throws -> (Data, Bool) {
        let components = try PrismFilePath.validate(path)
        guard let name = components.last, !isProtected(components) else {
            throw PrismFileError.accessDenied
        }

        let ext = (name as NSString).pathExtension.lowercased()
        guard !binaryExtensions.contains("." + ext) else { throw PrismFileError.binaryFile }

        var rootInfo = stat()
        guard lstat(resolvedRoot.path, &rootInfo) == 0,
              (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw PrismFileError.unavailableRoot
        }
        let rootFD = open(resolvedRoot.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW, 0)
        guard rootFD >= 0 else { throw PrismFileError.unavailableRoot }
        defer { close(rootFD) }

        let directoryFD = try openDirectory(rootFD, components: components.dropLast())
        defer { close(directoryFD) }
        let fileFD = try openFile(directoryFD, name: name)
        defer { close(fileFD) }

        return try readBounded(fileFD, limit: limit)
    }

    private static func openDirectory(_ rootFD: Int32, components: ArraySlice<String>) throws -> Int32 {
        var current = openAt(rootFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0)
        guard current >= 0 else { throw mapErrno(errno) }

        for component in components {
            var info = stat()
            let status = component.withCString {
                fstatat(current, $0, &info, AT_SYMLINK_NOFOLLOW)
            }
            guard status == 0 else {
                let code = errno
                close(current)
                throw mapErrno(code)
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK {
                close(current)
                throw PrismFileError.symbolicLink
            }
            if kind != S_IFDIR {
                close(current)
                throw PrismFileError.notDirectory
            }
            let next = openAt(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, 0)
            let code = errno
            close(current)
            guard next >= 0 else { throw mapErrno(code) }
            current = next
        }
        return current
    }

    private static func openFile(_ directoryFD: Int32, name: String) throws -> Int32 {
        let fd = openAt(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0)
        guard fd >= 0 else {
            let code = errno
            if code == ELOOP { throw PrismFileError.symbolicLink }
            throw mapErrno(code)
        }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let code = errno
            close(fd)
            throw mapErrno(code)
        }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG else {
            close(fd)
            throw kind == S_IFLNK ? PrismFileError.symbolicLink : PrismFileError.notRegularFile
        }
        return fd
    }

    private static func openAt(_ directory: Int32, _ name: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
        name.withCString { openat(directory, $0, flags, mode) }
    }

    private static func readBounded(_ fd: Int32, limit: Int) throws -> (Data, Bool) {
        var data = Data()
        data.reserveCapacity(min(limit, 16 * 1024))
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)

        while data.count < limit {
            let wanted = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(fd, bytes.baseAddress, wanted)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw mapErrno(errno)
            }
            if count == 0 { return (data, false) }
            data.append(contentsOf: buffer[0..<count])
        }

        var extra: UInt8 = 0
        while true {
            let count = Darwin.read(fd, &extra, 1)
            if count < 0 {
                if errno == EINTR { continue }
                throw mapErrno(errno)
            }
            return (data, count > 0)
        }
    }

    private static func decodeBounded(_ data: Data, truncated: Bool) throws -> String {
        if !truncated {
            return try PrismTextCodec.decode(data).text
        }
        for suffix in 0...min(3, data.count) {
            let candidate = Data(data.dropLast(suffix))
            if let decoded = try? PrismTextCodec.decode(candidate) {
                return decoded.text
            }
        }
        return try PrismTextCodec.decode(data).text
    }

    private static func readHistory(root: URL, path: String) -> [String] {
        guard let runner = PrismGitRunner.defaultRunner() else { return [] }
        var arguments = PrismGitRunner.baseArguments(filterDrivers: [])
        arguments += [
            "-c", "core.hooksPath=/dev/null",
            "-c", "protocol.allow=never",
            "-c", "protocol.file.allow=never",
            "--literal-pathspecs", "log", "-z",
            "--max-count=\(historyLimit)",
            "--no-color", "--no-show-signature", "--no-notes",
            "--format=%h%x1f%D%x1f%cr%x1f%s",
            "--follow", "--", path
        ]
        guard let result = try? runner.run(arguments, at: root, timeout: historyTimeout,
                                           outputLimit: historyOutputLimit,
                                           stderrLimit: 8 * 1024),
              !result.timedOut, result.status == 0 else {
            return []
        }
        return parseHistory(result.stdout)
    }

    private static func parseHistory(_ data: Data) -> [String] {
        var history: [String] = []
        for record in data.split(separator: 0) {
            let fields = record.split(separator: 0x1F, omittingEmptySubsequences: false)
            guard fields.count >= 4 else { continue }
            let hash = cleanField(fields[0])
            let refs = cleanField(fields[1])
            let time = cleanField(fields[2])
            let subject = cleanField(fields[3])
            guard !hash.isEmpty, !subject.isEmpty else { continue }
            var parts = [hash]
            if !refs.isEmpty { parts.append(refs) }
            if !time.isEmpty { parts.append(time) }
            parts.append(subject)
            history.append(parts.joined(separator: " · "))
            if history.count == historyLimit { break }
        }
        return history
    }

    private static func cleanField(_ bytes: Data.SubSequence) -> String {
        let raw = String(decoding: bytes, as: UTF8.self)
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(collapsed.prefix(240))
    }

    private static func isProtected(_ components: [String]) -> Bool {
        if components.contains(where: { $0.hasPrefix(".") }) { return true }
        guard let last = components.last?.lowercased() else { return true }
        if sensitiveNames.contains(last) { return true }
        if sensitiveExtensions.contains(where: { last.hasSuffix($0) }) { return true }
        return false
    }

    private static func mapErrno(_ code: Int32) -> PrismFileError {
        switch code {
        case ENOENT: return .notFound
        case ELOOP: return .symbolicLink
        case EACCES, EPERM: return .accessDenied
        case ENOTDIR: return .notDirectory
        default: return .io(code: code)
        }
    }
}