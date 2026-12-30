import Darwin
import Foundation

// Unified-diff parsing and the small synthetic diff used for untracked files.
// Git output is never passed through a shell or a textconv/external-diff tool.

enum PrismGitDiffParser {
    static func parse(_ data: Data, truncated: Bool = false) -> PrismGitDiff {
        data.withUnsafeBytes { parse($0, truncated: truncated) }
    }

    static func parse(_ text: String, truncated: Bool = false) -> PrismGitDiff {
        parse(Data(text.utf8), truncated: truncated)
    }

    private static func parse(_ bytes: UnsafeRawBufferPointer, truncated: Bool) -> PrismGitDiff {
        var lines = [PrismGitDiffLine]()
        var additions = 0
        var deletions = 0
        var binary = false
        var inHunk = false
        var combined = false
        var skippingBinaryPatch = false
        var oldLine: Int?
        var newLine: Int?

        func append(_ kind: PrismGitDiffLine.Kind, old: Int? = nil, new: Int? = nil, _ value: String) {
            lines.append(PrismGitDiffLine(kind: kind, oldNumber: old, newNumber: new, text: value))
        }

        // LF cannot occur inside a UTF-8 sequence. Decode one row at a time
        // so the patch and a second array of all its strings never coexist.
        var remaining = bytes[...]
        while !remaining.isEmpty {
            let end = remaining.firstIndex(of: UInt8(ascii: "\n")) ?? remaining.endIndex
            let line = remaining[..<end]
            remaining = remaining[end...].dropFirst()
            let content = line.last == UInt8(ascii: "\r") ? line.dropLast() : line
            let rawLine = String(decoding: content, as: UTF8.self)

            if rawLine.hasPrefix("diff --git ") || rawLine.hasPrefix("diff --cc ") || rawLine.hasPrefix("diff --combined ") {
                inHunk = false
                skippingBinaryPatch = false
                combined = rawLine.hasPrefix("diff --cc ") || rawLine.hasPrefix("diff --combined ")
                oldLine = nil
                newLine = nil
                append(.fileHeader, rawLine)
                continue
            }
            if skippingBinaryPatch { continue }

            if rawLine.hasPrefix("@@@") {
                inHunk = true
                combined = true
                oldLine = nil
                newLine = nil
                append(.hunkHeader, rawLine)
                continue
            }
            if rawLine.hasPrefix("@@") {
                if let starts = hunkStarts(rawLine) {
                    inHunk = true
                    combined = false
                    oldLine = starts.0
                    newLine = starts.1
                    append(.hunkHeader, rawLine)
                    continue
                }
            }

            if !inHunk {
                if rawLine.hasPrefix("Binary files ") || rawLine.hasPrefix("GIT binary patch") {
                    binary = true
                    append(.binary, L("Двоичный файл — содержимое не показано", "Binary file — content not shown"))
                    if rawLine.hasPrefix("GIT binary patch") { skippingBinaryPatch = true }
                    continue
                }
                append(.meta, rawLine)
                continue
            }

            if rawLine.hasPrefix("\\") {
                append(.noNewline, rawLine)
                continue
            }

            if combined {
                if rawLine.hasPrefix("+") {
                    additions += 1
                    append(.addition, rawLine)
                } else if rawLine.hasPrefix("-") {
                    deletions += 1
                    append(.deletion, rawLine)
                } else if rawLine.isEmpty {
                    continue
                } else {
                    append(.context, rawLine)
                }
                continue
            }

            if rawLine.hasPrefix("+") {
                let value = String(rawLine.dropFirst())
                additions += 1
                append(.addition, new: newLine, value)
                if let n = newLine { newLine = n + 1 }
                continue
            }
            if rawLine.hasPrefix("-") {
                let value = String(rawLine.dropFirst())
                deletions += 1
                append(.deletion, old: oldLine, value)
                if let n = oldLine { oldLine = n + 1 }
                continue
            }
            if rawLine.hasPrefix(" ") || rawLine.isEmpty {
                let value = rawLine.isEmpty ? "" : String(rawLine.dropFirst())
                append(.context, old: oldLine, new: newLine, value)
                if let n = oldLine { oldLine = n + 1 }
                if let n = newLine { newLine = n + 1 }
                continue
            }

            // A malformed or unknown line ends the hunk. Keep the text visible
            // instead of dropping potentially useful information.
            inHunk = false
            append(.meta, rawLine)
        }

        if truncated {
            lines.append(PrismGitDiffLine(kind: .note, oldNumber: nil, newNumber: nil,
                                          text: L("Показана только часть вывода: превышен лимит.", "Only part of the output is shown: limit exceeded.")))
        }
        return PrismGitDiff(lines: lines, additions: additions, deletions: deletions,
                            isBinary: binary, truncated: truncated)
    }

    private static func hunkStarts(_ line: String) -> (Int, Int)? {
        guard line.hasPrefix("@@ -") else { return nil }
        let afterOld = line.dropFirst(4)
        guard let space = afterOld.firstIndex(of: " ") else { return nil }
        let oldToken = afterOld[..<space]
        var rest = afterOld[afterOld.index(after: space)...]
        guard rest.first == "+" else { return nil }
        rest = rest.dropFirst()
        let newToken = rest.prefix { $0 != " " }
        guard let oldStart = Int(String(oldToken.split(separator: ",", maxSplits: 1).first ?? "")),
              let newStart = Int(String(newToken.split(separator: ",", maxSplits: 1).first ?? "")) else { return nil }
        return (oldStart, newStart)
    }
}

enum PrismGitDiffBuilder {
    static func untrackedDiff(repositoryRoot: URL, path: String, maxBytes: Int) -> PrismGitDiff {
        let url = repositoryRoot.appendingPathComponent(path)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return PrismGitDiff(lines: [PrismGitDiffLine(kind: .note, oldNumber: nil, newNumber: nil,
                                                         text: L("Файл уже недоступен.", "File is no longer available."))],
                                additions: 0, deletions: 0, isBinary: false, truncated: false)
        }
        if (info.st_mode & S_IFMT) == S_IFLNK {
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? ""
            let rows = [
                PrismGitDiffLine(kind: .hunkHeader, oldNumber: nil, newNumber: nil, text: "@@ -0,0 +1 @@"),
                PrismGitDiffLine(kind: .addition, oldNumber: nil, newNumber: 1, text: target)
            ]
            return PrismGitDiff(lines: rows, additions: 1, deletions: 0, isBinary: false, truncated: false)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            return PrismGitDiff(lines: [PrismGitDiffLine(kind: .note, oldNumber: nil, newNumber: nil,
                                                         text: L("Это не обычный файл — diff не показан.", "This is not a regular file — diff not shown."))],
                                additions: 0, deletions: 0, isBinary: false, truncated: false)
        }

        let limit = max(1, maxBytes)
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            return PrismGitDiff(lines: [PrismGitDiffLine(kind: .note, oldNumber: nil, newNumber: nil,
                                                         text: L("Не удалось прочитать файл.", "Couldn't read the file."))],
                                additions: 0, deletions: 0, isBinary: false, truncated: false)
        }
        defer { close(fd) }

        var data = Data()
        var truncated = false
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            let room = limit - data.count
            if room <= 0 {
                truncated = true
                break
            }
            if count > room {
                data.append(contentsOf: buffer[0..<room])
                truncated = true
                break
            }
            data.append(contentsOf: buffer[0..<count])
            if data.count >= limit {
                // Probe once more to distinguish an exact-size file from a
                // longer one without reading the rest of it.
                var probe: UInt8 = 0
                let extra = Darwin.read(fd, &probe, 1)
                if extra > 0 { truncated = true }
                break
            }
        }

        return untrackedData(data,truncated:truncated)
    }

    static func untrackedData(_ data:Data,truncated:Bool) -> PrismGitDiff {
        if data.prefix(8000).contains(0) {
            return PrismGitDiff(lines: [PrismGitDiffLine(kind: .binary, oldNumber: nil, newNumber: nil,
                                                         text: L("Двоичный файл — содержимое не показано", "Binary file — content not shown"))],
                                additions: 0, deletions: 0, isBinary: true, truncated: truncated)
        }

        let text = String(decoding: data, as: UTF8.self)
        var contents = text.components(separatedBy: "\n")
        if contents.last == "" { contents.removeLast() }
        if contents.isEmpty {
            return PrismGitDiff(lines: [PrismGitDiffLine(kind: .note, oldNumber: nil, newNumber: nil,
                                                         text: L("Пустой файл", "Empty file"))],
                                additions: 0, deletions: 0, isBinary: false, truncated: false)
        }

        var rows = [PrismGitDiffLine]()
        rows.reserveCapacity(contents.count + 2)
        rows.append(PrismGitDiffLine(kind: .hunkHeader, oldNumber: nil, newNumber: nil,
                                     text: "@@ -0,0 +1,\(contents.count) @@"))
        for (index, raw) in contents.enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            rows.append(PrismGitDiffLine(kind: .addition, oldNumber: nil, newNumber: index + 1, text: line))
        }
        if truncated {
            rows.append(PrismGitDiffLine(kind: .note, oldNumber: nil, newNumber: nil,
                                         text: L("Файл показан частично: превышен лимит.", "File is partially shown: limit exceeded.")))
        }
        return PrismGitDiff(lines: rows, additions: contents.count, deletions: 0,
                            isBinary: false, truncated: truncated)
    }
}
