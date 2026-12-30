import Foundation
import CryptoKit
import Darwin

// This tool stays on the release machine. Only the raw 32-byte public key is bundled.
let args = CommandLine.arguments
let fm = FileManager.default
umask(0o077)
func fail(_ message:String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
guard args.count >= 2 else { fail("Expected init, public or sign") }
let keyFile = ProcessInfo.processInfo.environment["NEKYIA_UPDATE_KEY"].map { URL(fileURLWithPath:$0) }
    ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/art.nekyia.Release/updates.ed25519")
typealias PrivateKey = Curve25519.Signing.PrivateKey
do {
    if args[1] == "init", !fm.fileExists(atPath:keyFile.path) {
        try fm.createDirectory(at:keyFile.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try PrivateKey().rawRepresentation.write(to:keyFile,options:.withoutOverwriting)
    }
    let meta = try fm.attributesOfItem(atPath:keyFile.path)
    guard meta[.type] as? FileAttributeType == .typeRegular,
          meta[.ownerAccountID] as? UInt32 == geteuid(),
          (meta[.posixPermissions] as? Int ?? 0o777) & 0o077 == 0 else { fail("Expected an owner-only release key") }
    let key = try PrivateKey(rawRepresentation:Data(contentsOf:keyFile))
    switch args[1] {
    case "check" where args.count == 2:
        if let path = ProcessInfo.processInfo.environment["NEKYIA_UPDATE_PUBLIC_KEY"], !path.isEmpty {
            guard try Data(contentsOf:URL(fileURLWithPath:path)) == key.publicKey.rawRepresentation else { fail("Unexpected update key") }
        }
    case "init": break
    case "public" where args.count == 3:
        try key.publicKey.rawRepresentation.write(to:URL(fileURLWithPath:args[2]),options:.atomic)
    case "sign" where args.count == 5:
        guard try Data(contentsOf:URL(fileURLWithPath:args[2])) == key.publicKey.rawRepresentation else { fail("Unexpected update key") }
        var bytes = try Data(contentsOf:URL(fileURLWithPath:args[3]))
        let signature = try key.signature(for:bytes)
        guard key.publicKey.isValidSignature(signature,for:bytes) else { fail("Signature verification failed") }
        bytes.append(signature)
        try bytes.write(to:URL(fileURLWithPath:args[4]),options:.atomic)
    default: fail("Expected check, init, public OUTPUT or sign PUBLIC_KEY ZIP OUTPUT")
    }
} catch { fail("Update signing failed. Check the release key and input files.") }
