import Foundation
import Testing
@testable import Desktop

@Test @MainActor func artProjectArchiveReusesOnlyTheArchiveBoundFolder() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("NEKYIA-art-archive-\(UUID().uuidString)", isDirectory: true)
    let folder = base.appendingPathComponent("Folder", isDirectory: true)
    let moved = base.appendingPathComponent("Moved", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: base) }

    let suite = "NEKYIA.art.archive.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let original = Project(folder, color: 0)
    let originalSessions = original.sessions.map(\.id)
    ArtProjectArchive.remember(original, defaults: defaults)
    #expect(ArtProjectArchive.storageID(original.id, defaults: defaults) == original.id)

    var second = Project(folder, color: 1)
    let secondSessions = second.sessions.map(\.id)
    ArtProjectArchive.recover(&second, defaults: defaults)
    #expect(second.id != original.id)
    #expect(second.sessions.map(\.id) == secondSessions)
    #expect(Set(secondSessions).isDisjoint(with: originalSessions))
    #expect(ArtProjectArchive.storageID(second.id, defaults: defaults) == original.id)

    // Removing and re-adding the recovered project keeps the original storage.
    ArtProjectArchive.remember(second, defaults: defaults)
    var third = Project(folder, color: 2)
    ArtProjectArchive.recover(&third, defaults: defaults)
    #expect(third.id != second.id)
    #expect(ArtProjectArchive.storageID(third.id, defaults: defaults) == original.id)

    // A different folder never attaches to the archived artwork.
    let unrelated = base.appendingPathComponent("Unrelated", isDirectory: true)
    try fm.createDirectory(at: unrelated, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var fresh = Project(unrelated, color: 3)
    ArtProjectArchive.recover(&fresh, defaults: defaults)
    #expect(ArtProjectArchive.storageID(fresh.id, defaults: defaults) == fresh.id)

    // Replacing the folder at the same path must not attach old artwork, even
    // when the project removed afterwards had already recovered that artwork.
    try fm.moveItem(at: folder, to: moved)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    ArtProjectArchive.remember(third, defaults: defaults)
    var replaced = Project(folder, color: 5)
    ArtProjectArchive.recover(&replaced, defaults: defaults)
    #expect(ArtProjectArchive.storageID(replaced.id, defaults: defaults) == replaced.id)

    // Re-adding the original folder at its new path still finds its artwork.
    var returned = Project(moved, color: 6)
    ArtProjectArchive.recover(&returned, defaults: defaults)
    #expect(ArtProjectArchive.storageID(returned.id, defaults: defaults) == original.id)

    // A replaced folder cannot rebind a recovered project when it is removed.
    let remote = RemoteTarget(host: "example", architecture: "aarch64", agents: [.zsh])
    var remoteProject = Project(moved, color: 0, remote: remote)
    ArtProjectArchive.recover(&remoteProject, defaults: defaults)
    #expect(ArtProjectArchive.storageID(remoteProject.id, defaults: defaults) == remoteProject.id)
    ArtProjectArchive.remember(remoteProject, defaults: defaults)
    #expect(ArtProjectArchive.storageID(remoteProject.id, defaults: defaults) == remoteProject.id)
}
