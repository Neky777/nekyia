import Darwin
import Foundation

/// Remembers which artwork belongs to a local folder after its project is
/// removed from the list. The re-added project gets a fresh UUID and fresh
/// sessions; only artwork, read receipts and layout lookups reuse the storage
/// UUID. Demo and remote call sites are gated by their owners.
@MainActor
enum ArtProjectArchive {
    private static let schema = 1
    private static let maxFolders = 512
    private static let maxAliases = 4096
    private static let maxBindings = 4096
    private static var key: String { "Artwork.projectArchive.v1." + appSupportID }

    private struct FolderIdentity: Codable, Hashable {
        var version: Int
        var device: UInt64
        var inode: UInt64
        var birthSeconds: Int64
        var birthNanoseconds: Int64
    }

    private struct FolderRecord: Codable {
        var identity: FolderIdentity
        var storage: UUID
    }

    private struct AliasRecord: Codable {
        var project: UUID
        var storage: UUID
    }

    private struct BindingRecord: Codable {
        var project: UUID
        var identity: FolderIdentity
    }

    private struct Archive: Codable {
        var version: Int
        var folders: [FolderRecord]
        var aliases: [AliasRecord]
        var bindings: [BindingRecord]
        static var empty: Archive { Archive(version: 1, folders: [], aliases: [], bindings: []) }
    }

    // Folder recovery is the only writer. Avoid decoding the archive for
    // every project in every dashboard refresh.
    private static var resolved: [UUID:UUID] = [:]
    static func storageID(_ id: UUID) -> UUID {
        if let cached = resolved[id] {return cached}
        let value = storageID(id, defaults: .standard)
        resolved[id] = value
        return value
    }

    static func remember(_ project: Project) {
        remember(project, defaults: .standard)
    }

    static func recover(_ project: inout Project) {
        recover(&project, defaults: .standard)
    }

    static func storageID(_ id: UUID, defaults: UserDefaults) -> UUID {
        guard let archive = load(defaults) else { return id }
        return canonical(id, in: archive) ?? id
    }

    static func remember(_ project: Project, defaults: UserDefaults) {
        guard project.remote == nil, project.station == nil,
              let identity = folderIdentity(project.path) else { return }
        var archive = load(defaults) ?? .empty
        if let bound = archive.bindings.first(where: { $0.project == project.id }), bound.identity != identity {
            // The folder at this path is not the one bound to the project.
            return
        }
        let storage = canonical(project.id, in: archive) ?? project.id
        upsertBinding(BindingRecord(project: project.id, identity: identity), in: &archive)
        upsertFolder(FolderRecord(identity: identity, storage: storage), in: &archive)
        trim(&archive)
        save(archive, defaults: defaults)
    }

    static func recover(_ project: inout Project, defaults: UserDefaults) {
        guard project.remote == nil, project.station == nil,
              let identity = folderIdentity(project.path) else { return }
        var archive = load(defaults) ?? .empty
        // Never re-point an existing project or alias, and keep the new
        // project UUID and sessions. Only the artwork storage is redirected.
        guard !archive.aliases.contains(where: { $0.project == project.id }) else { return }
        if let bound = archive.bindings.first(where: { $0.project == project.id }), bound.identity != identity {
            return
        }
        guard let record = archive.folders.last(where: { $0.identity == identity }),
              let storage = canonical(record.storage, in: archive) else { return }
        upsertBinding(BindingRecord(project: project.id, identity: identity), in: &archive)
        if storage != project.id {
            upsertAlias(AliasRecord(project: project.id, storage: storage), in: &archive)
        }
        trim(&archive)
        save(archive, defaults: defaults)
    }

    private static func folderIdentity(_ path: String) -> FolderIdentity? {
        guard path.hasPrefix("/") else { return nil }
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FolderIdentity(version: schema,
                              device: UInt64(truncatingIfNeeded: info.st_dev),
                              inode: UInt64(truncatingIfNeeded: info.st_ino),
                              birthSeconds: Int64(info.st_birthtimespec.tv_sec),
                              birthNanoseconds: Int64(info.st_birthtimespec.tv_nsec))
    }

    private static func canonical(_ id: UUID, in archive: Archive) -> UUID? {
        var current = id
        var seen = Set<UUID>()
        for _ in 0..<64 {
            guard seen.insert(current).inserted else { return nil }
            guard let alias = archive.aliases.last(where: { $0.project == current }) else { return current }
            if alias.storage == current { return current }
            current = alias.storage
        }
        return nil
    }

    private static func upsertFolder(_ record: FolderRecord, in archive: inout Archive) {
        archive.folders.removeAll { $0.identity == record.identity }
        archive.folders.append(record)
    }

    private static func upsertAlias(_ record: AliasRecord, in archive: inout Archive) {
        archive.aliases.removeAll { $0.project == record.project }
        archive.aliases.append(record)
    }

    private static func upsertBinding(_ record: BindingRecord, in archive: inout Archive) {
        archive.bindings.removeAll { $0.project == record.project }
        archive.bindings.append(record)
    }

    private static func trim(_ archive: inout Archive) {
        if archive.folders.count > maxFolders {
            archive.folders.removeFirst(archive.folders.count - maxFolders)
        }
        if archive.aliases.count > maxAliases {
            archive.aliases.removeFirst(archive.aliases.count - maxAliases)
        }
        if archive.bindings.count > maxBindings {
            archive.bindings.removeFirst(archive.bindings.count - maxBindings)
        }
    }

    private static func load(_ defaults: UserDefaults) -> Archive? {
        decode(defaults.data(forKey: key))
    }

    private static func decode(_ data: Data?) -> Archive? {
        guard let data,
              let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == schema,
              archive.folders.count <= 65_536,
              archive.aliases.count <= 65_536,
              archive.bindings.count <= 65_536,
              archive.folders.allSatisfy({ $0.identity.version == schema }),
              Set(archive.folders.map(\.identity)).count == archive.folders.count,
              Set(archive.aliases.map(\.project)).count == archive.aliases.count,
              Set(archive.bindings.map(\.project)).count == archive.bindings.count
        else { return nil }
        for alias in archive.aliases where canonical(alias.project, in: archive) == nil {
            return nil
        }
        return archive
    }

    private static func save(_ archive: Archive, defaults: UserDefaults) {
        if defaults === UserDefaults.standard {resolved.removeAll(keepingCapacity:true)}
        guard let data = try? JSONEncoder().encode(archive) else { return }
        let existing = defaults.data(forKey: key)
        if let existing, decode(existing) == nil {
            defaults.set(existing, forKey: key + ".unreadable." + UUID().uuidString)
        }
        if existing != data {
            defaults.set(data, forKey: key)
        }
    }
}
