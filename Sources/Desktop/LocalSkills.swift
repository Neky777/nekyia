import Foundation
import SystemArchive
import CryptoKit

enum LocalSkills {
    static let maxBytes = 64 << 20
    static var oversized: ProjectCreation.Issue {
        .init(L("Выбери папку поменьше. Для импорта доступно до 64 МБ и 4096 файлов.",
                "Choose a smaller folder. Imports support up to 64 MB and 4,096 files."))
    }
    static var unreadable: ProjectCreation.Issue {
        .init(L("Не удалось прочитать ZIP. Проверь архив или выбери распакованную папку.",
                "Could not read ZIP. Check the archive or select the unpacked folder."))
    }
    static func importSkills(_ url: URL) async throws -> [SkillReview] {
        let kind = try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey])
        guard kind.isSymbolicLink != true else { throw SkillReview.unsafeFile }
        var importer = Reader()
        let dir = kind.isDirectory == true
        if dir {
            try importer.folder(url)
        } else {
            let file = try read(open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK),max:maxBytes)
            try importer.zip(file)
        }
        let files = importer.files
        let entries = files.map { SkillReview.File(path:$0.key,mode:"100644",type:"blob",size:$0.value.count) }
        return try await SkillReview.discover(entries, repo:dir ? "Local/Folder" : "Local/ZIP",
            commit:importer.fingerprint()) { key in
            guard let data = files[key] else { throw SkillReview.missing }
            return data
        }
    }
    private static func read(_ fd: Int32, max: Int) throws -> Data {
        guard fd >= 0 else { throw SkillReview.unsafeFile }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw SkillReview.unsafeFile }
        guard info.st_size >= 0 && info.st_size <= max else { throw oversized }
        let data = try file.read(upToCount:Int(info.st_size)+1) ?? Data()
        guard data.count == info.st_size else { throw unreadable }
        return data
    }

    private struct Reader {
        var files = [String:Data]()
        var remaining = maxBytes
        var seen = Set<String>()
        mutating func accepts(_ path:String) throws -> Bool {
            let parts = path.components(separatedBy:"/")
            guard path.utf8.count <= 600, !path.contains("\\"), parts.count <= 24,
                !parts.contains(where:{ $0 == "." || $0 == ".." || $0.isEmpty }),
                seen.insert(path.lowercased()).inserted else { throw SkillReview.unsafeFile }
            guard seen.count <= 8192 && files.count < 4096 else { throw oversized }
            return !parts.contains(where:{ $0 == "__MACOSX" || $0 == ".DS_Store" || $0 == ".git" })
        }
        mutating func folder(_ url: URL) throws {
            // A selected folder may be below macOS aliases such as /var. Pin
            // that folder once and reject symlinks in every relative file.
            let root = open(url.path,O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard root >= 0 else { throw SkillReview.unsafeFile }
            defer { close(root) }
            let keys: [URLResourceKey] = [.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey]
            var failure: Error?
            guard let it = FileManager.default.enumerator(at:url,includingPropertiesForKeys:keys,
                options:[],errorHandler:{ _, error in failure = error; return false }) else { throw SkillReview.missing }
            for case let file as URL in it {
                try Task.checkCancellation()
                let path = file.pathComponents.suffix(it.level).joined(separator:"/")
                let values = try file.resourceValues(forKeys:Set(keys))
                guard values.isSymbolicLink != true else { throw SkillReview.unsafeFile }
                guard try accepts(path) else { it.skipDescendants(); continue }
                if values.isDirectory == true { continue }
                guard values.isRegularFile == true else { throw SkillReview.unsafeFile }
                let content = try read(openat(root,path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK),max:remaining)
                remaining -= content.count
                files[path] = content
            }
            if let failure { throw failure }
        }
        // Consume bounded bytes directly. No archive path ever becomes a disk path.
        mutating func zip(_ archive: Data) throws {
            try archive.withUnsafeBytes { buffer in
                guard let reader = archive_read_new() else { throw unreadable }
                defer { archive_read_free(reader) }
                guard archive_read_support_format_zip_seekable(reader) == 0,
                      archive_read_open_memory(reader,buffer.baseAddress,buffer.count) == 0 else { throw unreadable }
                var entry: OpaquePointer?
                while true {
                    try Task.checkCancellation()
                    let status = archive_read_next_header(reader,&entry)
                    if status == 1 { break }
                    guard status == 0, let row = entry, let raw = archive_entry_pathname(row),
                          let path = String(validatingCString:raw) else { throw unreadable }
                    let kind = archive_entry_filetype(row)
                    guard (kind == S_IFREG || kind == S_IFDIR), archive_entry_symlink(row) == nil,
                          archive_entry_hardlink(row) == nil else { throw SkillReview.unsafeFile }
                    let name = kind == S_IFDIR && path.hasSuffix("/") ? String(path.dropLast()) : path
                    guard try accepts(name), kind == S_IFREG else { continue }
                    let count = archive_entry_size(row)
                    guard count >= 0 && count <= remaining else { throw oversized }
                    var data = Data(count:Int(count)+1)
                    let size = try data.withUnsafeMutableBytes { bytes -> Int in
                        var n = 0
                        while n < bytes.count {
                            let got = archive_read_data(reader,bytes.baseAddress!.advanced(by:n),bytes.count-n)
                            guard got >= 0 else { throw unreadable }
                            if got == 0 { break }
                            n += got
                        }
                        return n
                    }
                    guard size == count else { throw unreadable }
                    data.removeLast()
                    remaining -= size
                    files[path] = data
                }
            }
        }
        func fingerprint() -> String {
            var digest = SHA256()
            for path in files.keys.sorted() {
                let data = files[path]!
                digest.update(data:Data("\(path)\0\(data.count)\0".utf8))
                digest.update(data:data)
            }
            return digest.finalize().prefix(20).map { String(format:"%02x",$0) }.joined()
        }
    }
}
