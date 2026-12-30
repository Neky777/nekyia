import Foundation

// Exercise the actual loader with an older fixture. Never open or replace a user app.
@main struct CheckUpdate {
    static func main() throws {
        guard (3...4).contains(CommandLine.arguments.count) else { exit(2) }
        let file = URL(fileURLWithPath:CommandLine.arguments[1])
        let source = URL(fileURLWithPath:CommandLine.arguments[2])
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = root.appendingPathComponent("NEKYIA.app")
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:root) }
        let (version,build) = try UpdatePackage.metadata(source)
        if CommandLine.arguments.count == 4 {
            let previous = URL(fileURLWithPath:CommandLine.arguments[3])
            try fm.copyItem(at:previous,to:fixture)
        } else {
            try fm.copyItem(at:source,to:fixture)
            let info = fixture.appendingPathComponent("Contents/Info.plist")
            var old = try PropertyListSerialization.propertyList(from:Data(contentsOf:info),format:nil) as! [String:Any]
            old["CFBundleVersion"] = String(build-1)
            try PropertyListSerialization.data(fromPropertyList:old,format:.xml,options:0).write(to:info,options:.atomic)
        }
        let prior = try UpdatePackage.metadata(fixture)
        precondition(prior.1 < build)
        let candidate = try UpdatePackage.prepare(file:file,installed:fixture)
        precondition(candidate.build == build && candidate.version == version)
        let badFile = root.appendingPathComponent("damaged.nekyiaupdate")
        var damaged = try Data(contentsOf:file)
        damaged[0] ^= 1
        try damaged.write(to:badFile)
        do {
            _ = try UpdatePackage.prepare(file:badFile,installed:fixture)
            fatalError("Accepted damaged data")
        } catch UpdatePackage.Issue.invalid {}
        guard renamex_np(fixture.path,candidate.app.path,UInt32(RENAME_SWAP)) == 0 else { exit(3) }
        let now = try UpdatePackage.metadata(fixture)
        let saved = try UpdatePackage.metadata(candidate.app)
        precondition(now == (version,build) && saved == prior)
        do {
            _ = try UpdatePackage.prepare(file:file,installed:fixture)
            fatalError("Reinstalled the same build")
        } catch UpdatePackage.Issue.current {}
        guard renamex_np(fixture.path,candidate.app.path,UInt32(RENAME_SWAP)) == 0 else { exit(4) }
        let restored = try UpdatePackage.metadata(fixture)
        precondition(restored == prior)
        print("Signed update \(prior.1) → \(build), rejected repeat and damaged input, restored \(prior.1) in temporary fixture")
    }
}
