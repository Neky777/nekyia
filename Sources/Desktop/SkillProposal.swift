import AppKit
import Darwin

enum SkillProposal {
    static let prefix = "https://skills.nekyia.invalid/"
    static func github(_ raw:String) -> String? {
        guard raw.hasPrefix(prefix) else { return nil }
        let tail = String(raw.dropFirst(prefix.count))
        guard !tail.hasPrefix("/"), tail.utf8.count <= 640,
              tail.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || [45,46,47,95].contains($0) }) else { return nil }
        let url = "https://github.com/" + tail
        guard (try? SkillSource(url)) != nil else { return nil }
        return url
    }

    // A proposal contains one URL. No file content, device, approval or agent
    // selection can be supplied by the tool. Consume it once, without a fetch.
    static func consume(_ directory:Int32) -> String? {
        let name = ".skill-review-v1"
        let fd = openat(directory,name,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd,&metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_uid == geteuid(), metadata.st_mode & 0o077 == 0,
              metadata.st_size > 0, metadata.st_size <= 720 else { return nil }
        var bytes = [UInt8](repeating:0,count:Int(metadata.st_size))
        guard read(fd,&bytes,Int(metadata.st_size)) == Int(metadata.st_size),
              let link = String(bytes:bytes,encoding:.utf8), let address = github(link),
              unlinkat(directory,name,0) == 0,
              abs(Date().timeIntervalSince1970 - Double(metadata.st_mtimespec.tv_sec)) < 3600 else { return nil }
        return address
    }
}

extension Host {
    func reviewSkill(_ url:String? = nil, project:UUID?, scoped:Bool = false) {
        guard window.attachedSheet == nil, !isSettingsPreview else {return}
        let catalog = ExtensionManagerCatalog(projects:workspace.projects,focusedProjectID:project)
        guard let entry = catalog.entry(catalog.defaultDeviceID), entry.device.isSupported else {
            info(ExtensionManagerIssue.stationUnavailable.localizedDescription)
            return
        }
        let target = ExtensionManagerTarget(device:entry.device,scope:scoped ? catalog.defaultScope : .global)
        let home = URL(fileURLWithPath:runtime.environment["HOME"] ?? NSHomeDirectory(),isDirectory:true)
        let panel = ExtensionAddPanel(target:target,home:home,paint:paint) { _ in }
        if let url {
            panel.suggest(url,from:project.flatMap { workspace.project($0)?.title } ?? entry.device.title)
        }
        window.beginSheet(panel)
    }
}
