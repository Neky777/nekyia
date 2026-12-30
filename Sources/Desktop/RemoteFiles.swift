import AppKit
import ImageIO

extension RemoteSSH {
    func upload(_ url: URL) throws -> URL {
        let length = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
        guard (0...256*1024*1024).contains(length) else { throw CocoaError(.fileReadTooLarge) }
        let suffix = String(url.pathExtension.prefix(12).filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        let base = String(url.deletingPathExtension().lastPathComponent.prefix(24).map { ch in
            ch.isLetter || ch.isNumber || ch == "-" ? ch : "_"
        })
        let name = UUID().uuidString + "-" + base + (suffix.isEmpty ? "" : "." + suffix)
        let (reply,_) = try call("upload",["count":length,"name":name], upload:url)
        guard reply["count"] as? Int == length, let stored = reply["file"] as? String,
              stored.hasPrefix("/"), stored.hasSuffix("/.nekyia-preview/v1/inbox/" + name),
              stored.rangeOfCharacter(from:.controlCharacters) == nil else { throw SSHIssue() }
        return URL(fileURLWithPath:stored,isDirectory:false)
    }
    static func imagePath(_ link: String) -> String? {
        let text = link.hasPrefix("sandbox:") ? String(link.dropFirst(8)) : link
        guard let path = text.removingPercentEncoding, path.hasPrefix("/mnt/data/"),
              path.utf8.count < 4096, !path.contains("\\"), path.rangeOfCharacter(from:.controlCharacters) == nil,
              !path.components(separatedBy:"/").contains(where: { $0 == ".." || $0 == "." }),
              ["png","jpeg","jpg","webp","gif","avif","heic"].contains((path as NSString).pathExtension.lowercased())
        else { return nil }
        return path
    }
    func download(_ path: String, into directory: URL) throws -> URL {
        guard Self.imagePath(path) == path else { throw CocoaError(.fileReadInvalidFileName) }
        let (reply,stream) = try call("download",["path":path])
        guard let size = reply["count"] as? Int, (1...256*1024*1024).contains(size) else { throw SSHIssue() }
        let temp = directory.appendingPathComponent(".nekyia-\(UUID()).part")
        let fd = Darwin.open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { try? FileManager.default.removeItem(at:temp) }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var left = size
        while left > 0 {
            let part = try OpenSSH.read(stream,min(left,65536))
            try file.write(contentsOf:part)
            left -= part.count
        }
        try file.close()
        guard let image = CGImageSourceCreateWithURL(temp as CFURL,nil),
              CGImageSourceGetCount(image) > 0, CGImageSourceGetStatus(image) == .statusComplete,
              let type = CGImageSourceGetType(image) as? String,
              ["public.png","public.jpeg","org.webmproject.webp","com.compuserve.gif","public.avif","public.heic"].contains(type)
        else { throw CocoaError(.fileReadCorruptFile) }
        let src = URL(fileURLWithPath:path,isDirectory:false)
        let name = String(src.deletingPathExtension().lastPathComponent.prefix(48).map { c in
            c.isLetter || c.isNumber || " _-".contains(c) ? c : "_"
        })
        for i in 0...999 {
            let base = (name.isEmpty ? "NEKYIA" : name) + (i == 0 ? "" : " (\(i))")
            let dest = directory.appendingPathComponent(base).appendingPathExtension(src.pathExtension)
            if link(temp.path,dest.path) == 0 { return dest }
            if errno != EEXIST { throw CocoaError(.fileWriteUnknown) }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

extension Host {
    func download(_ path: String, from target: RemoteTarget) {
        guard let dir = testing ? exampleRoot : FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first else { return }
        Task {
            do {
                let url = try await Task.detached { try RemoteSSH(target).download(path,into:dir) }.value
                if !testing { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } catch { info(L("Не удалось сохранить изображение в «Загрузки». \(error.localizedDescription)", "Couldn't save the image to Downloads. \(error.localizedDescription)")) }
        }
    }
}
