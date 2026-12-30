import Darwin
import Foundation

struct ArtCard: Codable, Sendable, Equatable {
    let v: Int
    let id, title, kind, content: String
    let width, height: Int
    let created: Int64
    let parent: String?
}

enum ArtStoreError: Error, Equatable, Sendable, LocalizedError {
    case invalidRoot, rootNotDirectory, rootOwnerMismatch, rootNotPrivate, symlinkNotAllowed
    case invalidTitle, invalidDimensions, invalidKind, invalidContent, invalidParent, parentNotFound
    case limitExceeded, io(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidRoot: L("Папка работы с холстом недоступна.", "Art folder is unavailable.")
        case .rootNotDirectory: L("Корневой путь холста не является папкой.", "Art root is not a directory.")
        case .rootOwnerMismatch: L("Папка холста принадлежит другому пользователю.", "Art root belongs to another user.")
        case .rootNotPrivate: L("Папка холста должна быть доступна только владельцу (0700).", "Art root must be private (0700).")
        case .symlinkNotAllowed: L("Символические ссылки в хранилище холста запрещены.", "Symbolic links are not allowed in the art store.")
        case .invalidTitle: L("Название работы должно содержать от 1 до 100 символов.", "Art title must contain 1 to 100 characters.")
        case .invalidDimensions: L("Размеры работы должны быть от 160 до 2400.", "Art dimensions must be between 160 and 2400.")
        case .invalidKind: L("Неподдерживаемый тип работы.", "Unsupported art kind.")
        case .invalidContent: L("Содержимое работы некорректно или слишком велико.", "Art content is invalid or too large.")
        case .invalidParent: L("Некорректный идентификатор исходной версии.", "Art parent id is invalid.")
        case .parentNotFound: L("Исходная версия не найдена.", "Parent art was not found.")
        case .limitExceeded: L("Превышен лимит хранилища холста.", "Art store limit exceeded.")
        case .io(let code): L("Ошибка ввода-вывода хранилища холста (\(code)).", "Art store I/O failed (\(code)).")
        }
    }
}

fileprivate struct ArtFileStamp: Equatable, Sendable {
    let dev: UInt64
    let inode: UInt64
    let size: Int64
    let mtimeSeconds: Int64
    let mtimeNanoseconds: Int64
    let ctimeSeconds: Int64
    let ctimeNanoseconds: Int64

    init(_ info: stat) {
        dev = UInt64(truncatingIfNeeded: info.st_dev)
        inode = UInt64(truncatingIfNeeded: info.st_ino)
        size = Int64(truncatingIfNeeded: info.st_size)
        mtimeSeconds = Int64(truncatingIfNeeded: info.st_mtimespec.tv_sec)
        mtimeNanoseconds = Int64(truncatingIfNeeded: info.st_mtimespec.tv_nsec)
        ctimeSeconds = Int64(truncatingIfNeeded: info.st_ctimespec.tv_sec)
        ctimeNanoseconds = Int64(truncatingIfNeeded: info.st_ctimespec.tv_nsec)
    }
}

struct ArtStore: Sendable {
    let root: URL
    fileprivate let limits: Limits

    static let maxContentBytes = 5 * 1024 * 1024
    // JSON escaping can expand one content byte to six (for example \u0000).
    static let maxEncodedBytes = maxContentBytes * 6 + 16 * 1024
    static let maxAggregateBytes = 64 * 1024 * 1024
    static let maxCards = 4096
    static let maxEntries = 65_536

    struct Limits: Sendable {
        var maxEncodedBytes = ArtStore.maxEncodedBytes
        var maxAggregateBytes = ArtStore.maxAggregateBytes
        var maxCards = ArtStore.maxCards
        var maxEntries = ArtStore.maxEntries
        static let standard = Limits()
    }

    init(root: URL) {
        self.root = root
        limits = .standard
    }

    init(root: URL, limits: Limits) {
        self.root = root
        self.limits = limits
    }

    func prepare() throws {
        close(try Self.openValidatedRoot(root, prepare: true))
    }

    func cards() throws -> [ArtCard] {
        let rootFD = try Self.openValidatedRoot(root)
        defer { close(rootFD) }

        var cards = [ArtCard]()
        var aggregate = 0
        let decoder = JSONDecoder()
        try withDirectory(rootFD) { name in
            guard let id = Self.id(fromJSONName: name) else { return }
            guard let card = Self.readCard(id: id, rootFD: rootFD, decoder: decoder,
                                           limit: limits.maxEncodedBytes) else { return }
            guard cards.count < limits.maxCards else { throw ArtStoreError.limitExceeded }
            let cost = Self.memoryCost(card)
            guard cost <= limits.maxAggregateBytes - aggregate else { throw ArtStoreError.limitExceeded }
            aggregate += cost
            cards.append(card)
        }
        cards.sort {
            $0.created == $1.created ? $0.id < $1.id : $0.created < $1.created
        }
        return cards
    }

    func publish(title: String, kind: String, content: String, width: Int, height: Int,
                 parent: String? = nil) throws -> ArtCard {
        guard Self.validTitle(title) else { throw ArtStoreError.invalidTitle }
        guard Self.validDimensions(width, height) else { throw ArtStoreError.invalidDimensions }
        guard Self.knownKind(kind) else { throw ArtStoreError.invalidKind }
        guard Self.validContent(kind: kind, content: content) else { throw ArtStoreError.invalidContent }
        if let parent, !Self.validID(parent) { throw ArtStoreError.invalidParent }

        let rootFD = try Self.openValidatedRoot(root)
        defer { close(rootFD) }
        if let parent {
            let decoder = JSONDecoder()
            guard Self.readCard(id: parent, rootFD: rootFD, decoder: decoder,
                                limit: limits.maxEncodedBytes) != nil else {
                throw ArtStoreError.parentNotFound
            }
        }

        let created = Self.nowMilliseconds()
        for _ in 0..<4 {
            let card = ArtCard(v: 1, id: Self.randomID(), title: title, kind: kind, content: content,
                               width: width, height: height, created: created, parent: parent)
            let data = try JSONEncoder().encode(card)
            guard data.count <= limits.maxEncodedBytes else { throw ArtStoreError.limitExceeded }
            if try Self.writeExclusive(rootFD: rootFD, id: card.id, data: data) {
                return card
            }
        }
        throw ArtStoreError.io(EEXIST)
    }

    struct OverviewListing: Sendable {
        let entries: [OverviewData.Art]
        fileprivate let directory: ArtFileStamp
    }

    func overviewEntries() throws -> [OverviewData.Art] {
        try overviewListing().entries
    }

    // Only file metadata is needed to count unseen work. No HTML, images or scripts enter Overview.
    func overviewListing() throws -> OverviewListing {
        let fd = try Self.openValidatedRoot(root)
        defer {close(fd)}
        var directory = stat()
        guard fstat(fd, &directory) == 0 else { throw ArtStoreError.io(errno) }
        var entries = [OverviewData.Art]()
        try withDirectory(fd) { name in
            guard let key = Self.id(fromJSONName:name) else {return}
            var st = stat()
            guard fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW) == 0,
                  Self.safeEntry(st,limit:limits.maxEncodedBytes) else {return}
            let time = Double(st.st_mtimespec.tv_sec)+Double(st.st_mtimespec.tv_nsec)/1e9
            entries.append(.init(id:key,time:time))
        }
        entries.sort { ($0.time,$0.id) > ($1.time,$1.id) }
        if entries.count > limits.maxCards { entries.removeLast(entries.count - limits.maxCards) }
        return OverviewListing(entries: entries, directory: ArtFileStamp(directory))
    }

    func ids() throws -> Set<String> {
        let rootFD = try Self.openValidatedRoot(root)
        defer { close(rootFD) }
        var ids = Set<String>()
        try withDirectory(rootFD) { name in
            guard let id = Self.id(fromJSONName: name) else { return }
            var st = stat()
            guard fstatat(rootFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.safeEntry(st, limit: limits.maxEncodedBytes) else { return }
            ids.insert(id)
        }
        return ids
    }

    static func validID(_ id: String) -> Bool {
        let bytes = id.utf8
        guard bytes.count == 32 else { return false }
        for byte in bytes {
            switch byte {
            case 48...57, 97...102: continue
            default: return false
            }
        }
        return true
    }

    // MARK: - Root and directory access

    fileprivate static func normalizedPath(_ root: URL) -> String {
        var path = root.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        // macOS spells temporary paths using these two system aliases.
        // No link inside the application's store is a trusted alias.
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { return "/private" + path }
        return path
    }

    private static func createRoot(_ path: String, flags: Int32) throws -> Int32 {
        // Only the first visit needs the component walk. A missing parent
        // must not let mkdir or permission repair follow an exchanged link.
        var parent = open("/", flags)
        guard parent >= 0 else { throw openError(errno) }
        do {
            for part in path.split(separator: "/") {
                let name = String(part)
                var child = openat(parent, name, flags)
                if child < 0 && errno == ENOENT {
                    guard mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else { throw openError(errno) }
                    child = openat(parent, name, flags)
                }
                guard child >= 0 else { throw openError(errno) }
                close(parent)
                parent = child
            }
            return parent
        } catch {
            close(parent)
            throw error
        }
    }

    fileprivate static func openValidatedRoot(_ root: URL, prepare: Bool = false, watch: Bool = false) throws -> Int32 {
        guard root.isFileURL else { throw ArtStoreError.invalidRoot }
        let path = normalizedPath(root)
        guard path.hasPrefix("/"), path != "/", !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw ArtStoreError.invalidRoot }
        let flags = (watch ? O_EVTONLY : O_RDONLY) | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        var fd = open(path, flags)
        if fd < 0 && prepare && errno == ENOENT { fd = try createRoot(path, flags: flags) }
        guard fd >= 0 else { throw openError(errno) }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw ArtStoreError.io(errno) }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw ArtStoreError.rootNotDirectory }
            guard info.st_uid == geteuid() else { throw ArtStoreError.rootOwnerMismatch }
            if prepare && info.st_mode & 0o7777 != 0o700 {
                guard fchmod(fd, 0o700) == 0 else { throw ArtStoreError.io(errno) }
                guard fstat(fd, &info) == 0 else { throw ArtStoreError.io(errno) }
            }
            guard info.st_mode & 0o7777 == 0o700 else { throw ArtStoreError.rootNotPrivate }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private static func openError(_ code: Int32) -> ArtStoreError {
        switch code {
        case ENOENT: .invalidRoot
        case ELOOP: .symlinkNotAllowed
        case ENOTDIR: .rootNotDirectory
        default: .io(code)
        }
    }

    fileprivate func withDirectory(_ rootFD: Int32, _ body: (String) throws -> Void) throws {
        let copy = dup(rootFD)
        guard copy >= 0 else { throw ArtStoreError.io(errno) }
        guard let dir = fdopendir(copy) else {
            let code = errno
            close(copy)
            throw ArtStoreError.io(code)
        }
        defer { closedir(dir) }

        var seen = 0
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                let code = errno
                if code != 0 { throw ArtStoreError.io(code) }
                return
            }
            let name = Self.entryName(entry)
            if name == "." || name == ".." { continue }
            seen += 1
            guard seen <= limits.maxEntries else { throw ArtStoreError.limitExceeded }
            try body(name)
        }
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        var name = entry.pointee.d_name
        return withUnsafePointer(to: &name) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                String(cString: $0)
            }
        }
    }

    fileprivate static func id(fromJSONName name: String) -> String? {
        guard name.utf8.count == 37, name.hasSuffix(".json") else { return nil }
        let id = String(name.dropLast(5))
        return validID(id) ? id : nil
    }

    // MARK: - Card reading

    fileprivate static func safeEntry(_ info: stat, limit: Int) -> Bool {
        info.st_mode & S_IFMT == S_IFREG &&
            info.st_uid == geteuid() &&
            info.st_nlink == 1 &&
            info.st_size >= 0 &&
            info.st_size <= Int64(limit)
    }

    fileprivate static func readCard(id: String, rootFD: Int32, decoder: JSONDecoder, limit: Int) -> ArtCard? {
        readCardStamp(id: id, rootFD: rootFD, decoder: decoder, limit: limit)?.card
    }

    fileprivate static func readCardStamp(id: String, rootFD: Int32, decoder: JSONDecoder,
                                          limit: Int) -> (card: ArtCard, stamp: ArtFileStamp)? {
        autoreleasepool { () -> (card: ArtCard, stamp: ArtFileStamp)? in
            let name = id + ".json"
            let fd = openat(rootFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }

            var info = stat()
            guard fstat(fd, &info) == 0,
                  safeEntry(info, limit: limit),
                  let data = readBounded(fd, sizeHint: Int(info.st_size), limit: limit),
                  let card = try? decoder.decode(ArtCard.self, from: data),
                  validStoredCard(card, expectedID: id) else { return nil }
            return (card, ArtFileStamp(info))
        }
    }

    private static func readBounded(_ fd: Int32, sizeHint: Int, limit: Int) -> Data? {
        var data = Data()
        data.reserveCapacity(min(max(sizeHint, 0), limit))
        var buffer = [UInt8](repeating: 0, count: min(64 * 1024, limit + 1))
        guard !buffer.isEmpty else { return nil }
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                guard count <= limit - data.count else { return nil }
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    fileprivate static func memoryCost(_ card: ArtCard) -> Int {
        card.content.utf8.count + card.title.utf8.count + card.kind.utf8.count +
            card.id.utf8.count + (card.parent?.utf8.count ?? 0) + 256
    }

    // MARK: - Publishing

    private static func writeExclusive(rootFD: Int32, id: String, data: Data) throws -> Bool {
        let temporary = ".tmp-\(id)"
        let name = id + ".json"
        let fd = openat(rootFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArtStoreError.io(errno) }
        var open = true
        defer {
            if open { close(fd) }
            _ = unlinkat(rootFD, temporary, 0)
        }

        guard fchmod(fd, 0o600) == 0 else { throw ArtStoreError.io(errno) }
        try writeAll(fd, data)
        guard sync(fd) else { throw ArtStoreError.io(errno) }
        let closeResult = close(fd)
        let closeError = errno
        open = false
        guard closeResult == 0 else { throw ArtStoreError.io(closeError) }

        guard renameatx_np(rootFD, temporary, rootFD, name, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { return false }
            throw ArtStoreError.io(code)
        }
        return true
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    throw ArtStoreError.io(written < 0 ? errno : EIO)
                }
            }
        }
    }

    private static func sync(_ fd: Int32) -> Bool {
        while true {
            if fsync(fd) == 0 { return true }
            if errno != EINTR { return false }
        }
    }

    private static func randomID() -> String {
        let digits = Array("0123456789abcdef".utf8)
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8]()
        bytes.reserveCapacity(32)
        for _ in 0..<16 {
            let value = UInt8.random(in: .min ... .max, using: &generator)
            bytes.append(digits[Int(value >> 4)])
            bytes.append(digits[Int(value & 0x0f)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func nowMilliseconds() -> Int64 {
        var now = timespec()
        clock_gettime(CLOCK_REALTIME, &now)
        return Int64(now.tv_sec) * 1000 + Int64(now.tv_nsec / 1_000_000)
    }

    // MARK: - Validation

    private static func validTitle(_ title: String) -> Bool {
        (1...100).contains(title.count)
    }

    private static func validDimensions(_ width: Int, _ height: Int) -> Bool {
        (160...2400).contains(width) && (160...2400).contains(height)
    }

    private static func knownKind(_ kind: String) -> Bool {
        switch kind {
        case "text", "svg", "html", "image": true
        default: false
        }
    }

    private static let imagePrefixes = [
        "data:image/png;base64,",
        "data:image/jpeg;base64,",
        "data:image/webp;base64,"
    ]

    private static func validContent(kind: String, content: String) -> Bool {
        let bytes = content.utf8.count
        guard bytes <= maxContentBytes else { return false }
        guard kind == "image" else { return knownKind(kind) }
        guard let prefix = imagePrefixes.first(where: { content.hasPrefix($0) }) else { return false }
        return bytes > prefix.utf8.count
    }

    private static func validStoredCard(_ card: ArtCard, expectedID: String) -> Bool {
        card.v == 1 &&
            card.id == expectedID &&
            validID(card.id) &&
            validTitle(card.title) &&
            validDimensions(card.width, card.height) &&
            knownKind(card.kind) &&
            validContent(kind: card.kind, content: card.content) &&
            card.created >= 0 &&
            (card.parent.map(validID) ?? true) &&
            card.parent != card.id
    }
}

@MainActor
final class ArtWatcher {
    private let source: DispatchSourceFileSystemObject
    private let changed: @MainActor () -> Void
    // MainActor owns every access while alive; deinit cancels the last bit of work.
    nonisolated(unsafe) private var pending: DispatchWorkItem?
    private(set) var displaced = false
    let descriptor: Int32

    init(root: URL, after listing: ArtStore.OverviewListing? = nil, changed: @escaping @MainActor () -> Void) throws {
        let fd = try ArtStore.openValidatedRoot(root, watch: true)
        self.changed = changed
        descriptor = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib, .link, .revoke],
            queue: .main
        )
        self.source = source
        var opened = stat()
        if let before = listing?.directory ?? (fstat(fd,&opened) == 0 ? ArtFileStamp(opened) : nil) {
            // A file may be published between readdir and kernel registration.
            // Only a changed directory needs a second pass, including a root
            // exchanged at the same path while the first read was in flight.
            source.setRegistrationHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    var now = stat()
                    if fstat(self.descriptor, &now) != 0 || ArtFileStamp(now) != before { self.receive() }
                }
            }
        }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.source.data.intersection([.rename,.delete,.revoke]).isEmpty {
                    self.displaced = true
                }
                self.receive()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
    }

    func watches(_ listing: ArtStore.OverviewListing) -> Bool {
        var st = stat()
        guard fstat(descriptor, &st) == 0 else { return false }
        let stamp = ArtFileStamp(st)
        return stamp.dev == listing.directory.dev && stamp.inode == listing.directory.inode
    }

    deinit {
        pending?.cancel()
        source.cancel()
    }

    private func receive() {
        // A continuous publisher must not keep pushing the deadline away.
        // The read at the end of this window includes every write so far.
        guard pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = nil
                self.changed()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }
}

// One reader belongs to one open board panel. It reuses decoded cards whose
// inode, size and nanosecond timestamps are unchanged, while every page call
// still revalidates directory entries and enforces the store's limits.
final class ArtPageReader: @unchecked Sendable {
    private struct Cached {
        let stamp: ArtFileStamp
        let card: ArtCard
    }

    private struct Entry {
        let id: String
        let stamp: ArtFileStamp
    }

    private let lock = NSLock()
    private var cache = [String: Cached]()
    private var rejectedIDs = Set<String>()
    private var rootPath: String?

    init() {}

    var rejected: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return rejectedIDs
    }

    func page(_ store: ArtStore, including focus: String?) throws -> [ArtCard] {
        lock.lock()
        defer { lock.unlock() }

        let root = ArtStore.normalizedPath(store.root)
        let fd = try ArtStore.openValidatedRoot(store.root)
        defer { close(fd) }
        if rootPath != root {
            rootPath = root
            cache.removeAll(keepingCapacity: false)
            rejectedIDs.removeAll(keepingCapacity: false)
        }

        var entries = [Entry]()
        var present = Set<String>()
        var invalidMetadata = Set<String>()
        try store.withDirectory(fd) { name in
            guard let key = ArtStore.id(fromJSONName: name) else { return }
            present.insert(key)
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  ArtStore.safeEntry(info, limit: store.limits.maxEncodedBytes) else {
                invalidMetadata.insert(key)
                return
            }
            entries.append(Entry(id: key, stamp: ArtFileStamp(info)))
        }
        var rejected = rejectedIDs.intersection(present).union(invalidMetadata)

        entries.sort {
            if ($0.id == focus) != ($1.id == focus) { return $0.id == focus }
            if $0.stamp.mtimeSeconds != $1.stamp.mtimeSeconds {
                return $0.stamp.mtimeSeconds > $1.stamp.mtimeSeconds
            }
            if $0.stamp.mtimeNanoseconds != $1.stamp.mtimeNanoseconds {
                return $0.stamp.mtimeNanoseconds > $1.stamp.mtimeNanoseconds
            }
            return $0.id > $1.id
        }

        let decoder = JSONDecoder()
        var result = [ArtCard]()
        var nextCache = [String: Cached]()
        var remaining = store.limits.maxAggregateBytes
        for entry in entries {
            if result.count >= store.limits.maxCards { break }
            let card: ArtCard
            let stamp: ArtFileStamp
            if let cached = cache[entry.id], cached.stamp == entry.stamp {
                card = cached.card
                stamp = cached.stamp
                rejected.remove(entry.id)
            } else if let read = ArtStore.readCardStamp(id: entry.id, rootFD: fd, decoder: decoder,
                                                         limit: store.limits.maxEncodedBytes) {
                card = read.card
                stamp = read.stamp
                rejected.remove(entry.id)
            } else {
                rejected.insert(entry.id)
                continue
            }
            remaining -= ArtStore.memoryCost(card)
            if remaining < 0 { break }
            result.append(card)
            nextCache[entry.id] = Cached(stamp: stamp, card: card)
        }
        cache = nextCache
        rejectedIDs = rejected
        return result.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }
}

extension ArtStore {
    // Keep large research boards usable. Older files stay immutable and can be
    // opened directly by ID even when the full history exceeds the view budget.
    func page(including focus:String?) throws -> [ArtCard] {
        try ArtPageReader().page(self, including: focus)
    }
}
