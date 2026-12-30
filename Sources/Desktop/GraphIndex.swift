import Foundation

/// A bounded, read-only metadata index of one local code repository.
struct GraphIndex: Sendable {
    struct Entry: Sendable {
        let path: String
        let symbols: [String]
        let dependencies: [String]
        let summary: String
        let lines: Int
    }

    let files: [Entry]
    let truncated: Bool

    private let rootPath: String
    private let stamps: [String: FileStamp]

    private static let maxFiles = 1_500
    private static let maxDirectories = 3_000
    private static let maxVisitedEntries = 12_000
    private static let maxDirectoryDepth = 20
    private static let maxFileBytes = 384 * 1_024
    private static let maxSymbols = 48
    private static let maxDependencies = 64
    private static let maxSummaryLength = 220

    private struct ScanFailure: Error {}

    private struct FileStamp: Sendable, Equatable {
        let device: Int64
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        init(_ info: stat) {
            device = Int64(info.st_dev)
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
            modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
            changedSeconds = Int64(info.st_ctimespec.tv_sec)
            changedNanoseconds = Int64(info.st_ctimespec.tv_nsec)
        }
    }

    fileprivate enum SourceLanguage: Sendable {
        case python
        case blood
        case swift
        case javascript
        case markup
        case css
        case rust
        case go
        case c
        case ruby
        case php
        case jvm
        case shell

        init?(path: String) {
            let ext = (path as NSString).pathExtension.lowercased()
            switch ext {
            case "py", "pyi", "pyw":
                self = .python
            case "blood":
                self = .blood
            case "swift":
                self = .swift
            case "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts":
                self = .javascript
            case "html", "htm", "vue", "svelte":
                self = .markup
            case "css", "scss", "sass", "less":
                self = .css
            case "rs":
                self = .rust
            case "go":
                self = .go
            case "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "hxx", "m", "mm":
                self = .c
            case "rb":
                self = .ruby
            case "php":
                self = .php
            case "java", "kt", "kts", "cs":
                self = .jvm
            case "sh", "bash", "zsh", "fish":
                self = .shell
            default:
                return nil
            }
        }
    }

    private struct Candidate: Sendable {
        let path: String
        let stamp: FileStamp
        let language: SourceLanguage
    }

    private struct Discovery: Sendable {
        let candidates: [Candidate]
        let truncated: Bool
    }

    fileprivate struct Analysis {
        let symbols: [String]
        let dependencies: [String]
        let summary: String
        let truncated: Bool
    }

    static func scan(root: URL, previous: GraphIndex? = nil) throws -> GraphIndex {
        try Task.checkCancellation()

        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        var rootInfo = stat()
        guard stat(resolvedRoot.path, &rootInfo) == 0,
              rootInfo.st_mode & S_IFMT == S_IFDIR,
              FileManager.default.isReadableFile(atPath: resolvedRoot.path)
        else {
            throw ScanFailure()
        }

        let discovery = try discover(root: resolvedRoot)
        guard !discovery.candidates.isEmpty else {
            return GraphIndex(files: [], truncated: discovery.truncated, rootPath: resolvedRoot.path, stamps: [:])
        }

        let candidates = discovery.candidates.sorted { $0.path < $1.path }
        let resolver = Resolver(paths: candidates.map(\.path))
        // Adding or deleting a file can resolve an import in an untouched file.
        let previousMatchesRoot = previous?.rootPath == resolvedRoot.path &&
            previous?.stamps.count == candidates.count &&
            candidates.allSatisfy { previous?.stamps[$0.path] != nil }
        var previousEntries: [String: Entry] = [:]
        if previousMatchesRoot, let previous {
            for entry in previous.files {
                previousEntries[entry.path] = entry
            }
        }

        var entriesByPath: [String: Entry] = [:]
        var stamps: [String: FileStamp] = [:]
        var truncated = discovery.truncated

        for candidate in candidates {
            try Task.checkCancellation()
            if previousMatchesRoot,
               let old = previousEntries[candidate.path],
               previous?.stamps[candidate.path] == candidate.stamp {
                entriesByPath[candidate.path] = old
                stamps[candidate.path] = candidate.stamp
                continue
            }

            guard candidate.stamp.size >= 0, candidate.stamp.size <= Int64(maxFileBytes) else {
                truncated = true
                continue
            }
            guard let (data, grew) = try? GraphSource.readBytes(
                resolvedRoot: resolvedRoot, path: candidate.path, limit: maxFileBytes
            ) else { continue }
            guard !grew else {
                truncated = true
                continue
            }
            guard !isBinary(data), let text = String(data: data, encoding: .utf8) else { continue }

            let analysis = analyze(text: text, language: candidate.language, path: candidate.path, resolver: resolver)
            let dependencies = Array(Set(analysis.dependencies).filter { $0 != candidate.path }).sorted()
            let limitedDependencies = Array(dependencies.prefix(maxDependencies))
            if analysis.truncated || dependencies.count > maxDependencies {
                truncated = true
            }
            entriesByPath[candidate.path] = Entry(
                path: candidate.path,
                symbols: analysis.symbols,
                dependencies: limitedDependencies,
                summary: analysis.summary,
                lines: lineCount(data)
            )
            stamps[candidate.path] = candidate.stamp
        }

        let indexedPaths = Set(entriesByPath.keys)
        var files: [Entry] = []
        files.reserveCapacity(entriesByPath.count)
        for path in entriesByPath.keys.sorted() {
            guard let entry = entriesByPath[path] else { continue }
            let filtered = entry.dependencies.filter { indexedPaths.contains($0) && $0 != path }.sorted()
            if filtered.count > maxDependencies {
                truncated = true
            }
            files.append(Entry(
                path: entry.path,
                symbols: entry.symbols,
                dependencies: Array(filtered.prefix(maxDependencies)),
                summary: entry.summary,
                lines: entry.lines
            ))
        }

        return GraphIndex(
            files: files,
            truncated: truncated,
            rootPath: resolvedRoot.path,
            stamps: stamps.filter { indexedPaths.contains($0.key) }
        )
    }

    private static func discover(root: URL) throws -> Discovery {
        var candidates: [Candidate] = []
        var stack: [String] = [""]
        var directories = 0
        var visitedEntries = 0
        var truncated = false

        while let directory = stack.popLast() {
            try Task.checkCancellation()
            if directories >= maxDirectories {
                truncated = true
                break
            }
            directories += 1

            let directoryURL = url(root: root, relative: directory, directory: true)
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path).sorted()
            } catch {
                if directory.isEmpty { throw error }
                continue
            }

            var childDirectories: [String] = []
            for name in names {
                try Task.checkCancellation()
                if visitedEntries >= maxVisitedEntries {
                    truncated = true
                    break
                }
                visitedEntries += 1
                guard isSafeComponent(name), !name.hasPrefix(".") else { continue }

                let relative = directory.isEmpty ? name : directory + "/" + name
                let fileURL = directoryURL.appendingPathComponent(name)
                var info = stat()
                guard lstat(fileURL.path, &info) == 0 else { continue }

                let kind = info.st_mode & S_IFMT
                if kind == S_IFLNK { continue }
                if kind == S_IFDIR {
                    guard !isIgnoredDirectory(name) else { continue }
                    let depth = relative.split(separator: "/", omittingEmptySubsequences: true).count
                    if depth > maxDirectoryDepth {
                        truncated = true
                        continue
                    }
                    childDirectories.append(relative)
                    continue
                }
                guard kind == S_IFREG,
                      !isSecretFile(name),
                      let language = SourceLanguage(path: relative)
                else { continue }
                if candidates.count >= maxFiles {
                    truncated = true
                    break
                }
                candidates.append(Candidate(path: relative, stamp: FileStamp(info), language: language))
            }

            if truncated && (visitedEntries >= maxVisitedEntries || candidates.count >= maxFiles) {
                break
            }
            for child in childDirectories.reversed() {
                stack.append(child)
            }
        }

        return Discovery(candidates: candidates, truncated: truncated)
    }

    private static func url(root: URL, relative: String, directory: Bool) -> URL {
        guard !relative.isEmpty else { return root }
        var result = root
        let components = relative.split(separator: "/")
        for (index, component) in components.enumerated() {
            result = result.appendingPathComponent(
                String(component),
                isDirectory: directory && index == components.count - 1
            )
        }
        return result
    }

    private static func isSafeComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255 else { return false }
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\\" || scalar == "/" {
                return false
            }
        }
        return true
    }

    private static func isIgnoredDirectory(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasSuffix(".egg-info") { return true }
        return [
            "node_modules", "bower_components", "jspm_packages", "vendor", "vendors",
            "pods", "carthage", "deriveddata", "sourcepackages", "build", "builds", "dist",
            "out", "target", "coverage", "__pycache__", "site-packages", "venv",
            "deps", "third_party", "third-party", "__macosx", "secrets", "secret", "credentials"
        ].contains(lower)
    }

    private static func isSecretFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        if [
            "pem", "key", "p12", "pfx", "jks", "keystore", "mobileprovision",
            "provisionprofile", "cer", "crt", "der", "gpg", "asc"
        ].contains(ext) {
            return true
        }
        let markers = ["secret", "credential", "privatekey", "private_key", "private-key"]
        if markers.contains(where: { lower.contains($0) }) { return true }
        return lower.hasPrefix("id_rsa") || lower.hasPrefix("id_ecdsa") || lower.hasPrefix("id_ed25519")
    }

    private static func isBinary(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        if data.contains(UInt8(0)) { return true }
        let sample = data.prefix(8_192)
        var controls = 0
        for byte in sample {
            if byte < 0x09 || (byte > 0x0D && byte < 0x20) || byte == 0x7F {
                controls += 1
            }
        }
        return controls * 10 > sample.count
    }

    private static func lineCount(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        var count = 0
        for byte in data where byte == 0x0A {
            count += 1
        }
        if data.last != 0x0A { count += 1 }
        return count
    }
}

// MARK: - Parsing

private extension GraphIndex {
    static func analyze(text: String, language: SourceLanguage, path: String, resolver: Resolver) -> Analysis {
        let symbols = limitedSymbols(extractSymbols(text, language: language))
        let dependencies = extractDependencies(text, language: language, path: path, resolver: resolver)
        let summary = extractSummary(text, language: language)
        return Analysis(
            symbols: symbols.values,
            dependencies: dependencies.values,
            summary: summary,
            truncated: symbols.truncated || dependencies.truncated
        )
    }

    struct LimitedValues {
        let values: [String]
        let truncated: Bool
    }

    static func limitedSymbols(_ values: [String]) -> LimitedValues {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where !value.isEmpty {
            if seen.insert(value).inserted {
                result.append(value)
            }
        }
        return LimitedValues(values: Array(result.prefix(maxSymbols)), truncated: result.count > maxSymbols)
    }

    static func limitedDependencies(_ values: [String], excluding path: String) -> LimitedValues {
        let unique = Array(Set(values).filter { !$0.isEmpty && $0 != path }).sorted()
        return LimitedValues(values: Array(unique.prefix(maxDependencies)), truncated: unique.count > maxDependencies)
    }

    static func extractSymbols(_ text: String, language: SourceLanguage) -> [String] {
        switch language {
        case .python:
            return captures(#"(?m)^[ \t]*(?:async[ \t]+)?def[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#, in: text)
                + captures(#"(?m)^[ \t]*class[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#, in: text)
        case .blood:
            return captures(
                #"(?m)^[ \t]*(?:(?:pub|priv)[ \t]+)*(?:fn|struct|enum|trait|impl|const|type|namespace)[ \t]+([A-Za-z_][A-Za-z0-9_.]*)"#,
                in: text
            ) + captures(#"(?m)^[ \t]*test[ \t]+"([^"]+)""#, in: text)
        case .swift:
            let declarations = captures(
                #"(?m)^[ \t]*(?:(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|nonmutating|convenience|required|indirect|nonisolated|package)[ \t]+)*(?:func|struct|class|enum|actor|protocol|typealias)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#,
                in: text
            )
            let extensions = captures(
                #"(?m)^[ \t]*(?:(?:public|private|fileprivate|internal|open)[ \t]+)*extension[ \t]+([A-Za-z_][A-Za-z0-9_.]*)"#,
                in: text
            )
            return declarations + extensions
        case .javascript:
            return captures(
                #"(?m)^[ \t]*(?:export[ \t]+(?:default[ \t]+)?)?(?:declare[ \t]+)?(?:async[ \t]+)?(?:function[ \t]*\*?[ \t]*|class[ \t]+|interface[ \t]+|type[ \t]+|enum[ \t]+|namespace[ \t]+|const[ \t]+|let[ \t]+|var[ \t]+)([A-Za-z_$][A-Za-z0-9_$]*)"#,
                in: text
            )
        case .markup:
            var values = captures(#"\bid[ \t]*=[ \t]*["']([A-Za-z_][A-Za-z0-9_.-]*)["']"#, in: text)
            values += captures(
                #"(?m)^[ \t]*(?:export[ \t]+(?:default[ \t]+)?)?(?:async[ \t]+)?(?:function[ \t]*\*?[ \t]*|class[ \t]+|interface[ \t]+|type[ \t]+|enum[ \t]+|const[ \t]+|let[ \t]+|var[ \t]+)([A-Za-z_$][A-Za-z0-9_$]*)"#,
                in: text
            )
            return values
        case .css:
            return captures(#"@(?:keyframes|mixin|function)[ \t]+([A-Za-z_][A-Za-z0-9_-]*)"#, in: text)
                + captures(#"(?m)^[ \t]*(--[A-Za-z0-9_-]+)[ \t]*:"#, in: text)
        case .rust:
            let declarations = captures(
                #"(?m)^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?(?:async[ \t]+)?(?:unsafe[ \t]+)?(?:extern[ \t]+"[^"]*"[ \t]+)?(?:const[ \t]+)?(?:fn|struct|enum|trait|type|mod|static)[ \t]+(?:mut[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)"#,
                in: text
            )
            let implementations = captures(
                #"(?m)^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?impl(?:<[^>]*>)?[ \t]+(?:[A-Za-z_][A-Za-z0-9_:]*[ \t]+for[ \t]+)?([A-Za-z_][A-Za-z0-9_:]*)"#,
                in: text
            )
            return declarations + implementations
        case .go:
            return captures(
                #"(?m)^[ \t]*(?:func[ \t]+(?:\([^)]*\)[ \t]*)?|type[ \t]+|var[ \t]+|const[ \t]+)([A-Za-z_][A-Za-z0-9_]*)"#,
                in: text
            )
        case .c:
            return captures(#"(?m)^[ \t]*(?:typedef[ \t]+)?(?:struct|class|enum|namespace|union)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#, in: text)
                + captures(#"(?m)^[ \t]*#[ \t]*define[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#, in: text)
        case .ruby:
            return captures(#"(?m)^[ \t]*(?:def|class|module)[ \t]+([A-Za-z_][A-Za-z0-9_!?=.]*)"#, in: text)
        case .php:
            return captures(#"(?m)^[ \t]*(?:(?:public|private|protected|static|abstract|final)[ \t]+)*(?:function|class|interface|trait|enum)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#, in: text)
        case .jvm:
            return captures(#"(?m)^[ \t]*(?:(?:public|private|protected|internal|static|final|abstract|open|sealed|data)[ \t]+)*(?:class|interface|enum|record|object|fun|func)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#, in: text)
        case .shell:
            return captures(#"(?m)^[ \t]*(?:function[ \t]+)?([A-Za-z_][A-Za-z0-9_-]*)[ \t]*\(\)"#, in: text)
        }
    }

    static func extractDependencies(_ text: String, language: SourceLanguage, path: String, resolver: Resolver) -> LimitedValues {
        var values: [String] = []
        switch language {
        case .python:
            values += pythonDependencies(text, path: path, resolver: resolver)
        case .blood:
            values += bloodDependencies(text, path: path, resolver: resolver)
        case .swift:
            for module in captures(
                #"(?m)^[ \t]*(?:@testable[ \t]+)?import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?([A-Za-z_][A-Za-z0-9_.]*)"#,
                in: text
            ) {
                if let resolved = resolver.resolveSwift(module: module, from: path) {
                    values.append(resolved)
                }
            }
        case .javascript:
            values += webDependencies(text, path: path, resolver: resolver)
        case .markup:
            values += webDependencies(text, path: path, resolver: resolver)
            values += markupDependencies(text, path: path, resolver: resolver)
        case .css:
            values += cssDependencies(text, path: path, resolver: resolver)
        case .rust:
            values += rustDependencies(text, path: path, resolver: resolver)
        case .go:
            values += goDependencies(text, path: path, resolver: resolver)
        case .c:
            values += cDependencies(text, path: path, resolver: resolver)
        case .ruby:
            values += rubyDependencies(text, path: path, resolver: resolver)
        case .php:
            values += phpDependencies(text, path: path, resolver: resolver)
        case .jvm:
            values += jvmDependencies(text, path: path, resolver: resolver)
        case .shell:
            values += shellDependencies(text, path: path, resolver: resolver)
        }
        return limitedDependencies(values, excluding: path)
    }
}

// MARK: - Dependency resolution

private extension GraphIndex {
    struct Resolver {
        let paths: Set<String>
        let sortedPaths: [String]
        let byStem: [String: [String]]
        let suffixIndex: [String: [String]]

        init(paths: [String]) {
            self.paths = Set(paths)
            self.sortedPaths = paths.sorted()
            var stems: [String: [String]] = [:]
            var suffixes: [String: [String]] = [:]
            for path in paths {
                let last = path.split(separator: "/").last.map(String.init) ?? path
                let stem = (last as NSString).deletingPathExtension
                stems[stem, default: []].append(path)
                let components = path.split(separator: "/").map(String.init)
                for index in components.indices {
                    let suffix = components[index...].joined(separator: "/")
                    suffixes[suffix, default: []].append(path)
                }
            }
            self.byStem = stems.mapValues { $0.sorted() }
            self.suffixIndex = suffixes.mapValues { $0.sorted() }
        }

        func normalize(_ path: String) -> String? {
            var components: [String] = []
            for raw in path.split(separator: "/", omittingEmptySubsequences: true) {
                let component = String(raw)
                if component == "." { continue }
                if component == ".." {
                    guard !components.isEmpty else { return nil }
                    components.removeLast()
                    continue
                }
                guard GraphIndex.isSafeComponent(component) else { return nil }
                components.append(component)
            }
            return components.joined(separator: "/")
        }

        func firstExisting(_ candidates: [String]) -> String? {
            for candidate in candidates where paths.contains(candidate) {
                return candidate
            }
            return nil
        }

        func suffixMatches(_ candidates: [String]) -> String? {
            for candidate in candidates {
                if let matches = suffixIndex[candidate], matches.count == 1 {
                    return matches[0]
                }
            }
            return nil
        }

        func relativeBase(from source: String, specifier: String) -> String? {
            let sourceDirectory = source.split(separator: "/").dropLast().joined(separator: "/")
            if specifier.hasPrefix("/") {
                return normalize(String(specifier.dropFirst()))
            }
            let combined = sourceDirectory.isEmpty ? specifier : sourceDirectory + "/" + specifier
            return normalize(combined)
        }

        func resolveFile(_ base: String, extensions: [String]) -> String? {
            if paths.contains(base) { return base }
            for ext in extensions {
                let candidate = base + "." + ext
                if paths.contains(candidate) { return candidate }
            }
            return nil
        }

        func resolveWebFile(_ base: String) -> String? {
            if paths.contains(base) { return base }
            let ext = (base as NSString).pathExtension.lowercased()
            let stem = (base as NSString).deletingPathExtension
            let webExtensions = ["ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts", "vue", "svelte", "css", "scss", "sass", "less"]
            if !ext.isEmpty {
                var alternatives: [String] = []
                switch ext {
                case "js": alternatives = ["ts", "tsx", "js", "jsx", "mts", "cts", "mjs", "cjs"]
                case "jsx": alternatives = ["tsx", "jsx", "ts", "js"]
                case "mjs": alternatives = ["mts", "mjs", "ts", "js"]
                case "cjs": alternatives = ["cts", "cjs", "ts", "js"]
                default: alternatives = webExtensions
                }
                for candidateExt in alternatives {
                    let candidate = stem + "." + candidateExt
                    if paths.contains(candidate) { return candidate }
                }
            }
            for candidateExt in webExtensions {
                let candidate = base + "." + candidateExt
                if paths.contains(candidate) { return candidate }
            }
            for candidateExt in webExtensions {
                let candidate = base + "/index." + candidateExt
                if paths.contains(candidate) { return candidate }
            }
            return nil
        }

        func resolveWeb(from source: String, specifier raw: String) -> String? {
            var specifier = raw
            if let hash = specifier.firstIndex(of: "#") {
                specifier = String(specifier[..<hash])
            }
            if let query = specifier.firstIndex(of: "?") {
                specifier = String(specifier[..<query])
            }
            guard !specifier.isEmpty,
                  !specifier.hasPrefix("//"),
                  specifier.hasPrefix("./") || specifier.hasPrefix("../") || specifier.hasPrefix("/"),
                  !specifier.contains("://"),
                  let base = relativeBase(from: source, specifier: specifier)
            else { return nil }
            return resolveWebFile(base)
        }

        func resolveSwift(module: String, from source: String) -> String? {
            guard !module.isEmpty else { return nil }
            let sourceDirectory = source.split(separator: "/").dropLast().joined(separator: "/")
            if !module.contains(".") {
                let sameDirectory = sourceDirectory.isEmpty ? module + ".swift" : sourceDirectory + "/" + module + ".swift"
                if paths.contains(sameDirectory) { return sameDirectory }
                let matches = (byStem[module] ?? []).filter { $0.hasSuffix(".swift") }
                if matches.count == 1 { return matches.first }
            } else {
                let path = module.replacingOccurrences(of: ".", with: "/") + ".swift"
                if let matches = suffixIndex[path], matches.count == 1 { return matches[0] }
                if let leaf = module.split(separator: ".").last.map(String.init),
                   let leafMatches = byStem[leaf]?.filter({ $0.hasSuffix(".swift") }),
                   leafMatches.count == 1 {
                    return leafMatches[0]
                }
            }
            return nil
        }

        func resolvePythonFile(_ base: String) -> String? {
            guard !base.isEmpty else { return nil }
            let direct = [base + ".py", base + ".pyi", base + "/__init__.py", base + "/__init__.pyi"]
            if let found = firstExisting(direct) { return found }
            return suffixMatches(direct)
        }

        func resolvePythonBase(_ base: String, names: [String]) -> [String] {
            if let moduleFile = resolvePythonFile(base) {
                let isPackage = moduleFile.hasSuffix("/__init__.py") || moduleFile.hasSuffix("/__init__.pyi")
                if isPackage {
                    let children = names.compactMap { name in
                        resolvePythonFile(base.isEmpty ? name : base + "/" + name)
                    }
                    if !children.isEmpty { return children }
                }
                return [moduleFile]
            }
            guard !base.isEmpty else { return [] }
            return names.compactMap { resolvePythonFile(base + "/" + $0) }
        }

        func resolvePythonRelative(from source: String, dots: Int, module: String, names: [String]) -> [String] {
            var components = source.split(separator: "/").dropLast().map(String.init)
            if dots > 1 {
                let removal = dots - 1
                guard components.count >= removal else { return [] }
                components.removeLast(removal)
            }
            let moduleComponents = module.isEmpty ? [] : module.split(separator: ".").map(String.init)
            let base = (components + moduleComponents).joined(separator: "/")
            return resolvePythonBase(base, names: names)
        }

        func resolveRustMod(from source: String, name: String) -> String? {
            let directory = rustModuleDirectory(from: source)
            let base = directory.isEmpty ? name : directory + "/" + name
            return firstExisting([base + ".rs", base + "/mod.rs"])
        }

        func rustModuleDirectory(from source: String) -> String {
            var components = source.split(separator: "/").map(String.init)
            guard let filename = components.popLast() else { return "" }
            if filename == "main.rs" || filename == "lib.rs" || filename == "mod.rs" {
                return components.joined(separator: "/")
            }
            let stem = (filename as NSString).deletingPathExtension
            if components.isEmpty { return stem }
            return components.joined(separator: "/") + "/" + stem
        }

        func resolveRustUse(from source: String, path: String) -> String? {
            var components = path.split(separator: "::").map(String.init).filter { $0 != "*" }
            guard let first = components.first else { return nil }
            var prefix: [String]
            switch first {
            case "crate":
                components.removeFirst()
                prefix = crateRoot(from: source)
            case "self":
                components.removeFirst()
                prefix = rustModuleDirectory(from: source).split(separator: "/").map(String.init)
            case "super":
                components.removeFirst()
                var directory = rustModuleDirectory(from: source).split(separator: "/").map(String.init)
                guard !directory.isEmpty else { return nil }
                directory.removeLast()
                prefix = directory
            default:
                return nil
            }
            guard !components.isEmpty else { return nil }
            let full = prefix + components
            guard !full.isEmpty else { return nil }
            for length in stride(from: full.count, through: 1, by: -1) {
                let base = full.prefix(length).joined(separator: "/")
                if paths.contains(base + ".rs") { return base + ".rs" }
                if paths.contains(base + "/mod.rs") { return base + "/mod.rs" }
            }
            return nil
        }

        func crateRoot(from source: String) -> [String] {
            let components = source.split(separator: "/").map(String.init)
            if let index = components.lastIndex(of: "src") {
                return Array(components[0...index])
            }
            return []
        }

        func resolveBloodModule(from source: String, module: String) -> String? {
            let normalized = module.replacingOccurrences(of: "::", with: "/").replacingOccurrences(of: ".", with: "/")
            guard !normalized.isEmpty else { return nil }
            let sourceDirectory = source.split(separator: "/").dropLast().joined(separator: "/")
            let sameDirectory = sourceDirectory.isEmpty ? normalized + ".blood" : sourceDirectory + "/" + normalized + ".blood"
            let leaf = normalized.split(separator: "/").last.map(String.init) ?? normalized
            let sameLeaf = sourceDirectory.isEmpty ? leaf + ".blood" : sourceDirectory + "/" + leaf + ".blood"
            let rootCandidate = normalized + ".blood"
            return firstExisting([sameDirectory, sameLeaf, rootCandidate])
                ?? suffixMatches([normalized + ".blood", leaf + ".blood"])
        }

        func resolveGo(package: String, from source: String) -> [String] {
            if package.hasPrefix(".") {
                guard let base = relativeBase(from: source, specifier: package) else { return [] }
                return sortedPaths.filter { path in
                    let directory = path.split(separator: "/").dropLast().joined(separator: "/")
                    return directory == base
                }
            }
            let target = package.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !target.isEmpty else { return [] }
            var matchingDirectories = Set<String>()
            for path in sortedPaths {
                let components = path.split(separator: "/").map(String.init)
                guard components.count > 1 else { continue }
                let directoryComponents = Array(components.dropLast())
                let targetComponents = target.split(separator: "/").map(String.init)
                guard directoryComponents.count >= targetComponents.count else { continue }
                if Array(directoryComponents.suffix(targetComponents.count)) == targetComponents {
                    matchingDirectories.insert(directoryComponents.joined(separator: "/"))
                }
            }
            guard matchingDirectories.count == 1, let directory = matchingDirectories.first else { return [] }
            return sortedPaths.filter { path in
                path.split(separator: "/").dropLast().joined(separator: "/") == directory
            }
        }
    }
}

// MARK: - Language dependency parsers

private extension GraphIndex {
    static func pythonDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        let lines = text.components(separatedBy: "\n")
        var result: [String] = []
        var triple: String?
        var index = 0

        while index < lines.count {
            let rawLine = lines[index]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if let delimiter = triple {
                if trimmed.contains(delimiter) { triple = nil }
                index += 1
                continue
            }
            if let delimiter = pythonDocstringDelimiter(trimmed) {
                let occurrences = trimmed.components(separatedBy: delimiter).count - 1
                if occurrences % 2 == 1 { triple = delimiter }
                index += 1
                continue
            }

            let code = pythonWithoutComment(rawLine)
            let tokens = code.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = tokens.first else {
                index += 1
                continue
            }

            if first == "from", tokens.count >= 4, tokens[2] == "import" {
                let moduleToken = String(tokens[1])
                var dots = 0
                var module = ""
                for character in moduleToken {
                    if character == ".", module.isEmpty {
                        dots += 1
                    } else {
                        module.append(character)
                    }
                }
                var namesText = tokens.dropFirst(3).joined(separator: " ")
                var balance = namesText.components(separatedBy: "(").count - namesText.components(separatedBy: ")").count
                while balance > 0, index + 1 < lines.count {
                    index += 1
                    let continuation = pythonWithoutComment(lines[index])
                    namesText += " " + continuation
                    balance = namesText.components(separatedBy: "(").count - namesText.components(separatedBy: ")").count
                }
                let names = pythonImportedNames(namesText)
                if dots > 0 {
                    result += resolver.resolvePythonRelative(from: path, dots: dots, module: module, names: names)
                } else {
                    let base = module.split(separator: ".").joined(separator: "/")
                    result += resolver.resolvePythonBase(base, names: names)
                }
            } else if first == "import" {
                let imports = tokens.dropFirst().joined(separator: " ")
                for item in imports.components(separatedBy: ",") {
                    let moduleToken = item.trimmingCharacters(in: .whitespaces)
                        .split(whereSeparator: { $0 == " " || $0 == "\t" })
                        .first.map(String.init) ?? ""
                    guard !moduleToken.isEmpty else { continue }
                    let base = moduleToken.split(separator: ".").joined(separator: "/")
                    result += resolver.resolvePythonBase(base, names: [])
                }
            }
            index += 1
        }
        return result
    }

    static func pythonDocstringDelimiter(_ trimmed: String) -> String? {
        var index = trimmed.startIndex
        while index < trimmed.endIndex, "rRuUbBfF".contains(trimmed[index]) {
            index = trimmed.index(after: index)
        }
        let remainder = trimmed[index...]
        if remainder.hasPrefix("\"\"\"") { return "\"\"\"" }
        if remainder.hasPrefix("'''") { return "'''" }
        return nil
    }

    static func pythonWithoutComment(_ line: String) -> String {
        var quote: Character?
        var escaped = false
        var result = ""
        for character in line {
            if let current = quote {
                result.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == current {
                    quote = nil
                }
            } else if character == "#" {
                break
            } else {
                if character == "'" || character == "\"" { quote = character }
                result.append(character)
            }
        }
        return result
    }

    static func pythonImportedNames(_ raw: String) -> [String] {
        var names: [String] = []
        for part in raw.components(separatedBy: ",") {
            var item = part.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n()"))
            if let alias = item.range(of: " as ") {
                item = String(item[..<alias.lowerBound])
            }
            if let space = item.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                item = String(item[..<space])
            }
            if item == "*" || item.isEmpty { continue }
            if item.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil {
                names.append(item)
            }
        }
        return names
    }

    static func bloodDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        var result: [String] = []
        for module in captures(#"(?m)^[ \t]*(?:use|import|include|mod)[ \t]+(?:crate::)?([A-Za-z_][A-Za-z0-9_.:]*)"#, in: text) {
            if let resolved = resolver.resolveBloodModule(from: path, module: module) {
                result.append(resolved)
            }
        }
        if path.hasSuffix("package.blood") {
            for entry in captures(#"\bentry[ \t]*:[ \t]*"([^"]+)""#, in: text) {
                let leaf = entry.split(separator: ".").last.map(String.init) ?? entry
                if let resolved = resolver.resolveBloodModule(from: path, module: leaf) {
                    result.append(resolved)
                }
            }
        }
        for reference in captures(#"\b([A-Za-z_][A-Za-z0-9_]*)\.[A-Za-z_]"#, in: text) {
            if let resolved = resolver.resolveBloodModule(from: path, module: reference) {
                result.append(resolved)
            }
        }
        return result
    }

    static func webDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        var specifiers: [String] = []
        specifiers += captures(
            #"(?m)^[ \t]*(?:import|export)[ \t]+(?:[^'"\n]*?[ \t]+from[ \t]+)?["']([^"']+)["']"#,
            in: text
        )
        specifiers += captures(#"\bfrom[ \t]*["']([^"']+)["']"#, in: text)
        specifiers += captures(#"\brequire[ \t]*\([ \t]*["']([^"']+)["'][ \t]*\)"#, in: text)
        specifiers += captures(#"\bimport[ \t]*\([ \t]*["']([^"']+)["'][ \t]*\)"#, in: text)
        return specifiers.compactMap { resolver.resolveWeb(from: path, specifier: $0) }
    }

    static func markupDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        var result: [String] = []
        for specifier in captures(#"\b(?:src|href)[ \t]*=[ \t]*["']([^"']+)["']"#, in: text) {
            if let resolved = resolver.resolveWeb(from: path, specifier: specifier) {
                result.append(resolved)
            }
        }
        result += cssDependencies(text, path: path, resolver: resolver)
        return result
    }

    static func cssDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        let specifiers = captures(#"@import[ \t]+(?:url\([ \t]*)?["']?([^"')\s;]+)"#, in: text)
        return specifiers.compactMap { resolver.resolveWeb(from: path, specifier: $0) }
    }

    static func rustDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        var result: [String] = []
        for module in captures(#"(?m)^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?mod[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*;"#, in: text) {
            if let resolved = resolver.resolveRustMod(from: path, name: module) {
                result.append(resolved)
            }
        }
        for rawUse in captures(#"(?m)^[ \t]*(?:pub(?:\([^)]*\))?[ \t]+)?use[ \t]+([^;]+);"#, in: text) {
            for usePath in rustUsePaths(rawUse) {
                if let resolved = resolver.resolveRustUse(from: path, path: usePath) {
                    result.append(resolved)
                }
            }
        }
        for include in captures(#"\binclude(?:_str)?![ \t]*\([ \t]*"([^"]+)"[ \t]*\)"#, in: text) {
            if let base = resolver.relativeBase(from: path, specifier: include) {
                if let resolved = resolver.resolveFile(base, extensions: ["rs", "txt"]) {
                    result.append(resolved)
                }
            }
        }
        return result
    }

    static func rustUsePaths(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}") else {
            let path = trimmed
                .replacingOccurrences(of: "*", with: "")
                .split(separator: " as ").first.map(String.init)?
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
            return path.map { [$0] } ?? []
        }
        let prefix = String(trimmed[..<open]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n:"))
        let inside = trimmed[trimmed.index(after: open)..<close]
        return inside.components(separatedBy: ",").compactMap { item in
            var name = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if let alias = name.range(of: " as ") {
                name = String(name[..<alias.lowerBound])
            }
            guard !name.isEmpty, !name.contains("{") else { return nil }
            return prefix.isEmpty ? name : prefix + "::" + name
        }
    }

    static func cDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        let includes = captures(#"(?m)^[ \t]*#[ \t]*(?:include|import)[ \t]*"([^"]+)""#, in: text)
        return includes.compactMap { include in
            guard let base = resolver.relativeBase(from: path, specifier: include) else { return nil }
            return resolver.resolveFile(base, extensions: ["h", "hpp", "hh", "hxx", "c", "cc", "cpp"])
                ?? resolver.suffixMatches([base + ".h", base + ".hpp"])
        }
    }

    static func goDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        let lines = text.components(separatedBy: "\n")
        var packages: [String] = []
        var inBlock = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inBlock {
                packages += quotedStrings(in: trimmed)
                if trimmed.contains(")") { inBlock = false }
                continue
            }
            if trimmed.hasPrefix("import ") {
                if trimmed.contains("(") {
                    inBlock = !trimmed.contains(")")
                    packages += quotedStrings(in: trimmed)
                } else {
                    packages += quotedStrings(in: trimmed)
                }
            }
        }
        return packages.flatMap { resolver.resolveGo(package: $0, from: path) }
    }

    static func rubyDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        var result: [String] = []
        for specifier in captures(#"(?m)^[ \t]*require_relative[ \t]+["']([^"']+)["']"#, in: text) {
            guard let base = resolver.relativeBase(from: path, specifier: specifier) else { continue }
            if let resolved = resolver.resolveFile(base, extensions: ["rb"]) {
                result.append(resolved)
            }
        }
        for specifier in captures(#"(?m)^[ \t]*require[ \t]+["']([^"']+)["']"#, in: text) {
            if let resolved = resolver.suffixMatches([specifier + ".rb", specifier + "/index.rb"]) {
                result.append(resolved)
            }
        }
        return result
    }

    static func phpDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        let includes = captures(#"(?m)^[ \t]*(?:include|require)(?:_once)?[ \t]*\(?[ \t]*["']([^"']+)["']"#, in: text)
        return includes.compactMap { include in
            guard let base = resolver.relativeBase(from: path, specifier: include) else { return nil }
            return resolver.resolveFile(base, extensions: ["php"])
        }
    }

    static func jvmDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        var result: [String] = []
        for statement in captures(#"(?m)^[ \t]*import[ \t]+(?:static[ \t]+)?([A-Za-z_][A-Za-z0-9_.]*)"#, in: text) {
            let target = statement.replacingOccurrences(of: ".", with: "/")
            if let resolved = resolver.suffixMatches([
                target + ".kt", target + ".java", target + ".kts",
                target + "/index.kt", target + "/index.java"
            ]) {
                result.append(resolved)
            }
        }
        return result
    }

    static func shellDependencies(_ text: String, path: String, resolver: Resolver) -> [String] {
        var result: [String] = []
        for specifier in captures(#"(?m)^[ \t]*(?:source|\.)[ \t]+["']?([^"'\s;]+)"#, in: text) {
            guard let base = resolver.relativeBase(from: path, specifier: specifier) else { continue }
            if let resolved = resolver.resolveFile(base, extensions: ["sh", "bash", "zsh", "fish"]) {
                result.append(resolved)
            }
        }
        return result
    }

    static func quotedStrings(in line: String) -> [String] {
        var result: [String] = []
        for quote in ["\"", "`"] {
            var search = line.startIndex
            while search < line.endIndex, let start = line[search...].firstIndex(of: Character(quote)) {
                let contentStart = line.index(after: start)
                guard let end = line[contentStart...].firstIndex(of: Character(quote)) else { break }
                result.append(String(line[contentStart..<end]))
                search = line.index(after: end)
            }
        }
        return result
    }
}

// MARK: - Summaries and symbols

private extension GraphIndex {
    static func extractSummary(_ text: String, language: SourceLanguage) -> String {
        let lines = text.components(separatedBy: "\n")
        if language == .python, let summary = pythonDocstringSummary(lines) {
            return summary
        }
        if let summary = docCommentSummary(lines) {
            return summary
        }
        if language == .python {
            return leadingHashSummary(lines) ?? ""
        }
        return leadingCommentSummary(lines) ?? ""
    }

    static func pythonDocstringSummary(_ lines: [String]) -> String? {
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("#!") {
                index += 1
                continue
            }
            guard let delimiter = pythonDocstringDelimiter(trimmed) else { return nil }
            var prefixText = trimmed
            while let first = prefixText.first, "rRuUbBfF".contains(first) {
                prefixText.removeFirst()
            }
            prefixText.removeFirst(delimiter.count)
            var pieces: [String] = []
            if let end = prefixText.range(of: delimiter) {
                pieces.append(String(prefixText[..<end.lowerBound]))
            } else {
                pieces.append(prefixText)
                index += 1
                while index < lines.count {
                    let line = lines[index]
                    if let end = line.range(of: delimiter) {
                        pieces.append(String(line[..<end.lowerBound]))
                        break
                    }
                    pieces.append(line)
                    index += 1
                }
            }
            let summary = cleanSummary(pieces.joined(separator: " "))
            return summary.isEmpty ? nil : summary
        }
        return nil
    }

    static func docCommentSummary(_ lines: [String]) -> String? {
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("///") || trimmed.hasPrefix("//!") {
                var pieces: [String] = []
                while index < lines.count {
                    let line = lines[index].trimmingCharacters(in: .whitespaces)
                    guard line.hasPrefix("///") || line.hasPrefix("//!") else { break }
                    pieces.append(String(line.dropFirst(3)))
                    index += 1
                }
                let summary = cleanSummary(pieces.joined(separator: " "))
                if !summary.isEmpty, !isLicenseText(summary) { return summary }
                continue
            }
            if trimmed.hasPrefix("/**") || trimmed.hasPrefix("/*!") {
                var pieces: [String] = []
                let rest = String(trimmed.dropFirst(3))
                if let end = rest.range(of: "*/") {
                    pieces.append(String(rest[..<end.lowerBound]))
                    index += 1
                } else {
                    pieces.append(rest)
                    index += 1
                    while index < lines.count {
                        let line = lines[index]
                        if let end = line.range(of: "*/") {
                            pieces.append(String(line[..<end.lowerBound]))
                            index += 1
                            break
                        }
                        pieces.append(line)
                        index += 1
                    }
                }
                let cleaned = pieces.map { piece in
                    piece.replacingOccurrences(of: #"^\s*\*"#, with: "", options: .regularExpression)
                }.joined(separator: " ")
                let summary = cleanSummary(cleaned)
                if !summary.isEmpty, !isLicenseText(summary) { return summary }
                continue
            }
            index += 1
        }
        return nil
    }

    static func leadingHashSummary(_ lines: [String]) -> String? {
        var pieces: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#!") { continue }
            guard trimmed.hasPrefix("#") else { break }
            pieces.append(String(trimmed.dropFirst(1)))
        }
        let summary = cleanSummary(pieces.joined(separator: " "))
        return summary.isEmpty || isLicenseText(summary) ? nil : summary
    }

    static func leadingCommentSummary(_ lines: [String]) -> String? {
        var pieces: [String] = []
        var inBlock = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !pieces.isEmpty { break }
                continue
            }
            if trimmed.hasPrefix("#!") { continue }
            if inBlock {
                if let end = trimmed.range(of: "*/") {
                    pieces.append(String(trimmed[..<end.lowerBound]))
                    inBlock = false
                } else {
                    pieces.append(trimmed)
                }
                continue
            }
            if trimmed.hasPrefix("///") || trimmed.hasPrefix("//!") { break }
            if trimmed.hasPrefix("//") {
                pieces.append(String(trimmed.dropFirst(2)))
                continue
            }
            if trimmed.hasPrefix("/*") {
                var rest = String(trimmed.dropFirst(2))
                if let end = rest.range(of: "*/") {
                    rest = String(rest[..<end.lowerBound])
                } else {
                    inBlock = true
                }
                pieces.append(rest)
                continue
            }
            if trimmed.hasPrefix("<!--") {
                var rest = String(trimmed.dropFirst(4))
                if let end = rest.range(of: "-->") {
                    rest = String(rest[..<end.lowerBound])
                }
                pieces.append(rest)
                continue
            }
            break
        }
        let summary = cleanSummary(pieces.joined(separator: " "))
        return summary.isEmpty || isLicenseText(summary) ? nil : summary
    }

    static func cleanSummary(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: #"(?m)^\s*(?:///|//!|//|\*|/\*\*?|<!--|#)\s?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/*<>#-=~ "))
        guard !text.isEmpty else { return "" }

        if let period = firstSentenceEnd(in: text), period < text.count, period >= 24 {
            text = String(text.prefix(period))
        }
        if text.count > maxSummaryLength {
            let prefix = text.prefix(maxSummaryLength)
            if let space = prefix.lastIndex(of: " ") {
                text = String(prefix[..<space]) + "…"
            } else {
                text = String(prefix) + "…"
            }
        }
        return text
    }

    static func firstSentenceEnd(in text: String) -> Int? {
        let characters = Array(text)
        guard characters.count > 2 else { return nil }
        for index in 1..<(characters.count - 1) {
            if (characters[index] == "." || characters[index] == "!" || characters[index] == "?")
                && characters[index + 1] == " " {
                return index + 1
            }
        }
        return nil
    }

    static func isLicenseText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("copyright") || lower.contains("all rights reserved") || lower.contains("spdx-license")
    }

    static func captures(_ pattern: String, in text: String, group: Int = 1) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        return regex.matches(in: text, range: fullRange).compactMap { match in
            guard group < match.numberOfRanges,
                  let range = Range(match.range(at: group), in: text)
            else { return nil }
            return String(text[range])
        }
    }
}