import AppKit
import LabTerm
#if ICHOR
import IchorMetal
#endif

// Take a handle during the drop. The system may unlink a screenshot from
// TemporaryItems as soon as performDragOperation returns.
struct AttachmentBatch: Sendable {
    private enum Source: Sendable {
        case file(FileHandle, String), image(Data, String)
    }
    private let sources: [Source]
    private static let maxBytes = 256 * 1024 * 1024

    init(files: [URL]) throws {
        guard !files.isEmpty, files.count <= 32 else {
            throw ProjectCreation.Issue(L("Можно выбрать от 1 до 32 файлов за раз.", "Select between 1 and 32 files at a time."))
        }
        var items: [Source] = []
        var total: Int64 = 0
        for url in files {
            guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            var meta = stat()
            guard fstat(fd,&meta) == 0, meta.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnsupportedScheme) }
            guard meta.st_size >= 0 && meta.st_size <= Int64(Self.maxBytes)-total else { throw CocoaError(.fileReadTooLarge) }
            total += meta.st_size
            items.append(.file(handle,Self.cleanName(url)))
        }
        sources = items
    }

    init(image: Data, png: Bool) throws {
        guard image.count > 0, image.count <= Self.maxBytes else { throw CocoaError(.fileReadTooLarge) }
        sources = [.image(image,png ? "image.png" : "image.tiff")]
    }

    private static func cleanName(_ url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"_-"))
        let base = String(String.UnicodeScalarView(name.unicodeScalars.prefix(44).map { allowed.contains($0) ? $0 : "_" }))
        let ext = String(url.pathExtension.prefix(12).filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        return (base.isEmpty ? "file" : base) + (ext.isEmpty ? "" : "." + ext)
    }
    static func directory(home: String, id: UUID) -> URL {
        URL(fileURLWithPath:home,isDirectory:true).appendingPathComponent("Library/Caches/\(appSupportID)/Attachments/\(id.uuidString)",isDirectory:true)
    }

    // File names are shell-safe, short and unique. The path contains no
    // Application Support spaces, even for the macOS floating screenshot.
    func store(in root: URL) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var parent = stat()
        guard lstat(root.path,&parent) == 0, parent.st_mode & S_IFMT == S_IFDIR,
              parent.st_uid == geteuid(), parent.st_mode & 0o077 == 0 else { throw CocoaError(.fileWriteNoPermission) }
        let dir = root.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var paths = [URL]()
        var budget = Self.maxBytes
        do {
            for (i,source) in sources.enumerated() {
                let destination: URL
                switch source {
                case .file(_,let name): destination = dir.appendingPathComponent("\(i+1)-\(name)")
                case .image: destination = dir.appendingPathComponent("image.png")
                }
                let fd = open(destination.path,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
                guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
                let output = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                switch source {
                case .file(let input,_):
                    while let bytes = try input.read(upToCount:512*1024), !bytes.isEmpty {
                        budget -= bytes.count
                        guard budget >= 0 else { throw CocoaError(.fileReadTooLarge) }
                        try output.write(contentsOf:bytes)
                    }
                case .image(let data, let name):
                    let bytes: Data
                    if name == "image.png" {
                        guard data.starts(with:[137,80,78,71,13,10,26,10]) else { throw CocoaError(.fileReadCorruptFile) }
                        bytes = data
                    } else {
                        guard let rep = NSBitmapImageRep(data:data),
                              let encoded = rep.representation(using:.png,properties:[:]) else { throw CocoaError(.fileReadCorruptFile) }
                        bytes = encoded
                    }
                    try output.write(contentsOf:bytes)
                }
                try output.close()
                paths.append(destination)
            }
        } catch {
            try? fm.removeItem(at:dir)
            throw error
        }
        return paths
    }
    static func shellPath(_ url: URL) -> String {
        "'" + url.path.replacingOccurrences(of:"'",with:"'\\''") + "'"
    }
}

final class InputTerminal: TerminalView {
    weak var pane: SessionView?

    var reportsMouse: Bool {
#if ICHOR
        if let native { return native.reportsMouse }
#endif
        return allowMouseReporting && currentMouseMode != .off
    }
    var activeFooter: [String] {
#if ICHOR
        if let native { return native.footerRows }
#endif
        return agentFooterRows()
    }
    private var bracketed: Bool {
#if ICHOR
        if let native { return native.bracketedPaste }
#endif
        return acceptsBracketedPaste
    }
    func pasteTerminalString(_ text: String) {
#if ICHOR
        if let native { native.pasteString(text); return }
#endif
        pasteText(text)
    }
    func followTerminalOutput() {
#if ICHOR
        if let native { native.followOutput(); return }
#endif
        scroll(toPosition: 1)
    }
    func activeLink(_ event: NSEvent) -> TerminalLinkRequest? {
#if ICHOR
        if let native {
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return nil }
            if let url = native.explicitLink(at: event) {
                return TerminalLinkRequest(link: url, params: [:], isExplicit: true)
            }
            guard let url = native.link(at: event) else { return nil }
            return TerminalLinkRequest(link: url, params: [:], isExplicit: false)
        }
#endif
        return linkUnderPointer(event)
    }
#if ICHOR
    weak var ichor: IchorMirror?
    private var selectingInIchor = false
    // A hidden pane needs a parser immediately, but no new Metal thread.
    // A finished shell keeps its last screen and can still scroll history.
    enum MetalStart { case visible, historyScroll }
    private var pendingMetal: MetalStart?

    func startSwiftTermMetal(on event: MetalStart) {
        pendingMetal = isUsingMetalRenderer ? nil : event
        if event == .visible { startPendingMetal() }
    }

    func cancelSwiftTermStart() { pendingMetal = nil }

    private func startPendingMetal(scrolling: Bool = false) {
        guard let event = pendingMetal, event == .visible || scrolling,
              window != nil, !isHiddenOrHasHiddenAncestor, native == nil else { return }
        pendingMetal = nil
        // Leave Core Graphics active if Metal initialization fails.
        if !isUsingMetalRenderer { try? setUseMetal(true) }
    }

    var native: IchorView? {
        guard let ichor, ichor.active else { return nil }
        return ichor.surface
    }
    // AppKit keeps its responder and IME context when a pane moves to Art.
    // Route each event to one encoder, including text committed by an IME.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let native else { return super.performKeyEquivalent(with: event) }
        // The lab also uses this responder but has no Find menu.
        return native.handleEditingKey(event) || native.handleFindKey(event, russian: !PrismLanguage.isEnglish)
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.native?.updateFocus() } }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { DispatchQueue.main.async { [weak self] in self?.native?.updateFocus() } }
        return accepted
    }
    override func keyDown(with event: NSEvent) {
        if let native { native.keyDown(with: event) }
        else { super.keyDown(with: event) }
    }
    override func keyUp(with event: NSEvent) {
        if native == nil { super.keyUp(with: event) }
    }
    override func doCommand(by selector: Selector) {
        if let native { native.doCommand(by: selector) }
        else { super.doCommand(by: selector) }
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let native { native.insertText(string, replacementRange: replacementRange) }
        else { super.insertText(string, replacementRange: replacementRange) }
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let native { native.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
        else { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
    }
    override func unmarkText() {
        if let native { native.unmarkText() } else { super.unmarkText() }
    }
    override func hasMarkedText() -> Bool { native?.hasMarkedText() ?? super.hasMarkedText() }
    override func markedRange() -> NSRange { native?.markedRange() ?? super.markedRange() }
    override func selectedRange() -> NSRange { native?.selectedRange() ?? super.selectedRange() }
    override func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        if let native { return native.attributedSubstring(forProposedRange: range, actualRange: actualRange) }
        return super.attributedSubstring(forProposedRange: range, actualRange: actualRange)
    }
    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        native?.firstRect(forCharacterRange: range, actualRange: actualRange) ??
            super.firstRect(forCharacterRange: range, actualRange: actualRange)
    }
    override func mouseMoved(with event: NSEvent) {
        if let native {
            native.mouseMoved(with: event)
            if let target = activeLink(event), pane?.handlesClick(target.link) == true {
                NSCursor.pointingHand.set()
            } else { NSCursor.iBeam.set() }
        } else { super.mouseMoved(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {
        if let native, native.reportsMouse { native.rightMouseDown(with: event) }
        else { super.rightMouseDown(with: event) }
    }
    override func rightMouseDragged(with event: NSEvent) {
        if let native, native.reportsMouse { native.rightMouseDragged(with: event) }
        else { super.rightMouseDragged(with: event) }
    }
    override func rightMouseUp(with event: NSEvent) {
        if let native, native.reportsMouse { native.rightMouseUp(with: event) }
        else { super.rightMouseUp(with: event) }
    }
    override func otherMouseDown(with event: NSEvent) {
        if let native, native.reportsMouse { native.otherMouseDown(with: event) }
        else { super.otherMouseDown(with: event) }
    }
    override func otherMouseDragged(with event: NSEvent) {
        if let native, native.reportsMouse { native.otherMouseDragged(with: event) }
        else { super.otherMouseDragged(with: event) }
    }
    override func otherMouseUp(with event: NSEvent) {
        if let native, native.reportsMouse { native.otherMouseUp(with: event) }
        else { super.otherMouseUp(with: event) }
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        ichor?.fit()
        if pendingMetal == .visible {
            DispatchQueue.main.async { [weak self] in self?.startPendingMetal() }
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // AppKit may still be enumerating siblings during a reparent.
        if ichor != nil || pendingMetal == .visible {
            DispatchQueue.main.async { [weak self] in
                self?.ichor?.fit()
                self?.startPendingMetal()
            }
        }
    }
    override func performFindPanelAction(_ sender: Any?) {
        guard let native else { return super.performFindPanelAction(sender) }
        native.performFindAction((sender as? NSMenuItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue,
                                 russian: !PrismLanguage.isEnglish)
    }
    override func performTextFinderAction(_ sender: Any?) {
        guard native != nil else { return super.performTextFinderAction(sender) }
        performFindPanelAction(sender)
    }
    override func scrollWheel(with event: NSEvent) {
        if let ichor, ichor.visible {
            ichor.surface.scrollWheel(with: event)
        } else {
            startPendingMetal(scrolling: true)
            super.scrollWheel(with: event)
        }
    }
    override func copy(_ sender: Any) {
        if let ichor, ichor.visible { ichor.surface.copy(sender) }
        else { super.copy(sender) }
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let native, item.action == #selector(performFindPanelAction(_:)) || item.action == #selector(performTextFinderAction(_:)) {
            switch NSTextFinder.Action(rawValue: item.tag) {
            case .showFindInterface, .nextMatch, .previousMatch, .hideFindInterface: return true
            case .setSearchString: return native.hasSelection
            default: return false
            }
        }
        if let ichor, ichor.visible, item.action == #selector(copy(_:)) {
            return ichor.surface.hasSelection
        }
        return super.validateUserInterfaceItem(item)
    }
#endif
    private var pendingLink: (NSEvent, TerminalLinkRequest)?

    // Restored terminals may not have seen the CLI's keyboard negotiation.
    // AppKit then maps both Return and Shift-Return to insertNewline (\r).
    static func lineBreak(kind:AgentKind, key:UInt16, flags:NSEvent.ModifierFlags,
                          composing:Bool, bracketed:Bool) -> String? {
        guard !composing, key == 36 || key == 76,
              flags.intersection([.command,.option,.control,.shift]) == .shift else { return nil }
        if kind == .codex || kind == .pi { return "\u{1b}[13;2u" }
        // Only paste into a program that explicitly requested bracketed paste.
        return bracketed ? "\u{1b}[200~\n\u{1b}[201~" : nil
    }

    func insertLineBreak(for event:NSEvent) -> Bool {
        guard let pane, event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.shift),
              let bytes = Self.lineBreak(kind:pane.kind,key:event.keyCode,flags:event.modifierFlags,
                                         composing:hasMarkedText(),bracketed:bracketed) else { return false }
#if ICHOR
        if let native {
            native.followOutput()
            terminalDelegate?.send(source: self, data: Array(bytes.utf8)[...])
            return true
        }
#endif
        send(txt:bytes)
        return true
    }

    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    func takeMouseFocus() {
        guard let window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor else {return}
        if !window.isKeyWindow {window.makeKey()}
        if window.firstResponder !== self {window.makeFirstResponder(self)}
    }

    // A remote TUI with mouse reporting enabled would otherwise try to launch
    // its own browser. Hold only host-routable clicks. If the user drags, replay
    // the original press to keep terminal selection and reporting intact.
    override func mouseDown(with event: NSEvent) {
        takeMouseFocus()
        pendingLink = nil
#if ICHOR
        selectingInIchor = false
#endif
        if event.clickCount == 1, event.modifierFlags.intersection([.shift,.control,.option]).isEmpty,
           let link = activeLink(event), pane?.handlesClick(link.link) == true {
            pendingLink = (event, link)
            return
        }
        beginPress(event)
    }

    private func beginPress(_ event: NSEvent) {
#if ICHOR
        if let ichor, ichor.visible {
            selectingInIchor = true
            ichor.surface.mouseDown(with: event)
            return
        }
#endif
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let (down, _) = pendingLink {
            pendingLink = nil
            beginPress(down)
        }
#if ICHOR
        if selectingInIchor { ichor?.surface.mouseDragged(with: event); return }
#endif
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
#if ICHOR
        if selectingInIchor { selectingInIchor = false; ichor?.surface.mouseUp(with: event); return }
#endif
        guard let (down, link) = pendingLink else { return super.mouseUp(with: event) }
        pendingLink = nil
        let here = event.locationInWindow, start = down.locationInWindow
        guard hypot(here.x - start.x, here.y - start.y) < 4,
              let current = activeLink(event), current.link == link.link,
              current.params == link.params, current.isExplicit == link.isExplicit else { return }
        followPointerLink(current)
    }

    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        if pane?.handlesClick(link) == true { return true }
        return super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
    }

    private static let types: [NSPasteboard.PasteboardType] = [.fileURL,.png,.tiff]
    func enableDrop() {
        registerForDraggedTypes(Self.types)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard pane?.available == true, sender.draggingPasteboard.availableType(from: Self.types) != nil else { return [] }
        pane?.highlight(false,target:true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { pane?.restoreHighlight() }
    override func draggingEnded(_ sender: NSDraggingInfo) { pane?.restoreHighlight() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { pane?.available == true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        pane?.restoreHighlight()
        return importContent(sender.draggingPasteboard)
    }
    override func paste(_ sender: Any) {
        let board = NSPasteboard.general
        if board.availableType(from:[.fileURL]) != nil || board.availableType(from:[.string]) == nil {
            if importContent(board) { return }
        }
#if ICHOR
        if let native, let text = board.string(forType: .string) { native.pasteString(text); return }
#endif
        super.paste(sender)
    }
    func importContent(_ board: NSPasteboard) -> Bool {
        guard let pane, pane.available else { return false }
        let urls = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        if !urls.isEmpty {
            do { try pane.attach(urls); return true }
            catch {
                if urls.count > 1 || board.availableType(from:[.png,.tiff]) == nil {
                    pane.attachmentIssue(error, files:urls)
                    return true
                }
            }
        }
        guard let type = board.availableType(from:[.png,.tiff]), let image = board.data(forType:type) else { return false }
        do { pane.receive(try AttachmentBatch(image:image,png:type == .png)) }
        catch { pane.attachmentIssue(error) }
        return true
    }
}
