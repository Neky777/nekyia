import AppKit
import WebKit
import LabTerm

// Keep a single in-memory preview per visible terminal, shared across boards.
// No screen recording, scrollback reads, local files or input forwarding.
@MainActor
func thumbnail(_ view: SessionView, _ paint: Paint) -> NSImage? {
#if ICHOR
    if let native = view.term.native {
        let rows = native.liveRows
        let size = NSSize(width: max(1, CGFloat(view.term.terminalDimensions.cols) * 8),
                          height: max(1, CGFloat(rows.count) * 16))
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                                                     .foregroundColor: view.term.nativeForegroundColor]
        for (i, row) in rows.enumerated() {
            (row as NSString).draw(at: NSPoint(x: 0, y: size.height - CGFloat(i + 1) * 16), withAttributes: attrs)
        }
        return image
    }
#endif
    guard let screen = view.term.terminalContentSnapshot(region: .viewport) else { return nil }
    let cell: CGFloat = 8, line: CGFloat = 16
    let size = NSSize(width: max(1, CGFloat(screen.dimensions.cols)*cell),
                      height: max(1, CGFloat(screen.rows.count)*line))
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    func ink(_ color: Attribute.Color) -> NSColor? {
        switch color {
        case .trueColor(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: 1)
        case .ansi256(let code):
            guard Int(code) < screen.palette.count else { return nil }
            let c = screen.palette[Int(code)]
            return NSColor(srgbRed: CGFloat(c.red)/65535, green: CGFloat(c.green)/65535, blue: CGFloat(c.blue)/65535, alpha: 1)
        default: return nil
        }
    }
    let image = NSImage(size: size)
    image.lockFocus()
    defer { image.unlockFocus() }
    for (j, row) in screen.rows.enumerated() {
        let y = size.height - CGFloat(j+1)*line
        var i = 0
        while i < row.cells.count {
            let attr = row.cells[i].attribute
            let start = i
            var text = ""
            repeat {
                let c = row.cells[i]
                if c.width != 0 { text += c.isBlank ? " " : c.text }
                i += 1
            } while i < row.cells.count && row.cells[i].attribute == attr
            let x = CGFloat(start)*cell
            if let color = ink(attr.bg) {
                color.setFill()
                NSRect(x: x, y: y, width: CGFloat(i-start)*cell, height: line).fill()
            }
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                let color = ink(attr.fg) ?? paint.text
                if isCanvasLab, text.allSatisfy({ " ▄▀█".contains($0) }) {
                    // Fill real cells like the Metal block renderer. Font bearings
                    // would tear the terminal mark into stripes at a smaller scale.
                    color.setFill()
                    for (offset, character) in text.enumerated() where character != " " {
                        let dy = character == "▀" ? line/2 : 0
                        NSRect(x:x+CGFloat(offset)*cell,y:y+dy,width:cell,
                               height:character == "█" ? line : line/2).fill()
                    }
                } else {
                    text.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor:color])
                }
            }
        }
    }
    return image
}

final class PreviewTile: Surface {
    let id: UUID
    private let location: Location
    private weak var host: Host?
    private let title: NSTextField
    private let pin: Tool
    private let dot = Surface(2.5)
    private let picture = NSImageView()
    private let empty: NSTextField
    private let accent: NSColor
    private let paint: Paint
    private var tracking: NSTrackingArea?

    init(_ id: UUID, location: Location, host: Host) {
        self.id = id
        self.location = location
        self.host = host
        paint = host.paint
        let project = host.workspace.owner(id)!
        accent = paint.color(project.color)
        let session = host.workspace.session(id)!
        let legend = location == .personal ? project.title + "  /  " + session.displayName : session.displayName
        title = caption(legend, 11.5, .medium, paint.secondary)
        let pinned = host.workspace.pins.contains(id)
        pin = Tool(pinned ? "pin.fill" : "pin", pinned ? L("Открепить", "Unpin") : L("На мой стол", "Add to My Desk"),
                   pinned ? accent : paint.secondary, size: 12) { [weak host] in host?.togglePin(id) }
        empty = caption(session.history != nil ? L("История · \(session.kind.title)", "History · \(session.kind.title)") : session.kind == .zsh ? L("Открыть терминал", "Open terminal") : L("Открыть \(session.kind.title)", "Open \(session.kind.title)"), 12, .medium, paint.secondary)
        super.init(isPrism ? 5 : 11)
        layer?.masksToBounds = true
        layer?.backgroundColor = paint.solid.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = paint.line.cgColor
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignCenter
        empty.alignment = .center
        add(picture, title, dot, pin, empty)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Открыть \(legend)", "Open \(legend)"))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    func refresh() {
        guard let host else { return }
        let view = host.windows[id]
        let live = view?.available == true || (view?.started != true && SessionSocket(id: id).exists)
        picture.image = host.preview(id)
        empty.isHidden = picture.image != nil
        if live && !empty.isHidden { empty.stringValue = L("В работе · подключиться", "Running · Connect") }
        if isPrism { dot.isHidden = !host.unreadReplies.contains(id); needsLayout = true }
        dot.layer?.backgroundColor = (live || isPrism ? accent : .clear).cgColor
        dot.layer?.borderWidth = 1
        dot.layer?.borderColor = (live ? accent : paint.secondary.withAlphaComponent(0.6)).cgColor
        toolTip = live ? L("Перейти в активный терминал", "Go to active terminal") : L("Открыть терминал", "Open terminal")
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        pin.frame = CGRect(x: w-31, y: 3, width: 27, height: 24)
        title.frame = CGRect(x: isPrism && dot.isHidden ? 11 : 22, y: 7, width: max(0,w-53), height: 17)
        dot.frame = CGRect(x: 11, y: 13, width: 5, height: 5)
        picture.frame = CGRect(x: 10, y: 31, width: max(1,w-20), height: max(1,h-43))
        empty.frame = CGRect(x: 5, y: h/2, width: max(1,w-10), height: 17)
        title.isHidden = w < 70
        pin.isHidden = h < 42 || w < 46
        dot.isHidden = h < 30 || w < 33
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === pin || hit.isDescendant(of: pin) ? pin : self
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        super.updateTrackingAreas()
        tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) {
        layer?.borderColor = accent.withAlphaComponent(0.62).cgColor
        title.textColor = paint.text
    }
    override func mouseExited(with event: NSEvent) {
        layer?.borderColor = paint.line.cgColor
        title.textColor = paint.secondary
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { host?.show(location, focus: id); return true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.modifierFlags.contains(.command) { host?.togglePin(id) }
        else { host?.show(location, focus: id) }
    }
}

final class ProjectPreview: Surface {
    let location: Location
    let board: Board
    let tiles: [PreviewTile]
    private weak var host: Host?
    private let symbol = NSImageView()
    private let title, count: NSTextField
    private let open: Tool
    private let base = Surface(16)

    init(_ location: Location, host: Host) {
        self.host = host
        self.location = location
        let paint = host.paint
        board = host.workspace.board(location)!
        let name = host.name(location)
        title = caption(name, 15, .semibold, paint.text)
        count = caption("\(board.order.count)", 12, .regular, paint.secondary)
        open = Tool("arrow.up.right", L("Открыть \(name)", "Open \(name)"), paint.secondary, size: 13) { [weak host] in host?.show(location) }
        tiles = board.displayed.map { PreviewTile($0, location: location, host: host) }
        super.init()
        if case .project(let id) = location, let p = host.workspace.project(id) {
            symbol.image = glyph(isPrism && p.pinnedAt != nil ? "pin.fill" : host.icon(p),
                                 size: isPrism ? 11 : 16, weight: .medium)
            symbol.contentTintColor = isPrism ? paint.secondary : paint.color(p.color)
        } else {
            symbol.image = glyph("rectangle.3.group.fill", size: 16)
            symbol.contentTintColor = paint.accent
        }
        base.layer?.backgroundColor = isPrism ? NSColor.clear.cgColor : paint.text.withAlphaComponent(0.057).cgColor
        add(base, symbol, title, count, open)
        for tile in tiles { addSubview(tile) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { host?.show(location) }

    override func layout() {
        super.layout()
        let w = bounds.width
        symbol.frame = NSRect(x: 4, y: 5, width: 21, height: 23)
        title.frame = NSRect(x: 33, y: 6, width: min(w-103, ceil(title.intrinsicContentSize.width)+9), height: 22)
        count.frame = NSRect(x: title.frame.maxX+3, y: 8, width: 28, height: 18)
        open.frame = NSRect(x: w-30, y: 2, width: 28, height: 28)
        base.frame = NSRect(x: 0, y: 39, width: w, height: bounds.height-39)
        let inset = base.frame.insetBy(dx: 5, dy: 5)
        for (i, entry) in board.frames(inset.size).enumerated() {
            tiles[i].frame = entry.1.offsetBy(dx: inset.minX, dy: inset.minY)
        }
    }
}

final class Overview: Surface {
    let scroll = Scroller()
    private(set) var groups = [ProjectPreview]()
    private(set) var dashboard: PrismDashboard?
    private var parked: PrismDashboard?
    private var expiry: Task<Void, Never>?
    private weak var owner: Host?
    private var pendingPreviews = false
    private static let visibilityEvents = [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                                           NSWindow.didChangeOcclusionStateNotification]
    var canRender: Bool {
        guard let window else { return false }
        return !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    @objc private func windowVisibilityChanged(_ notification: Notification) {
        guard let owner, owner.location == .overview else { return }
        if let dashboard {
            dashboard.visibilityChanged()
        } else if pendingPreviews && canRender {
            load(owner)
        }
    }

    func dropParked() {
        expiry?.cancel()
        expiry = nil
        parked?.stop()
        parked = nil
    }
    func discard(allowReuse:Bool = false) {
        if !allowReuse { dropParked() }
        guard owner != nil || dashboard != nil || !groups.isEmpty else {return}
        if let owner {
            for event in Self.visibilityEvents {
                NotificationCenter.default.removeObserver(self,name:event,object:owner.window)
            }
        }
        owner = nil
        pendingPreviews = false
        if allowReuse, let dashboard, dashboard.park() {
            dropParked()
            parked = dashboard
            expiry = Task { [weak self] in
                do {try await Task.sleep(for:.seconds(15))} catch {return}
                self?.dropParked()
            }
        } else { dashboard?.stop() }
        dashboard = nil
        scroll.document.clear()
        groups = []
    }
    func load(_ host: Host) {
        if owner == nil {
            owner = host
            for event in Self.visibilityEvents {
                NotificationCenter.default.addObserver(self,selector:#selector(windowVisibilityChanged(_:)),
                                                       name:event,object:host.window)
            }
        }
        if host.usesDashboard {
            if let parked, dashboard == nil, parked.resume(for:host) {
                dashboard = parked
                self.parked = nil
            }
            dropParked()
            if dashboard == nil { dashboard = PrismDashboard(host:host) }
            if let dashboard {
                scroll.removeFromSuperview()
                if dashboard.web.superview == nil {addSubview(dashboard.web)}
                dashboard.start()
                needsLayout = true
                return
            }
        }
        guard canRender else { pendingPreviews = true; return }
        pendingPreviews = false
        if scroll.superview == nil { addSubview(scroll) }
        scroll.document.clear()
        let locations = host.navigationProjects.map { Location.project($0.id) }
        groups = locations.map { ProjectPreview($0, host: host) }
        groups.forEach { scroll.document.addSubview($0) }
        needsLayout = true
    }
    func refresh(_ id: UUID) {
        guard dashboard == nil else { return }
        guard canRender else { pendingPreviews = true; return }
        for group in groups {
            for tile in group.tiles where tile.id == id { tile.refresh() }
        }
    }
    override func layout() {
        super.layout()
        if let dashboard {
            dashboard.web.frame = bounds
            return
        }
        let top = scroll.contentView.bounds.minY
        scroll.frame = bounds
        let w = scroll.contentSize.width, h = scroll.contentSize.height
        guard w > 200, h > 100 else { return }
        let wide = groups.count == 3 && groups[0].board.displayed.count > 1
        let columns = wide && w >= 630 ? 2 : min(max(1,Int((w+12)/395)), max(1, groups.count))
        let span = wide && columns == 2
        let rows = (groups.count + columns - 1) / columns
        let gap: CGFloat = 22
        let width = floor((w-32-CGFloat(columns-1)*gap)/CGFloat(columns))
        let ideal = floor((h-24-gap)/2)
        let height = rows == 1 ? min(h-24,width*0.78) : min(max(span ? 210 : 250,ideal),width*0.92)
        scroll.document.frame.size = CGSize(width: w, height: max(h, 24+CGFloat(rows)*(height+gap)-gap))
        if top == 0 && scroll.contentView.bounds.minY != 0 {
            scroll.contentView.scroll(to: .zero)
        }
        for (i, group) in groups.enumerated() {
            let index = span && i > 0 ? i+1 : i
            group.frame = CGRect(x: 16 + CGFloat(index%columns)*(width+gap), y: CGFloat(index/columns)*(height+gap)+2,
                                 width: span && i == 0 ? w-32 : width, height: height)
        }
    }
}
