import Foundation

// MARK: - Text format and codec

struct PrismTextFormat: Equatable, Sendable {
    enum LineEnding: String, Sendable, CaseIterable {
        case lf, crlf, cr

        var label: String {
            switch self {
            case .lf: return "LF"
            case .crlf: return "CRLF"
            case .cr: return "CR"
            }
        }
    }

    var lineEnding: LineEnding
    var hasBOM: Bool

    init(lineEnding: LineEnding = .lf, hasBOM: Bool = false) {
        self.lineEnding = lineEnding
        self.hasBOM = hasBOM
    }

    var label: String {
        (hasBOM ? "UTF-8 BOM" : "UTF-8") + " · " + lineEnding.label
    }

    static func dominantLineEnding(in data: Data) -> LineEnding {
        var crlf = 0, lf = 0, cr = 0
        var index = data.startIndex
        while index < data.endIndex {
            let byte = data[index]
            if byte == 13 {
                let next = data.index(after: index)
                if next < data.endIndex, data[next] == 10 {
                    crlf += 1
                    index = data.index(after: next)
                    continue
                }
                cr += 1
            } else if byte == 10 {
                lf += 1
            }
            index = data.index(after: index)
        }
        if crlf == 0 && cr == 0 { return .lf }
        if crlf >= lf && crlf >= cr { return .crlf }
        if cr > lf { return .cr }
        return .lf
    }
}

enum PrismTextCodec {
    static func decode(_ data: Data) throws -> (text: String, format: PrismTextFormat) {
        if data.contains(0) { throw PrismFileError.binaryFile }
        var payload = data
        var hasBOM = false
        if payload.count >= 3 {
            let bytes = [UInt8](payload.prefix(3))
            if bytes == [0xEF, 0xBB, 0xBF] {
                hasBOM = true
                payload = Data(payload.dropFirst(3))
            }
        }
        guard let raw = String(data: payload, encoding: .utf8) else { throw PrismFileError.invalidUTF8 }
        for scalar in raw.unicodeScalars {
            if scalar.value == 0 { throw PrismFileError.binaryFile }
            if scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t" {
                throw PrismFileError.binaryFile
            }
        }
        let format = PrismTextFormat(lineEnding: PrismTextFormat.dominantLineEnding(in: payload), hasBOM: hasBOM)
        let normalized: String
        if raw.contains("\r\n") || raw.contains("\r") {
            normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        } else {
            normalized = raw
        }
        return (normalized, format)
    }

    static func encode(_ text: String, format: PrismTextFormat, limit: Int) throws -> Data {
        for scalar in text.unicodeScalars {
            if scalar.value == 0 { throw PrismFileError.binaryFile }
            if scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t" {
                throw PrismFileError.binaryFile
            }
        }
        // Reject clearly oversized documents before allocating encoded copies.
        if text.utf8.count + (format.hasBOM ? 3 : 0) > limit {
            throw PrismFileError.tooLarge(limit: limit)
        }
        var body = text
        if body.contains("\r\n") || body.contains("\r") {
            body = body.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        }
        switch format.lineEnding {
        case .lf: break
        case .crlf: body = body.replacingOccurrences(of: "\n", with: "\r\n")
        case .cr: body = body.replacingOccurrences(of: "\n", with: "\r")
        }
        guard var data = body.data(using: .utf8) else { throw PrismFileError.invalidUTF8 }
        if format.hasBOM {
            data = Data([0xEF, 0xBB, 0xBF]) + data
        }
        guard data.count <= limit else { throw PrismFileError.tooLarge(limit: limit) }
        return data
    }
}

// MARK: - Syntax highlighting

enum PrismSyntaxKind: Equatable, Sendable {
    case keyword, type, string, number, comment
}

struct PrismSyntaxSpan: Equatable, Sendable {
    let range: NSRange
    let kind: PrismSyntaxKind
}

enum PrismSyntaxLanguage: String, Sendable, CaseIterable {
    case swift, javascript, typescript, python, rust, go, c, cpp, java, kotlin, ruby, shell
    case json, yaml, markdown, html, css, sql, plain

    init(path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": self = .swift
        case "js", "jsx", "mjs", "cjs": self = .javascript
        case "ts", "tsx": self = .typescript
        case "py", "pyi": self = .python
        case "rs": self = .rust
        case "go": self = .go
        case "c", "h": self = .c
        case "cc", "cpp", "cxx", "hpp", "hh", "hxx", "mm": self = .cpp
        case "m": self = .c
        case "java": self = .java
        case "kt", "kts": self = .kotlin
        case "rb", "rake", "gemspec": self = .ruby
        case "sh", "bash", "zsh", "fish": self = .shell
        case "json", "jsonc": self = .json
        case "yml", "yaml": self = .yaml
        case "md", "markdown", "mdx": self = .markdown
        case "html", "htm", "xml", "svg", "vue", "svelte": self = .html
        case "css", "scss", "less": self = .css
        case "sql": self = .sql
        default: self = .plain
        }
    }

    var lineComments: [String] {
        switch self {
        case .swift, .javascript, .typescript, .rust, .go, .c, .cpp, .java, .kotlin: return ["//"]
        case .python, .ruby, .shell, .yaml: return ["#"]
        case .sql: return ["--"]
        default: return []
        }
    }

    var blockComment: (open: String, close: String)? {
        switch self {
        case .swift, .javascript, .typescript, .rust, .go, .c, .cpp, .java, .kotlin, .css, .sql: return ("/*", "*/")
        case .html: return ("<!--", "-->")
        default: return nil
        }
    }

    var strings: [String] {
        switch self {
        case .javascript, .typescript: return ["`", "\"", "'"]
        case .go, .shell: return ["`", "\"", "'"]
        case .python: return ["\"\"\"", "'''", "\"", "'"]
        case .swift, .kotlin: return ["\"\"\"", "\""]
        case .rust: return ["\""]
        case .json: return ["\""]
        case .sql: return ["'"]
        case .html, .css, .java, .c, .cpp, .ruby, .yaml: return ["\"", "'"]
        default: return ["\"", "'"]
        }
    }

    var keywords: Set<String> {
        switch self {
        case .swift:
            return ["associatedtype", "actor", "any", "as", "async", "await", "borrowing", "break", "case", "catch", "class",
                    "consuming", "continue", "convenience", "default", "defer", "deinit", "do", "dynamic", "else", "enum",
                    "extension", "fallthrough", "false", "fileprivate", "final", "for", "func", "guard", "if", "import", "in",
                    "indirect", "infix", "init", "inout", "internal", "is", "isolated", "lazy", "let", "mutating", "nil",
                    "nonisolated", "nonmutating", "open", "operator", "optional", "override", "postfix", "prefix", "private",
                    "protocol", "public", "repeat", "required", "rethrows", "return", "self", "Self", "some", "static",
                    "struct", "subscript", "super", "switch", "throw", "throws", "true", "try", "typealias", "unowned", "var",
                    "weak", "where", "while"]
        case .javascript, .typescript:
            return ["abstract", "any", "as", "async", "await", "boolean", "break", "case", "catch", "class", "const", "continue",
                    "debugger", "declare", "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally",
                    "for", "from", "function", "get", "if", "implements", "import", "in", "infer", "instanceof", "interface", "is",
                    "keyof", "let", "namespace", "never", "new", "null", "number", "object", "of", "private", "protected", "public",
                    "readonly", "return", "set", "static", "string", "super", "switch", "symbol", "this", "throw", "true", "try",
                    "type", "typeof", "undefined", "unknown", "var", "void", "while", "with", "yield"]
        case .python:
            return ["False", "None", "True", "and", "as", "assert", "async", "await", "break", "case", "class", "continue", "def",
                    "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda",
                    "match", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield"]
        case .rust:
            return ["Self", "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false",
                    "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self",
                    "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while"]
        case .go:
            return ["break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "false", "for", "func",
                    "go", "goto", "if", "import", "interface", "map", "nil", "package", "range", "return", "select", "struct",
                    "switch", "true", "type", "var"]
        case .c, .cpp:
            return ["alignas", "alignof", "auto", "bool", "break", "case", "catch", "char", "class", "const", "constexpr", "continue",
                    "default", "delete", "do", "double", "else", "enum", "explicit", "extern", "false", "float", "for", "friend",
                    "goto", "if", "inline", "int", "long", "namespace", "new", "nullptr", "operator", "private", "protected",
                    "public", "return", "short", "signed", "sizeof", "static", "struct", "switch", "template", "this", "throw",
                    "true", "try", "typedef", "typename", "union", "unsigned", "using", "virtual", "void", "volatile", "while"]
        case .java, .kotlin:
            return ["abstract", "as", "break", "by", "case", "catch", "class", "companion", "const", "constructor", "continue",
                    "data", "default", "do", "else", "enum", "extends", "false", "final", "finally", "for", "fun", "if", "implements",
                    "import", "in", "init", "interface", "internal", "is", "lateinit", "new", "null", "object", "open", "override",
                    "package", "private", "protected", "public", "return", "static", "super", "suspend", "switch", "this", "throw",
                    "throws", "true", "try", "val", "var", "when", "while"]
        case .ruby:
            return ["alias", "and", "begin", "break", "case", "class", "def", "defined?", "do", "else", "elsif", "end", "ensure",
                    "false", "for", "if", "in", "module", "next", "nil", "not", "or", "redo", "rescue", "retry", "return", "self",
                    "super", "then", "true", "undef", "unless", "until", "when", "while", "yield"]
        case .shell:
            return ["case", "do", "done", "elif", "else", "esac", "export", "fi", "for", "function", "if", "in", "local", "return",
                    "then", "until", "while"]
        case .json:
            return ["true", "false", "null"]
        case .yaml:
            return ["true", "false", "null", "yes", "no"]
        case .sql:
            return ["and", "as", "asc", "by", "case", "create", "delete", "desc", "distinct", "drop", "else", "end", "false",
                    "from", "group", "having", "in", "insert", "into", "is", "join", "left", "like", "limit", "not", "null", "on",
                    "or", "order", "outer", "right", "select", "set", "table", "then", "true", "union", "update", "values", "when",
                    "where"]
        case .html, .css, .markdown, .plain:
            return []
        }
    }

    var types: Set<String> {
        switch self {
        case .swift:
            return ["Any", "Array", "Bool", "Character", "Data", "Date", "Dictionary", "Double", "Error", "Float", "Int", "Optional",
                    "Result", "Set", "String", "Task", "URL", "UUID", "Void", "CGFloat", "CGRect", "CGSize", "CGPoint", "NSColor",
                    "NSFont", "NSView", "NSTextView"]
        case .javascript, .typescript:
            return ["Array", "Boolean", "Date", "Error", "HTMLElement", "JSON", "Map", "Math", "Number", "Object", "Promise",
                    "Record", "RegExp", "Set", "String", "Symbol"]
        case .python:
            return ["Any", "Callable", "Dict", "Exception", "Iterable", "Iterator", "List", "Optional", "Tuple", "TypeError",
                    "Union", "ValueError", "bool", "bytes", "dict", "float", "int", "list", "object", "open", "print", "range",
                    "set", "str", "tuple", "type"]
        case .rust:
            return ["Box", "Option", "Result", "String", "Vec", "bool", "char", "f32", "f64", "i32", "i64", "str", "u8", "u32",
                    "u64", "usize"]
        case .go:
            return ["bool", "byte", "error", "float32", "float64", "int", "int32", "int64", "rune", "string", "uint", "uint32", "uint64"]
        case .c, .cpp:
            return ["bool", "char", "double", "float", "int", "int32_t", "int64_t", "long", "short", "size_t", "std", "string",
                    "uint32_t", "uint64_t", "unsigned", "vector", "void"]
        case .java, .kotlin:
            return ["Boolean", "Double", "Float", "Int", "List", "Long", "Map", "String", "Unit", "boolean", "double", "float",
                    "int", "long", "void"]
        default:
            return []
        }
    }
}

enum PrismSyntaxHighlighter {
    static func spans(in text: String, language: PrismSyntaxLanguage) -> [PrismSyntaxSpan] {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return [] }
        if language == .markdown { return markdownSpans(units) }
        let lineComments = language.lineComments
        let blockComment = language.blockComment
        let strings = language.strings.sorted { $0.utf16.count > $1.utf16.count }
        let keywords = language.keywords
        let types = language.types
        var result: [PrismSyntaxSpan] = []
        var i = 0
        let n = units.count

        func matches(_ pattern: String, at index: Int) -> Bool {
            let p = Array(pattern.utf16)
            guard index + p.count <= n else { return false }
            for k in 0..<p.count where units[index + k] != p[k] { return false }
            return true
        }

        while i < n {
            let c = units[i]

            // Line comments
            var matchedComment = false
            for prefix in lineComments where matches(prefix, at: i) {
                var end = i
                while end < n && units[end] != 10 && units[end] != 13 { end += 1 }
                if end > i { result.append(PrismSyntaxSpan(range: NSRange(location: i, length: end - i), kind: .comment)) }
                i = end
                matchedComment = true
                break
            }
            if matchedComment { continue }

            // Block comments
            if let blockComment, matches(blockComment.open, at: i) {
                let searchStart = i + blockComment.open.utf16.count
                var end = n
                var j = searchStart
                while j < n {
                    if matches(blockComment.close, at: j) {
                        end = j + blockComment.close.utf16.count
                        break
                    }
                    j += 1
                }
                result.append(PrismSyntaxSpan(range: NSRange(location: i, length: end - i), kind: .comment))
                i = end
                continue
            }

            // Strings
            var matchedString = false
            for delimiter in strings where matches(delimiter, at: i) {
                let delimiterLength = delimiter.utf16.count
                var j = i + delimiterLength
                var end = n
                while j < n {
                    let u = units[j]
                    if u == 92 && delimiterLength == 1 { // backslash escape in single-line strings
                        j = min(n, j + 2)
                        continue
                    }
                    if matches(delimiter, at: j) {
                        end = j + delimiterLength
                        break
                    }
                    if delimiterLength == 1 && (u == 10 || u == 13) {
                        end = j
                        break
                    }
                    j += 1
                }
                if end > i {
                    result.append(PrismSyntaxSpan(range: NSRange(location: i, length: end - i), kind: .string))
                }
                i = max(i + 1, end)
                matchedString = true
                break
            }
            if matchedString { continue }

            // Numbers
            if c >= 48 && c <= 57 {
                var end = i + 1
                while end < n {
                    let u = units[end]
                    let digit = u >= 48 && u <= 57
                    let alpha = (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95
                    let dotWithDigit = u == 46 && end + 1 < n && units[end + 1] >= 48 && units[end + 1] <= 57
                    if digit || alpha || dotWithDigit { end += 1 } else { break }
                }
                result.append(PrismSyntaxSpan(range: NSRange(location: i, length: end - i), kind: .number))
                i = end
                continue
            }

            // Identifiers
            if isIdentifierStart(c) {
                var end = i + 1
                while end < n && isIdentifierContinue(units[end]) { end += 1 }
                if c < 128, units[i..<end].allSatisfy({ $0 < 128 }) {
                    let word = String(decoding: units[i..<end].map { UInt8($0) }, as: UTF8.self)
                    if keywords.contains(word) {
                        result.append(PrismSyntaxSpan(range: NSRange(location: i, length: end - i), kind: .keyword))
                    } else if types.contains(word) {
                        result.append(PrismSyntaxSpan(range: NSRange(location: i, length: end - i), kind: .type))
                    }
                }
                i = end
                continue
            }

            i += 1
        }
        return result
    }

    private static func isIdentifierStart(_ unit: UInt16) -> Bool {
        (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == 95 || unit >= 128
    }

    private static func isIdentifierContinue(_ unit: UInt16) -> Bool {
        isIdentifierStart(unit) || (unit >= 48 && unit <= 57)
    }

    private static func markdownSpans(_ units: [UInt16]) -> [PrismSyntaxSpan] {
        var result: [PrismSyntaxSpan] = []
        let n = units.count
        var lineStart = 0
        var inFence = false
        while lineStart <= n {
            var lineEnd = lineStart
            while lineEnd < n && units[lineEnd] != 10 && units[lineEnd] != 13 { lineEnd += 1 }
            var first = lineStart
            while first < lineEnd && (units[first] == 32 || units[first] == 9) { first += 1 }
            let length = lineEnd - first
            if length > 0 {
                let startsFence = length >= 3 && ((units[first] == 96 && units[first + 1] == 96 && units[first + 2] == 96)
                    || (units[first] == 126 && units[first + 1] == 126 && units[first + 2] == 126))
                if startsFence {
                    result.append(PrismSyntaxSpan(range: NSRange(location: first, length: length), kind: .keyword))
                    inFence.toggle()
                } else if inFence {
                    result.append(PrismSyntaxSpan(range: NSRange(location: first, length: length), kind: .string))
                } else if units[first] == 35 { // '#'
                    result.append(PrismSyntaxSpan(range: NSRange(location: first, length: length), kind: .keyword))
                } else {
                    var i = first
                    while i < lineEnd {
                        if units[i] == 96 { // inline code
                            var j = i + 1
                            while j < lineEnd && units[j] != 96 { j += 1 }
                            if j < lineEnd {
                                result.append(PrismSyntaxSpan(range: NSRange(location: i, length: j - i + 1), kind: .string))
                                i = j + 1
                                continue
                            }
                        }
                        i += 1
                    }
                }
            }
            if lineEnd >= n { break }
            lineStart = lineEnd + 1
            if lineStart == n { break }
        }
        return result
    }
}

// MARK: - Line numbers and cursor position

// TextKit uses UTF-16 offsets, including both halves of a surrogate pair.
// The editor normalizes line endings to LF when loading a document.
struct PrismLineIndex {
    private(set) var length = 0
    private var starts = [0]
    var count: Int { starts.count }

    mutating func reset(_ text: NSString) {
        length = text.length
        starts.removeAll(keepingCapacity:starts.capacity <= max(4096,length * 2))
        starts.append(0)
        guard length > 0 else { return }
        // Avoid sending an Objective-C message for every code unit.
        withUnsafeTemporaryAllocation(of: UniChar.self, capacity: 2048) { chunk in
            for base in stride(from: 0, to: length, by: chunk.count) {
                let n = min(length - base,chunk.count)
                text.getCharacters(chunk.baseAddress!, range: NSRange(location: base, length: n))
                for i in 0..<n where chunk[i] == 10 { starts.append(base + i + 1) }
            }
        }
    }

    func position(_ location: Int) -> (line: Int, column: Int) {
        let offset = min(max(0, location), length)
        var lo = 0
        var hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return (lo + 1, offset - starts[lo] + 1)
    }

    func numberAtLineStart(_ location: Int) -> Int? {
        guard location >= 0, location <= length else { return nil }
        let pos = position(location)
        return pos.column == 1 ? pos.line : nil
    }
}
