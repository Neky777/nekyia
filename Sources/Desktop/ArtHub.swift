import AppKit

// Links are resolved against the terminal's project. Never infer a filesystem
// path or project from an agent-supplied URL.
enum ArtLink {
    static let prefix = "https://canvas.nekyia.invalid/"
    static func target(_ raw:String) -> String? {
        guard raw.hasPrefix(prefix) else { return nil }
        let key = String(raw.dropFirst(prefix.count))
        return ArtStore.validID(key) ? key : nil
    }
}

@MainActor
final class ArtHub {
    unowned let host:Host
    private(set) var panel:ArtPanel?
    let webReuse = ArtWebReuse()
    private weak var projectButton:Tool?
    private weak var deskButton:Tool?
    private var observer:ArtWatcher?
    private var replacement:ArtWatcher?
    private var observed:UUID?
    private var scan:Task<Void,Never>?
    private var reloadPending = false
    private var epoch = 0
    private(set) var unread = false
    private var currentIDs = Set<String>()
    private var discarded = [UUID:Set<String>]()
    private var invalid = [UUID:Set<String>]()
    private var viewed = [UUID:Set<String>]()
    init(_ host:Host) { self.host = host }

    var available:Bool {
        isPrism && !isCanvasLab && !isStudioLifecycle &&
        (!host.testing || CommandLine.arguments.dropFirst().first == "--check-art")
    }
    var terminal:SessionView? {
        if let pane = panel?.pane ?? (host.window.firstResponder as? InputTerminal)?.pane { return pane }
        guard host.location != .overview else {return nil}
        if let lab = host.window.canvas, lab.onDesk, let id = lab.focused,
           let pane = host.root.stage.terminal(id), !pane.isHiddenOrHasHiddenAncestor {return pane}
        return host.current.focus.flatMap {host.root.stage.terminal($0)}
    }
    func owner(_ pane:SessionView) -> Project? {
        if let project = host.workspace.owner(pane.id) {return project}
        return host.root.workers.liveIDs.first{$0.id == pane.id}.flatMap {host.workspace.project($0.project)}
    }
    var storeDirectory:URL {
        let home = URL(fileURLWithPath:host.runtime.environment["HOME"]!,isDirectory:true)
        return home.appendingPathComponent("Library/Application Support/\(appSupportID)/Artwork/v1",isDirectory:true)
    }
    func store(_ project:UUID) -> ArtStore {
        ArtStore(root:storeDirectory.appendingPathComponent(ArtProjectArchive.storageID(project).uuidString,isDirectory:true))
    }
    static var binary:URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("nekyia-canvas")
    }
    func configure(_ project:Project, _ env:inout [String:String]) {
        env["NEKYIA_CANVAS_DIR"] = nil
        env["NEKYIA_CANVAS_HOST"] = nil
        guard available, project.remote == nil, let bin = Self.binary,
              FileManager.default.isExecutableFile(atPath:bin.path) else {return}
        let storage = store(project.id)
        do {try storage.prepare()} catch {return}
        env["NEKYIA_CANVAS_DIR"] = storage.root.path
        env["NEKYIA_CANVAS_HOST"] = bin.path
    }

    func button(desk:Bool) -> Tool {
        let button = Tool("artboard",L("Холст проекта   ⌥⌘C", "Project canvas   ⌥⌘C"),.white) { [weak self] in self?.toggle() }
        if desk {deskButton = button} else {projectButton = button}
        let dot = Surface(2.5)
        dot.layer?.backgroundColor = NSColor.white.cgColor
        dot.frame = CGRect(x:button.bounds.width-7,y:3,width:5,height:5)
        dot.autoresizingMask = [.minXMargin]
        dot.isHidden = !unread
        button.addSubview(dot)
        return button
    }
    private func setUnread(_ value:Bool) {
        unread = value
        for case let b? in [projectButton,deskButton] {
            b.subviews.compactMap{$0 as? Surface}.first?.isHidden = !value
            b.toolTip = value ? L("Холст проекта · новое   ⌥⌘C", "Project canvas · new work   ⌥⌘C") : L("Холст проекта   ⌥⌘C", "Project canvas   ⌥⌘C")
            b.setAccessibilityLabel(b.toolTip)
        }
    }
    private func readKey(_ project:UUID) -> String {"Artwork.read.v1."+ArtProjectArchive.storageID(project).uuidString}
    func seenCards(_ project:UUID) -> Set<String> {
        if let seen = viewed[project] {return seen}
        let seen = Set(host.testing ? [] : UserDefaults.standard.stringArray(forKey:readKey(project)) ?? [])
        viewed[project] = seen
        return seen
    }
    private func trashKey(_ project:UUID) -> String {"Artwork.trash.v1."+ArtProjectArchive.storageID(project).uuidString}
    func unavailable(_ project:UUID) -> Set<String> {
        if discarded[project] == nil {
            discarded[project] = Set(host.testing ? [] : UserDefaults.standard.stringArray(forKey:trashKey(project)) ?? [])
        }
        return (discarded[project] ?? []).union(invalid[project] ?? [])
    }
    func acknowledged(_ project:UUID) -> Set<String> {
        seenCards(project).union(unavailable(project))
    }
    func updateTrash(_ ids:Set<String>, in project:UUID) {
        guard observed == project, panel?.project == project else {return}
        discarded[project] = ids
        if !host.testing {UserDefaults.standard.set(Array(ids),forKey:trashKey(project))}
        setUnread(!currentIDs.isSubset(of:acknowledged(project)))
    }
    func didDisplay(_ ids:Set<String>, in project:UUID) {
        guard observed == project, panel?.project == project else {return}
        let previous = seenCards(project)
        guard !ids.isSubset(of:previous) else {return}
        let seen = previous.union(ids)
        viewed[project] = seen
        if !host.testing {UserDefaults.standard.set(Array(seen),forKey:readKey(project))}
        setUnread(!currentIDs.isSubset(of:acknowledged(project)))
    }
    func observeFocus(force:Bool = false) {
        guard available, host.window != nil else {return}
        let project = panel?.project ?? terminal.flatMap {owner($0)?.id}
        guard force || project != observed else {return}
        epoch += 1
        scan?.cancel()
        scan = nil
        reloadPending = false
        observed = project
        currentIDs.removeAll()
        observer = nil
        replacement = nil
        setUnread(false)
        guard let project else {return}
        let storage = store(project)
        do {
            try storage.prepare()
            try watch(storage,project:project)
        } catch {
            // A storage error must not steal focus from a running CLI.
            if panel != nil {host.info(L("Не удалось открыть хранилище холста.", "Couldn't open the canvas storage."))}
            return
        }
        reload(project)
    }
    private func watch(_ storage:ArtStore, project:UUID) throws {
        observer = try ArtWatcher(root:storage.root) { [weak self] in
            guard let self, self.observed == project else {return}
            if self.observer?.displaced == true {
                self.rebind(project)
                return
            }
            // Let a large read finish before collecting the next burst.
            if self.scan != nil {self.reloadPending = true;return}
            self.reload(project)
        }
    }
    private func rebind(_ project:UUID) {
        guard project == observed else {return}
        observer = nil
        // Install the parent watch before looking up the new directory.
        // Never repair permissions or consume proposals from the old inode.
        replacement = try? ArtWatcher(root:storeDirectory) { [weak self] in
            self?.rebind(project)
        }
        do {
            try watch(store(project),project:project)
            replacement = nil
            reload(project)
        } catch {
            epoch += 1
            scan?.cancel()
            scan = nil
            reloadPending = false
            currentIDs.removeAll()
            setUnread(false)
        }
    }
    func reload(_ project:UUID) {
        guard project == observed else {return}
        reloadPending = false
        if !host.testing, host.window.attachedSheet == nil, let observer, !observer.displaced,
           let url = SkillProposal.consume(observer.descriptor) {
            host.reviewSkill(url,project:project)
        }
        let storage = store(project)
        let reader = panel?.reader
        let delivered = panel?.delivered ?? []
        let focus = panel?.requested
        epoch += 1
        let token = epoch
        scan?.cancel()
        scan = Task { [weak self] in
            defer {
                if let self, self.epoch == token, !Task.isCancelled {
                    self.scan = nil
                    if self.reloadPending { self.reload(project) }
                }
            }
            do {
                // Only settle background badges. User opens and deep links
                // can prepare data while the packaged shell is loading.
                if reader == nil {try await Task.sleep(for:.milliseconds(45))}
                try Task.checkCancellation()
                let (ids,cards,rejected) = try await Task.detached(priority:reader == nil ? .utility : .userInitiated) {
                    if let reader {
                        let cards = try reader.page(storage,including:focus)
                        return (Set(cards.map(\.id)), Optional(try ArtDelivery(cards,excluding:delivered)), Optional(reader.rejected))
                    }
                    return (try storage.ids(),nil as ArtDelivery?, nil as Set<String>?)
                }.value
                guard let self, !Task.isCancelled, self.epoch == token else {return}
                self.currentIDs = ids
                if let rejected {self.invalid[project] = rejected}
                self.setUnread(!ids.isSubset(of:self.acknowledged(project)))
                if let cards {self.panel?.display(cards)}
            } catch is CancellationError {} catch {
                if let self, self.epoch == token {self.panel?.failure(L("Не удалось прочитать работы.", "Couldn't load works."))}
            }
        }
    }
    func toggle() {
        if panel != nil {close();return}
        guard let pane = terminal else { host.info(L("Выбери терминал проекта для работы с холстом.", "Select a project terminal to use the canvas."));return }
        open(from:pane,id:nil)
    }
    func open(from pane:SessionView,id:String?) {
        guard available, let p = owner(pane), pane.window === host.window else {return}
        host.root.closeGraph()
        if let panel,panel.project == p.id,panel.pane === pane {
            panel.requested = id
            reload(p.id)
            return
        }
        guard close() else {return}
        guard !pane.term.isHiddenOrHasHiddenAncestor else {host.info(L("Сначала открой сеанс агента.", "Open an agent session first."));return}
        do {try store(p.id).prepare()} catch {host.info(L("Проверь права на папку холста.", "Check permissions for the canvas folder."));return}
        host.window.prismInput.cancel()
        host.window.canvas?.cancelInput()
        host.window.canvas?.switcher.dismiss()
        host.window.endCommand()
        host.root.stage.clearDrag()
        let next = ArtPanel(self,project:p,pane:pane,id:id)
        panel = next
        next.frame = host.root.bounds
        next.autoresizingMask = [.width,.height]
        host.root.addSubview(next,positioned:.above,relativeTo:nil)
        next.mount()
        observeFocus(force:true)
    }
    @discardableResult
    func close(confirmed:Bool = false) -> Bool {
        guard let old = panel else {return true}
        guard confirmed || old.allowClosingDraft() else {return false}
        old.unmount()
        panel = nil
        old.removeFromSuperview()
        if old.pane.term.window === host.window {_ = host.window.makeFirstResponder(old.pane.term)}
        if !confirmed {observeFocus(force:true)}
        else {scan?.cancel();observer = nil;replacement = nil}
        return true
    }
}
