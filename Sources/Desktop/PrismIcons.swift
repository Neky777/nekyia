import AppKit

/// Prism renders a template from its own catalog. Keys shared with
/// Preview are identifiers only. There is no system-symbol fallback.
@MainActor
enum PrismIcons {
    static let assets = [
        "bubble.left.and.bubble.right": "swarm-chat",
        "project.graph": "project-graph", "artboard": "artboard", "sparkles": "team", "doc.text": "book",
        "square.grid.2x2": "overview", "rectangle.3.group": "desk",
        "rectangle.3.group.fill": "desk", "rectangle.stack": "desk", "square.2.layers.3d": "desk",
        "prism.git": "git", "arrange": "arrange", "rectangle.stack.person.crop": "workers",
        "safari": "browser", "globe.americas": "browser",
        "person.3": "team", "person.3.fill": "team", "plus": "plus",
        "crown": "lead", "crown.fill": "lead", "pin": "hold", "pin.fill": "pin", "pin.slash": "detach",
        "gearshape": "general", "paintpalette": "appearance", "terminal": "terminal",
        "person.2": "agents", "person": "lead-off", "keyboard": "keys",
        "puzzlepiece": "extensions", "chart.bar": "stats",
        "eye": "show", "eye.slash": "hide", "magnifyingglass": "find",
        "laptopcomputer": "mac", "server.rack": "server",
        "chevron.right": "next", "chevron.left": "prev", "chevron.down": "down",
        "xmark": "close", "ellipsis": "more",
        "sidebar.left": "sidebar-left", "sidebar.right": "sidebar-right", "rectangle.split.2x1": "width",
        "arrow.up.left.and.arrow.down.right": "expand", "arrow.down.forward.and.arrow.up.backward": "restore",
        "arrow.clockwise": "reload", "arrow.up.right": "open", "arrow.up.right.square": "external",
        "square.and.arrow.down": "download", "folder": "directory", "folder.badge.plus": "directory-add",
        "pencil": "edit", "doc.on.doc": "copy", "minus.circle": "remove",
        "stop.circle": "stop", "stop.fill": "halt", "play": "play", "paperclip": "link",
        "clock": "time", "clock.arrow.circlepath": "history", "bolt.slash": "offline",
        "book.closed": "book", "slider.horizontal.3": "controls", "list.bullet": "reports",
        "trash": "trash", "mountain.2": "mountain", "waveform": "wave",
        "chevron.left.forwardslash.chevron.right": "Agents/codex", "pi": "Agents/pi",
        "square.inset.filled": "Agents/opencode", "triangle": "Agents/antigravity",
        "sun.max": "Agents/claude", "cursorarrow": "Agents/cursor",
        "d.square": "Agents/devin", "a.circle": "Agents/agentastic",
        "ellipsis.triangle": "Agents/daimon"
    ]

    static func image(_ key: String, size: CGFloat) -> NSImage? {
        guard let asset = assets[key], let root = Bundle.main.resourceURL else {
            assertionFailure("Unmapped Prism icon \(key)")
            return nil
        }
        let side = size + (["next", "prev", "down"].contains(asset) ? 1 : 3)
        let name = NSImage.Name("art.nekyia.PrismStudio.\(asset).\(side)")
        if let image = NSImage(named: name) { return image }
        let url = root.appendingPathComponent("PrismIcons/\(asset).svg")
        guard let image = NSImage(contentsOf: url) else {
            assertionFailure("Missing Prism icon \(asset)")
            return nil
        }
        image.size = NSSize(width: side, height: side)
        image.isTemplate = true
        image.setName(name)
        return image
    }
}
