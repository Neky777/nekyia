import Foundation
import Darwin

// The GUI has already authenticated and atomically swapped the two bundles.
// Never quit the user's app or interfere with any terminal holder here.
let args = CommandLine.arguments
guard args.count == 5, let owner = pid_t(args[1]), owner > 1 else { exit(2) }
let live = URL(fileURLWithPath:args[2]).standardizedFileURL
let saved = URL(fileURLWithPath:args[3]).standardizedFileURL
let stage = saved.deletingLastPathComponent()
let executable = URL(fileURLWithPath:args[0]).standardizedFileURL
func identity(_ app:URL) -> Int? {
    guard let b = Bundle(url:app), b.bundleIdentifier == "art.nekyia.PrismStudio",
          let version = b.object(forInfoDictionaryKey:"CFBundleVersion") as? String else { return nil }
    return Int(version)
}
guard executable.path == live.appendingPathComponent("Contents/MacOS/nekyia-relaunch").path,
      stage.deletingLastPathComponent().path == live.deletingLastPathComponent().path,
      stage.lastPathComponent.hasPrefix(".nekyia-update-"), saved.lastPathComponent == "NEKYIA.app",
      let build = identity(live), build == Int(args[4]), let prior = identity(saved), prior < build else { exit(3) }
let parent = getppid()
guard parent == owner || parent == 1 else { exit(4) }
for _ in 0..<600 {
    if getppid() != owner { break }
    usleep(100_000)
}
guard getppid() != owner else { exit(5) }
func launch() -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath:"/usr/bin/open")
    p.arguments = [live.path]
    do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 }
    catch { return false }
}
if !launch() {
    if renamex_np(live.path,saved.path,UInt32(RENAME_SWAP)) == 0 { _ = launch() }
    exit(6)
}
// Keep a recoverable previous bundle, but don't register a duplicate app.
let backup = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/art.nekyia.PrismStudio/Backups",isDirectory:true)
try? FileManager.default.createDirectory(at:backup,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
do {
    try FileManager.default.moveItem(at:saved,to:backup.appendingPathComponent("NEKYIA-\(prior)-\(UUID().uuidString).saved"))
    try? FileManager.default.removeItem(at:stage)
} catch { /* The previous app stays in the private staging directory. */ }
