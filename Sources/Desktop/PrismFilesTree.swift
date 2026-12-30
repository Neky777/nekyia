import Foundation

struct PrismFilesTreeRow: Equatable, Sendable {
    let entry: PrismFileEntry
    let depth: Int
    let isExpanded: Bool
    let isLoading: Bool
}

/// Pure expansion/loading state for the file tree. Kept free of AppKit so the
/// panel only renders rows and tests can exercise every state transition.
struct PrismFilesTreeModel: Sendable {
    private(set) var listings: [String: PrismFileListing] = [:]
    private(set) var expanded: Set<String> = []
    private(set) var loading: Set<String> = []
    private(set) var errors: [String: PrismFileError] = [:]

    var isRootLoading: Bool { loading.contains("") }
    var rootError: PrismFileError? { errors[""] }

    func listing(for path: String) -> PrismFileListing? { listings[path] }
    func isExpanded(_ path: String) -> Bool { expanded.contains(path) }
    func isLoading(_ path: String) -> Bool { loading.contains(path) }
    func error(for path: String) -> PrismFileError? { errors[path] }

    /// Clears loaded directories and errors while preserving which folders are
    /// open. Returns the expanded paths ordered parent-first so callers can
    /// reload them after the root.
    mutating func invalidate() -> [String] {
        listings.removeAll()
        loading.removeAll()
        errors.removeAll()
        return expanded.sorted { lhs, rhs in
            let ld = PrismFilePath.depth(lhs), rd = PrismFilePath.depth(rhs)
            if ld != rd { return ld < rd }
            return lhs < rhs
        }
    }

    mutating func beginLoading(_ path: String) {
        loading.insert(path)
        errors[path] = nil
    }

    mutating func setListing(_ listing: PrismFileListing, for path: String) {
        listings[path] = listing
        loading.remove(path)
        errors[path] = nil
    }

    mutating func fail(_ error: PrismFileError, for path: String) {
        loading.remove(path)
        errors[path] = error
        if !path.isEmpty { listings[path] = nil }
    }

    mutating func expand(_ path: String) {
        guard !path.isEmpty else { return }
        expanded.insert(path)
    }

    mutating func collapse(_ path: String) {
        expanded.remove(path)
    }

    mutating func toggle(_ path: String) {
        if expanded.contains(path) { collapse(path) } else { expand(path) }
    }

    mutating func collapseAll() {
        expanded.removeAll()
    }

    func rows() -> [PrismFilesTreeRow] {
        var result: [PrismFilesTreeRow] = []
        appendRows(path: "", depth: 0, visiting: 0, to: &result)
        return result
    }

    private func appendRows(path: String, depth: Int, visiting: Int, to result: inout [PrismFilesTreeRow]) {
        guard visiting < 64, let listing = listings[path] else { return }
        for entry in listing.entries {
            let isOpen = entry.isDirectory && expanded.contains(entry.path)
            let busy = isOpen && loading.contains(entry.path)
            result.append(PrismFilesTreeRow(entry: entry, depth: depth, isExpanded: isOpen, isLoading: busy))
            if isOpen {
                appendRows(path: entry.path, depth: depth + 1, visiting: visiting + 1, to: &result)
            }
        }
    }
}
