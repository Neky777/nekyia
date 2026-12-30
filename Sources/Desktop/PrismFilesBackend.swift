import Foundation
import CryptoKit
import Darwin

// MARK: - Shared backend contract

enum PrismFileLimits {
    static let maxFileBytes = 2 * 1024 * 1024
    static let maxPathBytes = 2048
    static let maxComponentBytes = 255
    static let maxEntriesPerDirectory = 500
    static let maxSearchResults = 200
    static let maxSearchScanned = 20_000
    static let maxSearchDepth = 12
    static let maxHighlightCharacters = 300_000
    static let ignoredDirectories: Set<String> = [
        ".git", ".hg", ".svn", ".build", ".swiftpm", "DerivedData", "node_modules", ".next",
        ".nuxt", ".venv", "venv", "__pycache__", "target", ".idea", ".cache"
    ]
}

enum PrismFileError: LocalizedError, Equatable, Sendable {
    case remoteUnsupported, stationOffline, stationChanged, stationUnconfirmed
    case unavailableRoot
    case invalidPath
    case symbolicLink
    case notDirectory
    case notRegularFile
    case notFound
    case tooLarge(limit: Int)
    case binaryFile
    case invalidUTF8
    case conflict
    case accessDenied
    case io(code: Int32)
    case notLoaded

    var errorDescription: String? {
        switch self {
        case .remoteUnsupported:
            return L("Для удалённых файлов нужна привязка Server AI.", "Remote files require a paired Server AI project.")
        case .stationOffline:
            return L("Файлы Server AI недоступны. Проверь подключение и модуль станции.", "Server AI files unavailable. Check the connection and the station module.")
        case .stationChanged:
            return L("Привязка Server AI изменилась. Открой проект на станции заново.", "Server AI assignment changed. Reopen the station project.")
        case .stationUnconfirmed:
            return L("Server AI не подтвердил сохранение. Черновик остался в редакторе.", "Server AI did not confirm the save. Your draft remains in the editor.")
        case .unavailableRoot:
            return L("Папка проекта недоступна.", "Project folder is unavailable.")
        case .invalidPath:
            return L("Недопустимый путь к файлу.", "Invalid file path.")
        case .symbolicLink:
            return L("Символические ссылки запрещены.", "Symbolic links are not allowed.")
        case .notDirectory:
            return L("Это не папка.", "This is not a folder.")
        case .notRegularFile:
            return L("Это не обычный файл.", "This is not a regular file.")
        case .notFound:
            return L("Файл или папка не найдены.", "File or folder not found.")
        case .tooLarge(let limit):
            let kb = max(1, limit / 1024)
            return L("Файл больше допустимого размера (\(kb) КБ).", "File exceeds the size limit (\(kb) KB).")
        case .binaryFile:
            return L("Двоичный файл нельзя открыть в текстовом редакторе.", "Binary files can't be opened in the text editor.")
        case .invalidUTF8:
            return L("Файл не в кодировке UTF-8.", "File is not UTF-8 encoded.")
        case .conflict:
            return L("Файл изменён на диске.", "File changed on disk.")
        case .accessDenied:
            return L("Нет доступа к файлу или папке.", "No access to the file or folder.")
        case .io(let code):
            return L("Ошибка ввода-вывода (\(code)).", "I/O error (\(code)).")
        case .notLoaded:
            return L("Файл ещё не загружен.", "File is not loaded yet.")
        }
    }
}

struct PrismFileRevision: Equatable, Hashable, Sendable {
    let digest: String
    let byteCount: Int

    var shortDigest: String { String(digest.prefix(12)) }
}

struct PrismFileEntry: Decodable, Equatable, Hashable, Sendable {
    let path: String
    let name: String
    let isDirectory: Bool
    let size: Int64?
}

struct PrismFileListing: Equatable, Sendable {
    let entries: [PrismFileEntry]
    let truncated: Bool

    init(entries: [PrismFileEntry] = [], truncated: Bool = false) {
        self.entries = entries
        self.truncated = truncated
    }
}

struct PrismFileSearchListing: Equatable, Sendable {
    let results: [PrismFileEntry]
    let truncated: Bool

    init(results: [PrismFileEntry] = [], truncated: Bool = false) {
        self.results = results
        self.truncated = truncated
    }
}

struct PrismLoadedDocument: Equatable, Sendable {
    let text: String
    let format: PrismTextFormat
    let revision: PrismFileRevision
}

/// Shared filesystem operations for local and station projects.
protocol PrismFileBackend: Sendable {
    var rootPath: String { get }
    /// Empty path means the project root. Paths are always relative and slash separated.
    func list(_ path: String) throws -> PrismFileListing
    func read(_ path: String) throws -> PrismLoadedDocument
    func revision(_ path: String) throws -> PrismFileRevision
    /// Atomic write. With a non-nil `expected` the target must still have that
    /// revision; `nil` is an explicit user-confirmed overwrite.
    func write(_ path: String, text: String, format: PrismTextFormat, expected: PrismFileRevision?) throws -> PrismFileRevision
    func search(_ query: String, limit: Int) throws -> PrismFileSearchListing
}

enum PrismFileBackendFactory {
    /// Never resolve a station path on the Mac.
    static func make(for project: Project) -> Result<any PrismFileBackend, PrismFileError> {
        if let server = project.workspaceStation {return .success(server)}
        if project.remote != nil || project.station != nil {
            return .failure(.remoteUnsupported)
        }
        guard project.path.hasPrefix("/"), !project.path.isEmpty, project.url.isFileURL else {
            return .failure(.unavailableRoot)
        }
        do {
            return .success(try PrismLocalFileBackend(root: project.url))
        } catch let error as PrismFileError {
            return .failure(error)
        } catch {
            return .failure(.unavailableRoot)
        }
    }
}

// MARK: - Relative path rules

enum PrismFilePath {
    static func isSafeComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= PrismFileLimits.maxComponentBytes else {
            return false
        }
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar == "/" || scalar == "\\" { return false }
        }
        return true
    }

    static func validate(_ path: String) throws -> [String] {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/"), !path.contains("\\"),
              path.utf8.count <= PrismFileLimits.maxPathBytes else {
            throw PrismFileError.invalidPath
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { throw PrismFileError.invalidPath }
        for part in parts {
            guard part != ".", part != "..", isSafeComponent(part) else { throw PrismFileError.invalidPath }
        }
        return parts
    }

    static func componentsForDirectory(_ path: String) throws -> [String] {
        path.isEmpty ? [] : try validate(path)
    }

    static func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    static func parent(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        let parent = String(path[..<slash])
        return parent.isEmpty ? nil : parent
    }

    static func depth(_ path: String) -> Int {
        path.isEmpty ? 0 : path.split(separator: "/").count
    }
}

// MARK: - Local filesystem backend

/// Descriptor-relative backend. Every component is opened with `openat` and
/// `O_NOFOLLOW`, so symlinks inside the root can never redirect an operation
/// outside `project.url`.
final class PrismLocalFileBackend: PrismFileBackend, @unchecked Sendable {
    let rootPath: String

    init(root: URL) throws {
        guard root.isFileURL else { throw PrismFileError.unavailableRoot }
        let resolved = root.standardizedFileURL.resolvingSymlinksInPath()
        var info = stat()
        guard lstat(resolved.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw PrismFileError.unavailableRoot
        }
        let fd = open(resolved.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW, 0)
        guard fd >= 0 else { throw PrismFileError.unavailableRoot }
        close(fd)
        rootPath = resolved.path
    }

    // MARK: Listing

    func list(_ path: String) throws -> PrismFileListing {
        try readDirectory(path, sorted: true)
    }

    private func readDirectory(_ path: String, sorted: Bool) throws -> PrismFileListing {
        let components = try PrismFilePath.componentsForDirectory(path)
        let dirFD = try openDirectory(components)
        let scanFD = dup(dirFD)
        guard scanFD >= 0 else {
            let code = errno
            close(dirFD)
            throw Self.mapErrno(code)
        }
        guard let directory = fdopendir(scanFD) else {
            let code = errno
            close(scanFD)
            close(dirFD)
            throw Self.mapErrno(code)
        }
        defer {
            closedir(directory)
            close(dirFD)
        }

        var entries: [PrismFileEntry] = []
        var truncated = false
        while let pointer = readdir(directory) {
            guard let name = Self.directoryEntryName(pointer), PrismFilePath.isSafeComponent(name) else { continue }
            if name == "." || name == ".." || name == ".DS_Store" { continue }
            var info = stat()
            let status = name.withCString { fstatat(dirFD, $0, &info, AT_SYMLINK_NOFOLLOW) }
            guard status == 0 else { continue }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK { continue }
            let isDirectory = kind == S_IFDIR
            if !isDirectory && kind != S_IFREG { continue }
            if isDirectory && PrismFileLimits.ignoredDirectories.contains(name) { continue }
            if entries.count >= PrismFileLimits.maxEntriesPerDirectory {
                truncated = true
                break
            }
            entries.append(PrismFileEntry(path: PrismFilePath.join(path, name), name: name,
                                          isDirectory: isDirectory, size: isDirectory ? nil : Int64(info.st_size)))
        }
        if sorted { entries.sort(by: Self.sortEntries) }
        return PrismFileListing(entries: entries, truncated: truncated)
    }

    // MARK: Reading

    func read(_ path: String) throws -> PrismLoadedDocument {
        let opened = try openFileForReading(path)
        defer {
            close(opened.fd)
            close(opened.dirFD)
        }
        let data = try Self.readAll(fd: opened.fd, limit: PrismFileLimits.maxFileBytes)
        let decoded = try PrismTextCodec.decode(data)
        return PrismLoadedDocument(text: decoded.text, format: decoded.format,
                                   revision: PrismFileRevision(digest: Self.sha256(data), byteCount: data.count))
    }

    func revision(_ path: String) throws -> PrismFileRevision {
        let opened = try openFileForReading(path)
        defer {
            close(opened.fd)
            close(opened.dirFD)
        }
        return try Self.hash(fd: opened.fd, limit: PrismFileLimits.maxFileBytes)
    }

    // MARK: Atomic writing

    func write(_ path: String, text: String, format: PrismTextFormat, expected: PrismFileRevision?) throws -> PrismFileRevision {
        let components = try PrismFilePath.validate(path)
        guard let name = components.last else { throw PrismFileError.invalidPath }
        let data = try PrismTextCodec.encode(text, format: format, limit: PrismFileLimits.maxFileBytes)
        let dirFD = try openDirectory(Array(components.dropLast()))
        defer { close(dirFD) }

        // The target must already exist as a regular file. This also refuses
        // symlinks before any temporary file is created.
        let targetFD = Self.openAt(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0)
        guard targetFD >= 0 else {
            let code = errno
            if code == ELOOP { throw PrismFileError.symbolicLink }
            throw Self.mapErrno(code)
        }
        var targetInfo = stat()
        guard fstat(targetFD, &targetInfo) == 0 else {
            let code = errno
            close(targetFD)
            throw Self.mapErrno(code)
        }
        let targetKind = targetInfo.st_mode & S_IFMT
        if targetKind != S_IFREG {
            close(targetFD)
            throw targetKind == S_IFLNK ? PrismFileError.symbolicLink : PrismFileError.notRegularFile
        }

        if let expected {
            let current: PrismFileRevision
            do {
                current = try Self.hash(fd: targetFD, limit: PrismFileLimits.maxFileBytes)
            } catch let error as PrismFileError {
                close(targetFD)
                if case .tooLarge = error { throw PrismFileError.conflict }
                throw error
            } catch {
                close(targetFD)
                throw PrismFileError.io(code: EIO)
            }
            close(targetFD)
            guard current == expected else { throw PrismFileError.conflict }
        } else {
            close(targetFD)
        }

        let tempName = ".prism-\(UUID().uuidString.lowercased()).tmp"
        let tempFD = Self.openAt(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard tempFD >= 0 else { throw Self.mapErrno(errno) }
        var openTemp: Int32? = tempFD
        var tempExists = true
        defer {
            if let fd = openTemp { close(fd) }
            if tempExists { _ = tempName.withCString { unlinkat(dirFD, $0, 0) } }
        }

        do {
            try Self.writeAll(fd: tempFD, data: data)
            let mode = targetInfo.st_mode & 0o777
            if fchmod(tempFD, mode == 0 ? 0o644 : mode) != 0 { throw Self.mapErrno(errno) }
            if fsync(tempFD) != 0 { throw Self.mapErrno(errno) }
            close(tempFD)
            openTemp = nil
        } catch {
            throw error
        }

        // Re-check the revision immediately before the atomic rename so an
        // agent that wrote the file meanwhile is never silently overwritten.
        if let expected {
            let checkFD = Self.openAt(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0)
            guard checkFD >= 0 else {
                let code = errno
                if code == ELOOP { throw PrismFileError.symbolicLink }
                if code == ENOENT { throw PrismFileError.conflict }
                throw Self.mapErrno(code)
            }
            defer { close(checkFD) }
            var checkInfo = stat()
            guard fstat(checkFD, &checkInfo) == 0 else { throw Self.mapErrno(errno) }
            let checkKind = checkInfo.st_mode & S_IFMT
            if checkKind != S_IFREG {
                throw checkKind == S_IFLNK ? PrismFileError.symbolicLink : PrismFileError.notRegularFile
            }
            let again: PrismFileRevision
            do {
                again = try Self.hash(fd: checkFD, limit: PrismFileLimits.maxFileBytes)
            } catch let error as PrismFileError {
                if case .tooLarge = error { throw PrismFileError.conflict }
                throw error
            }
            guard again == expected else { throw PrismFileError.conflict }
        }

        // A symlink or directory swapped in for the target must never be replaced.
        var currentInfo = stat()
        let currentStatus = name.withCString { fstatat(dirFD, $0, &currentInfo, AT_SYMLINK_NOFOLLOW) }
        if currentStatus == 0 {
            let kind = currentInfo.st_mode & S_IFMT
            if kind == S_IFLNK { throw PrismFileError.symbolicLink }
            if kind != S_IFREG { throw PrismFileError.notRegularFile }
        } else if errno != ENOENT || expected != nil {
            throw Self.mapErrno(errno)
        }

        let renamed = tempName.withCString { from in name.withCString { to in renameat(dirFD, from, dirFD, to) } }
        guard renamed == 0 else { throw Self.mapErrno(errno) }
        tempExists = false
        _ = fsync(dirFD)
        return PrismFileRevision(digest: Self.sha256(data), byteCount: data.count)
    }

    // MARK: Search

    func search(_ query: String, limit: Int) throws -> PrismFileSearchListing {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return PrismFileSearchListing() }
        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return PrismFileSearchListing() }
        let cap = max(1, min(limit, PrismFileLimits.maxSearchResults))

        func isCandidate(_ entry: PrismFileEntry) -> Bool {
            if entry.isDirectory { return true }
            let lower = entry.path.lowercased()
            return tokens.allSatisfy { lower.contains($0) }
        }

        var results: [PrismFileEntry] = []
        var scanned = 0
        var truncated = false
        var stack: [(path: String, depth: Int)] = [("", 0)]
        var stop = false

        while let item = stack.popLast(), !stop {
            let listing: PrismFileListing
            if item.path.isEmpty {
                listing = try readDirectory("", sorted: false)
            } else {
                listing = (try? readDirectory(item.path, sorted: false)) ?? PrismFileListing()
            }
            if listing.truncated { truncated = true }
            let remaining = PrismFileLimits.maxSearchScanned - scanned
            let candidates: [PrismFileEntry]
            if listing.entries.count > remaining {
                // The scan limit applies to the original sorted prefix, including nonmatches.
                candidates = listing.entries.sorted(by: Self.sortEntries).prefix(remaining).filter(isCandidate)
                truncated = true
                stop = true
            } else {
                scanned += listing.entries.count
                candidates = listing.entries.filter(isCandidate).sorted(by: Self.sortEntries)
            }
            var childDirectories: [(path: String, depth: Int)] = []
            for entry in candidates {
                if entry.isDirectory {
                    if item.depth < PrismFileLimits.maxSearchDepth {
                        childDirectories.append((entry.path, item.depth + 1))
                    } else {
                        truncated = true
                    }
                    continue
                }
                if results.count >= cap {
                    truncated = true
                    stop = true
                    break
                }
                results.append(entry)
            }
            for directory in childDirectories.reversed() { stack.append(directory) }
        }

        results.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return PrismFileSearchListing(results: results, truncated: truncated)
    }

    // MARK: Descriptor helpers

    private func openDirectory(_ components: [String]) throws -> Int32 {
        var fd = open(rootPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW, 0)
        guard fd >= 0 else { throw Self.mapErrno(errno) }
        for component in components {
            var info = stat()
            let status = component.withCString { fstatat(fd, $0, &info, AT_SYMLINK_NOFOLLOW) }
            if status != 0 {
                let code = errno
                close(fd)
                throw Self.mapErrno(code)
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK {
                close(fd)
                throw PrismFileError.symbolicLink
            }
            if kind != S_IFDIR {
                close(fd)
                throw PrismFileError.notDirectory
            }
            let next = Self.openAt(fd, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW, 0)
            let code = errno
            close(fd)
            guard next >= 0 else { throw Self.mapErrno(code) }
            fd = next
        }
        return fd
    }

    private func openFileForReading(_ path: String) throws -> (dirFD: Int32, fd: Int32, name: String) {
        let components = try PrismFilePath.validate(path)
        guard let name = components.last else { throw PrismFileError.invalidPath }
        let dirFD = try openDirectory(Array(components.dropLast()))
        let fd = Self.openAt(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0)
        guard fd >= 0 else {
            let code = errno
            close(dirFD)
            if code == ELOOP { throw PrismFileError.symbolicLink }
            throw Self.mapErrno(code)
        }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let code = errno
            close(fd)
            close(dirFD)
            throw Self.mapErrno(code)
        }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG else {
            close(fd)
            close(dirFD)
            throw kind == S_IFLNK ? PrismFileError.symbolicLink : PrismFileError.notRegularFile
        }
        return (dirFD, fd, name)
    }

    private static func openAt(_ directory: Int32, _ name: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
        name.withCString { openat(directory, $0, flags, mode) }
    }

    private static func directoryEntryName(_ pointer: UnsafeMutablePointer<dirent>) -> String? {
        var raw = pointer.pointee.d_name
        return withUnsafeBytes(of: &raw) { buffer -> String? in
            guard let end = buffer.firstIndex(of: 0), end > buffer.startIndex else { return nil }
            let bytes = buffer[..<end]
            let name = String(decoding: bytes, as: UTF8.self)
            // Drop names that are not valid UTF-8 instead of guessing a replacement.
            guard name.utf8.elementsEqual(bytes) else { return nil }
            return name
        }
    }

    private static func readAll(fd: Int32, limit: Int) throws -> Data {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw mapErrno(errno) }
        if info.st_size > limit { throw PrismFileError.tooLarge(limit: limit) }
        var data = Data()
        data.reserveCapacity(min(max(0, Int(info.st_size)), 1 << 16))
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, 65536) }
            if count < 0 {
                if errno == EINTR { continue }
                throw mapErrno(errno)
            }
            if count == 0 { break }
            if data.count + count > limit { throw PrismFileError.tooLarge(limit: limit) }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw mapErrno(errno)
                }
                if count == 0 { throw PrismFileError.io(code: EIO) }
                written += count
            }
        }
    }

    private static func hash(fd: Int32, limit: Int) throws -> PrismFileRevision {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw mapErrno(errno) }
        if info.st_size > limit { throw PrismFileError.tooLarge(limit: limit) }
        var hasher = SHA256()
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, 65536) }
            if count < 0 {
                if errno == EINTR { continue }
                throw mapErrno(errno)
            }
            if count == 0 { break }
            total += count
            if total > limit { throw PrismFileError.tooLarge(limit: limit) }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
            }
        }
        return PrismFileRevision(digest: hex(hasher.finalize()), byteCount: total)
    }

    private static func sha256(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func sortEntries(_ lhs: PrismFileEntry, _ rhs: PrismFileEntry) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private static func mapErrno(_ code: Int32) -> PrismFileError {
        switch code {
        case ENOENT: return .notFound
        case EACCES, EPERM: return .accessDenied
        case ELOOP: return .symbolicLink
        case ENOTDIR: return .notDirectory
        case ENAMETOOLONG: return .invalidPath
        default: return .io(code: code)
        }
    }
}
