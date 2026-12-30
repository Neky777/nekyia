import Foundation
import CryptoKit

/// A release archive is a zip followed by its fixed-width Ed25519 signature.
/// Only our authenticated archives may reach the system unpacker.
struct UpdatePackage {
    enum Issue: Error { case invalid, current, locked }
    let directory: URL
    let version: String
    let build: Int
    var app: URL { directory.appendingPathComponent("NEKYIA.app") }
    static let identifier = "art.nekyia.PrismStudio"
    static let keyPath = "Contents/Resources/UpdatePublicKey"

    // Recheck just before preparing a package. The app or the volume can
    // change while the file picker is open. Diagnostics only get this enum.
    enum Location: String, Encodable {
        case writable, readOnlyVolume, linked, notWritable
    }
    static func location(_ app: URL) -> Location {
        let fresh = URL(fileURLWithPath:app.path, isDirectory:true)
        guard let values = try? fresh.resourceValues(forKeys:[.isSymbolicLinkKey,.volumeIsReadOnlyKey]),
              let linked = values.isSymbolicLink else { return .notWritable }
        if linked { return .linked }
        if values.volumeIsReadOnly == true { return .readOnlyVolume }
        let fm = FileManager.default
        return fm.isWritableFile(atPath:app.path) && fm.isWritableFile(atPath:app.deletingLastPathComponent().path)
            ? .writable : .notWritable
    }

    private static func run(_ binary: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath:binary)
        p.arguments = args
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Issue.invalid }
    }
    static func metadata(_ url: URL) throws -> (String,Int) {
        let bytes = try Data(contentsOf:url.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from:bytes,format:nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String == identifier,
              info["CFBundleExecutable"] as? String == "NekyiaDesktop",
              let number = info["CFBundleVersion"] as? String, let build = Int(number),
              let name = info["NEKYIARelease"] as? String, !name.isEmpty else { throw Issue.invalid }
        return (name,build)
    }
    static func prepare(file: URL, installed: URL) throws -> Self {
        let fm = FileManager.default
        let parent = installed.deletingLastPathComponent()
        guard location(installed) == .writable else { throw Issue.locked }
        let (_,current) = try metadata(installed)
        let attributes = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize,
              size > 64, size <= 512*1024*1024 else { throw Issue.invalid }
        let key = try Data(contentsOf:installed.appendingPathComponent(keyPath))
        let verifier = try Curve25519.Signing.PublicKey(rawRepresentation:key)
        try Task.checkCancellation()
        let bytes = try Data(contentsOf:file,options:.uncached)
        guard bytes.count == size, verifier.isValidSignature(bytes.suffix(64),for:bytes.dropLast(64)) else { throw Issue.invalid }
        try Task.checkCancellation()
        let directory = parent.appendingPathComponent(".nekyia-update-"+UUID().uuidString,isDirectory:true)
        do {
            try fm.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        } catch { throw Issue.locked }
        do {
            let archive = directory.appendingPathComponent("package.zip")
            try bytes.dropLast(64).write(to:archive,options:.withoutOverwriting)
            try run("/usr/bin/ditto",["-x","-k",archive.path,directory.path])
            try Task.checkCancellation()
            try fm.removeItem(at:archive)
            let app = directory.appendingPathComponent("NEKYIA.app")
            try run("/usr/bin/codesign",["--verify","--deep","--strict",app.path])
            let (version,build) = try metadata(app)
            guard try Data(contentsOf:app.appendingPathComponent(keyPath)) == key else { throw Issue.invalid }
            guard build > current else { throw Issue.current }
            return Self(directory:directory,version:version,build:build)
        } catch {
            try? fm.removeItem(at:directory)
            throw error
        }
    }
}
