import AppKit

// Only local repositories can use a Mac Git process or watcher.
enum PrismGitTab: Equatable, Sendable {
    case changes
    case history
}

@MainActor
final class PrismGitPanel: Surface, NSTableViewDataSource, NSTableViewDelegate {
    let project: Project
    var onOpen: ((String) -> Void)?
    var autoWatch = true

    private(set) var snapshot: PrismGitSnapshot?
    private(set) var displayedDiff: PrismGitDiff = .empty
    private(set) var lastError: PrismGitError?
    private(set) var gateError: PrismGitError?
    private(set) var diffError: String?
    private(set) var loading = false
    private(set) var diffLoading = false
    private(set) var currentTab: PrismGitTab = .changes
    private(set) var review = PrismGitReviewState()

    var selection: PrismGitSelection? {
        switch currentTab {
        case .changes: return selectedFile
        case .history: return selectedCommit.map { .commit($0) }
        }
    }

    var openPath: String? {
        guard case .file(_, let path) = selection,
              let snapshot,
              let change = snapshot.changes.first(where: { $0.path == path }) else { return nil }
        return snapshot.openPath(for: change)
    }

    private enum ChangeListRow: Equatable {
        case section(String)
        case entry(PrismGitFileEntry)
    }

    private let paint: Paint
    private let repository: PrismGitRepository?
    private let projectLabel: NSTextField
    private let branchLabel: NSTextField
    private let summaryLabel: NSTextField
    private let branchPill = Surface(6)
    private let stateLabel: NSTextField
    private let seam = Surface()
    private let leftPanel = Surface(10)
    private let rightPanel = Surface(10)
    private let tabs = NSSegmentedControl(labels: [L("Изменения", "Changes"), L("История", "History")],
                                         trackingMode: .selectOne, target: nil, action: nil)
    private let changesScroll = NSScrollView()
    private let historyScroll = NSScrollView()
    private let changesTable = NSTableView()
    private let historyTable = NSTableView()
    private let changesColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("prism.git.changes"))
    private let historyColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("prism.git.history"))
    private let changesEmptyLabel: NSTextField
    private let historyEmptyLabel: NSTextField
    private let diffTitleLabel: NSTextField
    private let diffDetailLabel: NSTextField
    private let diffScroll = NSScrollView()
    private let diffView: PrismGitDiffView
    private let diffMessageLabel: NSTextField

    private lazy var refreshButton: Tool = Tool("arrow.clockwise", L("Обновить сейчас", "Refresh now"), PrismChrome.secondary, size: 16) {
        [weak self] in self?.refresh()
    }
    private lazy var prevButton: Tool = Tool("chevron.left", L("Предыдущий", "Previous"), PrismChrome.secondary, size: 16) {
        [weak self] in self?.selectAdjacent(-1)
    }
    private lazy var nextButton: Tool = Tool("chevron.right", L("Следующий", "Next"), PrismChrome.secondary, size: 16) {
        [weak self] in self?.selectAdjacent(1)
    }
    private lazy var viewedButton: Tool = Tool("eye", L("Отметить просмотренным", "Mark as viewed"), PrismChrome.secondary, size: 16) {
        [weak self] in self?.toggleViewedSelected()
    }
    private lazy var openButton: PrismGitButton = PrismGitButton(L("Открыть в редакторе", "Open in editor"),
                                                                 symbol: "arrow.up.right",
                                                                 ink: PrismChrome.text) {
        [weak self] in self?.openSelectedInEditor()
    }

    private var changeRows = [ChangeListRow]()
    private var selectedFile: PrismGitSelection?
    private var selectedCommit: String?
    private var loadedDiffKey: String?
    private var updatedAt: Date?
    private var scanTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var diffToken = 0
    private var pendingExplicitRefresh = false
    private var pendingAutomaticRefresh = false
    private var updatingTables = false
    private var resetDiffScroll = false
    private var lastListWidth: CGFloat = 0
    private var watcher: PrismGitWatcher?
    private var watchedPathsKey = ""

    init(project: Project) {
        self.project = project
        let paint = Paint(style: DesktopStyle())
        self.paint = paint
        let surfaceColor = paint.panel
        let diffColor = paint.solid.blended(withFraction: 0.22, of: paint.panel) ?? paint.panel
        let name = project.url.lastPathComponent.isEmpty ? project.path : project.url.lastPathComponent
        projectLabel = caption(name, 13, .medium, PrismChrome.text)
        branchLabel = caption("", 12, .medium, PrismChrome.primary)
        summaryLabel = caption("", 12, .regular, PrismChrome.muted)
        stateLabel = NSTextField(wrappingLabelWithString: L("Читаю Git…", "Reading Git…"))
        changesEmptyLabel = NSTextField(wrappingLabelWithString: "")
        historyEmptyLabel = NSTextField(wrappingLabelWithString: "")
        diffTitleLabel = caption("", 13, .medium, PrismChrome.text)
        diffDetailLabel = caption("", 12, .regular, PrismChrome.secondary)
        diffView = PrismGitDiffView(paint: paint, backgroundColor: diffColor)
        diffMessageLabel = NSTextField(wrappingLabelWithString: "")

        let gate = PrismGitProjectGate.validate(project)
        if let gate {
            gateError = gate
            repository = nil
        } else if let station = project.workspaceStation {
            gateError = nil
            repository = PrismGitRepository(station:station)
        } else if PrismGitRunner.defaultExecutable() == nil {
            gateError = .gitUnavailable
            repository = nil
        } else {
            gateError = nil
            repository = PrismGitRepository(projectURL: project.url)
        }

        super.init(12)
        wantsLayer = true
        layer?.cornerRadius = isCanvasLab ? 12 : 0
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = paint.solid.cgColor
        layer?.borderWidth = isCanvasLab ? 1 : 0
        layer?.borderColor = paint.line.cgColor
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Git и ревью · ", "Git and review · ") + name)

        projectLabel.lineBreakMode = .byTruncatingMiddle
        projectLabel.toolTip = project.path
        projectLabel.setAccessibilityLabel(L("Проект ", "Project ") + name)
        summaryLabel.lineBreakMode = .byTruncatingTail
        branchLabel.lineBreakMode = .byTruncatingTail
        branchLabel.alignment = .left
        branchPill.layer?.cornerRadius = PrismChrome.radius
        branchPill.layer?.backgroundColor = PrismChrome.hover.cgColor
        branchPill.layer?.borderColor = PrismChrome.hair.cgColor
        branchPill.layer?.borderWidth = 1
        branchPill.add(branchLabel)
        branchPill.isHidden = true

        stateLabel.font = Prism.font(13, .medium)
        stateLabel.textColor = PrismChrome.secondary
        stateLabel.alignment = .center
        stateLabel.maximumNumberOfLines = 5
        stateLabel.lineBreakMode = .byWordWrapping
        stateLabel.isSelectable = false
        stateLabel.isHidden = true

        for panel in [leftPanel, rightPanel] {
            if !isCanvasLab { panel.layer?.cornerRadius = 0 }
            panel.layer?.backgroundColor = (isCanvasLab ? surfaceColor : PrismChrome.bar).cgColor
            panel.layer?.borderColor = paint.line.cgColor
            panel.layer?.borderWidth = isCanvasLab ? 1 : 0
            panel.layer?.masksToBounds = true
        }

        tabs.selectedSegment = 0
        tabs.segmentDistribution = .fillEqually
        tabs.selectedSegmentBezelColor = PrismChrome.pressed
        tabs.font = Prism.font(12, .medium)
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.setAccessibilityLabel(L("Разделы Git", "Git sections"))
        changesScroll.documentView = nil
        configureTable(changesTable, scroll: changesScroll, column: changesColumn, label: L("Изменённые файлы", "Changed files"))
        configureTable(historyTable, scroll: historyScroll, column: historyColumn, label: L("История коммитов", "Commit history"))

        for label in [changesEmptyLabel, historyEmptyLabel] {
            label.font = Prism.font(12, .regular)
            label.textColor = PrismChrome.muted
            label.alignment = .center
            label.maximumNumberOfLines = 3
            label.lineBreakMode = .byWordWrapping
            label.isSelectable = false
        }
        leftPanel.add(tabs, changesScroll, historyScroll, changesEmptyLabel, historyEmptyLabel)

        diffTitleLabel.lineBreakMode = .byTruncatingMiddle
        diffDetailLabel.lineBreakMode = .byTruncatingTail
        diffScroll.drawsBackground = true
        diffScroll.backgroundColor = diffColor
        diffScroll.borderType = .noBorder
        diffScroll.hasVerticalScroller = true
        diffScroll.hasHorizontalScroller = true
        diffScroll.autohidesScrollers = true
        diffScroll.scrollerStyle = .overlay
        diffScroll.automaticallyAdjustsContentInsets = false
        diffScroll.documentView = diffView
        diffScroll.setAccessibilityLabel(L("Diff", "Diff"))
        diffMessageLabel.font = Prism.font(12, .regular)
        diffMessageLabel.textColor = PrismChrome.secondary
        diffMessageLabel.alignment = .center
        diffMessageLabel.maximumNumberOfLines = 4
        diffMessageLabel.lineBreakMode = .byWordWrapping
        diffMessageLabel.isSelectable = false
        diffMessageLabel.isHidden = true
        rightPanel.add(diffTitleLabel, diffDetailLabel, diffScroll, diffMessageLabel,
                       prevButton, nextButton, viewedButton, openButton)

        seam.layer?.backgroundColor = PrismChrome.hair.cgColor
        for tool in [refreshButton, prevButton, nextButton, viewedButton] { tool.styleToolbar() }
        add(projectLabel, branchPill, summaryLabel, refreshButton, stateLabel, leftPanel, rightPanel,seam)

        updateTabVisibility()
        updateHeader()
        updateDiffChrome()
        updateStateVisibility()
        if gateError == nil {
            refresh()
        } else {
            updateWatcher()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        watcher?.stop()
        scanTask?.cancel()
        diffTask?.cancel()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for event in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                      NSWindow.didChangeOcclusionStateNotification] {
            center.removeObserver(self, name: event, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(windowVisibilityChanged(_:)), name: event, object: window)
            }
        }
        if snapshot != nil { pendingAutomaticRefresh = true }
        visibilityChanged()
    }

    override func viewDidHide() {
        super.viewDidHide()
        visibilityChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        visibilityChanged()
    }

    @objc private func windowVisibilityChanged(_ note: Notification) { visibilityChanged() }

    private var isPanelVisible: Bool {
        guard let window else { return false }
        return !isHiddenOrHasHiddenAncestor && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    private func visibilityChanged() {
        // Resume watching before scanning so edits during catch-up are observed.
        updateWatcher()
        if !isPanelVisible, autoWatch, project.station == nil, gateError == nil {
            pendingAutomaticRefresh = true
        }
        runPendingRefresh()
    }

    private func runPendingRefresh() {
        guard !loading else { return }
        if pendingExplicitRefresh || (pendingAutomaticRefresh && isPanelVisible) {
            refresh()
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: - Public API

    func refresh() {
        guard gateError == nil, let repository else { return }
        if loading {
            pendingExplicitRefresh = true
            return
        }
        pendingExplicitRefresh = false
        if isPanelVisible { pendingAutomaticRefresh = false }
        loading = true
        updateHeader()
        updateStateVisibility()
        let task = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { () -> Result<PrismGitSnapshot, PrismGitError> in
                do {
                    return .success(try repository.loadSnapshot())
                } catch let error as PrismGitError {
                    return .failure(error)
                } catch {
                    return .failure(.commandFailed(error.localizedDescription))
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.finishRefresh(result)
        }
        scanTask = task
    }

    func selectFile(path: String, side: PrismGitSide = .unstaged) {
        guard let snapshot, snapshot.changes.contains(where: { $0.path == path && $0.kind(for: side) != nil })
        else { return }
        selectedFile = .file(side, path)
        currentTab = .changes
        tabs.selectedSegment = 0
        updateTabVisibility()
        syncTableSelection(scroll: true)
        selectionChanged()
    }

    func selectCommit(hash: String) {
        guard let snapshot, snapshot.commits.contains(where: { $0.hash == hash }) else { return }
        selectedCommit = hash
        currentTab = .history
        tabs.selectedSegment = 1
        updateTabVisibility()
        syncTableSelection(scroll: true)
        selectionChanged()
    }

    func openSelectedInEditor() {
        guard let path = openPath else { return }
        onOpen?(path)
    }

    func isViewed(side: PrismGitSide, path: String) -> Bool {
        guard let snapshot,
              let change = snapshot.changes.first(where: { $0.path == path }),
              let signature = change.signature(for: side) else { return false }
        return review.isViewed(side: side, path: path, signature: signature)
    }

    func toggleViewed(side: PrismGitSide, path: String) {
        guard let snapshot,
              let change = snapshot.changes.first(where: { $0.path == path }),
              let signature = change.signature(for: side) else { return }
        review.toggle(side: side, path: path, signature: signature)
        updatingTables = true
        if let row = changeRowIndex(side: side, path: path) {
            changesTable.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        }
        syncTableSelection(scroll: false)
        updatingTables = false
        updateHeader()
        updateDiffChrome()
        needsLayout = true
    }

    func toggleViewedSelected() {
        guard case .file(let side, let path) = selection else { return }
        toggleViewed(side: side, path: path)
    }

    func waitForPendingWork() async {
        var turns = 0
        while turns < 2000 {
            if let task = scanTask {
                await task.value
                continue
            }
            if let task = diffTask {
                await task.value
                continue
            }
            if !loading && !diffLoading { return }
            await Task.yield()
            turns += 1
        }
    }

    // MARK: - Refresh and state

    private func finishRefresh(_ result: Result<PrismGitSnapshot, PrismGitError>) {
        loading = false
        scanTask = nil
        switch result {
        case .success(let next):
            lastError = nil
            updatedAt = Date()
            applySnapshot(next)
        case .failure(let error):
            lastError = error
            updateHeader()
            updateStateVisibility()
            updateDiffChrome()
        }
        runPendingRefresh()
    }

    private func applySnapshot(_ next: PrismGitSnapshot) {
        let previous = snapshot
        let oldSelection = selection
        let previousChangeRows = changeRows
        snapshot = next
        review.reconcile(with: next)
        rebuildChangeRows()

        if let file = selectedFile, !changeRowExists(file) {
            selectedFile = nil
        }
        if let commit = selectedCommit, !next.commits.contains(where: { $0.hash == commit }) {
            selectedCommit = nil
        }
        if selectedFile == nil {
            selectedFile = firstEntrySelection()
        }
        if selectedCommit == nil {
            selectedCommit = next.commits.first?.hash
        }
        if previous == nil, next.changes.isEmpty, !next.commits.isEmpty {
            currentTab = .history
            tabs.selectedSegment = 1
        } else {
            tabs.selectedSegment = currentTab == .history ? 1 : 0
        }

        let reloadChanges = previous == nil || previousChangeRows != changeRows
        let reloadHistory = previous == nil
            || previous?.commits != next.commits
            || previous?.branch.oid != next.branch.oid
        updatingTables = true
        if reloadChanges { changesTable.reloadData() }
        if reloadHistory { historyTable.reloadData() }
        syncTableSelection(scroll: oldSelection != selection)
        updatingTables = false
        updateTabVisibility()
        updateHeader()
        updateStateVisibility()
        updateWatcher()

        let nextSelection = selection
        let key = nextSelection.flatMap { diffKey(for: $0, snapshot: next) }
        if let nextSelection, let key {
            if key != loadedDiffKey {
                loadDiff(nextSelection, key: key)
            }
        } else {
            clearDiff(loading: false, error: nil)
        }
        updateDiffChrome()
        needsLayout = true
    }

    private func rebuildChangeRows() {
        guard let snapshot else {
            changeRows = []
            return
        }
        var conflicts = [PrismGitFileEntry]()
        var staged = [PrismGitFileEntry]()
        var unstaged = [PrismGitFileEntry]()
        for change in snapshot.changes {
            if change.isUnmerged {
                if let kind = change.unstaged, let signature = change.unstagedSignature {
                    conflicts.append(PrismGitFileEntry(side: .unstaged, change: change,
                                                       kind: kind, signature: signature))
                }
                continue
            }
            if let kind = change.staged, let signature = change.stagedSignature {
                staged.append(PrismGitFileEntry(side: .staged, change: change,
                                                kind: kind, signature: signature))
            }
            if let kind = change.unstaged, let signature = change.unstagedSignature {
                unstaged.append(PrismGitFileEntry(side: .unstaged, change: change,
                                                  kind: kind, signature: signature))
            }
        }
        var rows = [ChangeListRow]()
        if !conflicts.isEmpty {
            rows.append(.section(L("Конфликты · \(conflicts.count)", "Conflicts · \(conflicts.count)")))
            rows.append(contentsOf: conflicts.map { .entry($0) })
        }
        if !staged.isEmpty {
            rows.append(.section(L("Индекс · \(staged.count)", "Staged · \(staged.count)")))
            rows.append(contentsOf: staged.map { .entry($0) })
        }
        if !unstaged.isEmpty {
            rows.append(.section(L("Рабочая копия · \(unstaged.count)", "Unstaged · \(unstaged.count)")))
            rows.append(contentsOf: unstaged.map { .entry($0) })
        }
        changeRows = rows
    }

    private func firstEntrySelection() -> PrismGitSelection? {
        for row in changeRows {
            if case .entry(let entry) = row { return entry.selection }
        }
        return nil
    }

    private func changeRowExists(_ selection: PrismGitSelection) -> Bool {
        guard case .file(let side, let path) = selection else { return false }
        return changeRowIndex(side: side, path: path) != nil
    }

    private func changeRowIndex(side: PrismGitSide, path: String) -> Int? {
        changeRows.firstIndex { row in
            if case .entry(let entry) = row {
                return entry.side == side && entry.path == path
            }
            return false
        }
    }

    private func syncTableSelection(scroll: Bool) {
        let previous = updatingTables
        updatingTables = true
        defer { updatingTables = previous }
        if let file = selectedFile, case .file(let side, let path) = file,
           let row = changeRowIndex(side: side, path: path) {
            changesTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if scroll { changesTable.scrollRowToVisible(row) }
        } else {
            changesTable.deselectAll(nil)
        }
        if let commit = selectedCommit,
           let commits = snapshot?.commits,
           let row = commits.firstIndex(where: { $0.hash == commit }) {
            historyTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if scroll { historyTable.scrollRowToVisible(row) }
        } else {
            historyTable.deselectAll(nil)
        }
    }

    private func updateWatcher() {
        guard project.station == nil, isPanelVisible, autoWatch, gateError == nil, let snapshot else {
            watcher?.stop()
            watchedPathsKey = ""
            return
        }
        let key = snapshot.watchPaths.joined(separator: "\u{0}")
        if watcher == nil {
            watcher = PrismGitWatcher { [weak self] in
                guard let self, self.autoWatch else { return }
                self.pendingAutomaticRefresh = true
                self.runPendingRefresh()
            }
        }
        if key != watchedPathsKey {
            watchedPathsKey = key
            watcher?.update(paths: snapshot.watchPaths)
        }
    }

    // MARK: - Selection and diff loading

    private func selectionChanged() {
        let selected = selection
        if let selected, let snapshot, let key = diffKey(for: selected, snapshot: snapshot) {
            if key != loadedDiffKey {
                loadDiff(selected, key: key)
            }
        } else {
            clearDiff(loading: false, error: nil)
        }
        updateDiffChrome()
        needsLayout = true
    }

    private func diffKey(for selection: PrismGitSelection, snapshot: PrismGitSnapshot) -> String? {
        switch selection {
        case .file(let side, let path):
            guard let change = snapshot.changes.first(where: { $0.path == path }),
                  let signature = change.signature(for: side) else { return nil }
            return "file|\(side.rawValue)|\(path)|\(signature)"
        case .commit(let hash):
            return "commit|\(hash)"
        }
    }

    private func loadDiff(_ selection: PrismGitSelection, key: String) {
        guard let repository, let snapshot else {
            clearDiff(loading: false, error: nil)
            return
        }
        diffToken += 1
        let token = diffToken
        diffTask?.cancel()
        diffLoading = true
        diffError = nil
        loadedDiffKey = nil
        displayedDiff = .empty
        diffView.setDiff(.empty)
        resetDiffScroll = true
        updateDiffChrome()
        let task = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { () -> Result<PrismGitDiff, PrismGitError> in
                do {
                    return .success(try repository.loadDiff(snapshot: snapshot, selection: selection))
                } catch let error as PrismGitError {
                    return .failure(error)
                } catch {
                    return .failure(.commandFailed(error.localizedDescription))
                }
            }.value
            guard let self, !Task.isCancelled, token == self.diffToken else { return }
            self.diffTask = nil
            self.diffLoading = false
            switch result {
            case .success(let diff):
                self.diffError = nil
                self.displayedDiff = diff
                self.loadedDiffKey = key
                self.diffView.setDiff(diff)
                self.resetDiffScroll = true
            case .failure(let error):
                self.displayedDiff = .empty
                self.diffError = error.errorDescription ?? L("Не удалось получить diff.", "Couldn't load the diff.")
                self.diffView.setDiff(.empty)
                self.resetDiffScroll = true
            }
            self.updateDiffChrome()
            self.needsLayout = true
        }
        diffTask = task
    }

    private func clearDiff(loading: Bool, error: String?) {
        diffToken += 1
        diffTask?.cancel()
        diffTask = nil
        diffLoading = loading
        diffError = error
        loadedDiffKey = nil
        displayedDiff = .empty
        diffView.setDiff(.empty)
        resetDiffScroll = true
    }

    @objc private func tableDoubleClicked(_ sender: NSTableView) {
        guard sender === changesTable else { return }
        let row = sender.clickedRow
        guard row >= 0, changeRows.indices.contains(row), case .entry(let entry) = changeRows[row] else { return }
        selectedFile = entry.selection
        selectionChanged()
        openSelectedInEditor()
    }

    @objc private func tabChanged() {
        currentTab = tabs.selectedSegment == 1 ? .history : .changes
        updateTabVisibility()
        syncTableSelection(scroll: true)
        selectionChanged()
    }

    private func selectAdjacent(_ delta: Int) {
        switch currentTab {
        case .changes:
            let rows = changeRows.indices.filter {
                if case .entry = changeRows[$0] { return true }
                return false
            }
            guard !rows.isEmpty else { return }
            let current = selectedFile.flatMap { file -> Int? in
                guard case .file(let side, let path) = file else { return nil }
                return changeRowIndex(side: side, path: path)
            }
            let position = current.flatMap { rows.firstIndex(of: $0) }
            let nextPosition: Int
            if let position {
                nextPosition = min(max(position + delta, 0), rows.count - 1)
            } else {
                nextPosition = delta < 0 ? rows.count - 1 : 0
            }
            if case .entry(let entry) = changeRows[rows[nextPosition]] {
                selectedFile = entry.selection
            }
        case .history:
            guard let commits = snapshot?.commits, !commits.isEmpty else { return }
            let current = selectedCommit.flatMap { commit in commits.firstIndex(where: { $0.hash == commit }) }
            let nextPosition: Int
            if let current {
                nextPosition = min(max(current + delta, 0), commits.count - 1)
            } else {
                nextPosition = delta < 0 ? commits.count - 1 : 0
            }
            selectedCommit = commits[nextPosition].hash
        }
        syncTableSelection(scroll: true)
        selectionChanged()
    }

    // MARK: - Table delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === changesTable { return changeRows.count }
        if tableView === historyTable { return snapshot?.commits.count ?? 0 }
        return 0
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === changesTable {
            guard changeRows.indices.contains(row) else { return 24 }
            switch changeRows[row] {
            case .section: return 28
            case .entry: return 44
            }
        }
        return 46
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === changesTable {
            guard changeRows.indices.contains(row) else { return false }
            if case .section = changeRows[row] { return false }
            return true
        }
        return true
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if tableView === changesTable, changeRows.indices.contains(row), case .section = changeRows[row] {
            return NSTableRowView(frame:.zero)
        }
        return PrismListRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === changesTable {
            guard changeRows.indices.contains(row) else { return nil }
            switch changeRows[row] {
            case .section(let title):
                return PrismGitSectionCell(title: title, paint: paint)
            case .entry(let entry):
                let viewed = review.isViewed(side: entry.side, path: entry.path, signature: entry.signature)
                let side = entry.side
                let path = entry.path
                return PrismGitChangeCell(entry: entry, viewed: viewed, paint: paint) { [weak self] in
                    self?.toggleViewed(side: side, path: path)
                }
            }
        }
        guard let commits = snapshot?.commits, commits.indices.contains(row) else { return nil }
        let commit = commits[row]
        let isHead = snapshot?.branch.oid == commit.hash
        return PrismGitCommitCell(commit: commit, isHead: isHead, paint: paint)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingTables, let table = notification.object as? NSTableView else { return }
        if table === changesTable {
            let row = table.selectedRow
            guard row >= 0, changeRows.indices.contains(row), case .entry(let entry) = changeRows[row] else { return }
            selectedFile = entry.selection
            if currentTab != .changes { return }
            selectionChanged()
        } else if table === historyTable {
            let row = table.selectedRow
            guard let commits = snapshot?.commits, commits.indices.contains(row) else { return }
            selectedCommit = commits[row].hash
            if currentTab != .history { return }
            selectionChanged()
        }
    }

    // MARK: - Header, labels, visibility

    private func viewedCount() -> Int {
        guard let snapshot else { return 0 }
        var count = 0
        for change in snapshot.changes {
            if change.hasStaged, let signature = change.stagedSignature,
               review.isViewed(side: .staged, path: change.path, signature: signature) {
                count += 1
            }
            if change.hasUnstaged, let signature = change.unstagedSignature,
               review.isViewed(side: .unstaged, path: change.path, signature: signature) {
                count += 1
            }
        }
        return count
    }

    private func updateHeader() {
        if gateError != nil {
            branchPill.isHidden = true
            summaryLabel.stringValue = " "
            summaryLabel.toolTip = nil
        } else if let snapshot {
            branchPill.isHidden = false
            var branchText = snapshot.branch.displayName
            if let sync = snapshot.branch.syncText { branchText += " · " + sync }
            branchLabel.stringValue = branchText
            branchLabel.toolTip = branchText
            branchLabel.setAccessibilityLabel(L("Ветка ", "Branch ") + branchText)
        } else {
            branchPill.isHidden = true
        }

        guard gateError == nil else { return }
        var parts = [String]()
        if loading { parts.append(L("Обновляю…", "Refreshing…")) }
        if let lastError {
            parts.append(lastError.errorDescription ?? L("Ошибка Git", "Git error"))
        }
        if let snapshot {
            if snapshot.changes.isEmpty {
                parts.append(L("Рабочее дерево чистое", "Working tree is clean"))
            } else {
                let staged = snapshot.stagedCount
                let unstaged = snapshot.unstagedCount
                parts.append(L("Индекс: \(staged)", "Staged: \(staged)"))
                parts.append(L("Рабочая копия: \(unstaged)", "Unstaged: \(unstaged)"))
                let total = staged + unstaged
                parts.append(L("Просмотрено \(viewedCount()) из \(total)", "Viewed \(viewedCount()) of \(total)"))
            }
        }
        if let updatedAt, !loading {
            parts.append(L("обновлено \(PrismGitFormat.time(updatedAt))", "updated \(PrismGitFormat.time(updatedAt))"))
        }
        let text = parts.isEmpty ? " " : parts.joined(separator: " · ")
        summaryLabel.stringValue = text
        summaryLabel.toolTip = text
        summaryLabel.textColor = lastError != nil ? NSColor.systemOrange : PrismChrome.muted
        summaryLabel.setAccessibilityLabel(text)
        needsLayout = true
    }

    private func updateStateVisibility() {
        let showState = snapshot == nil
        stateLabel.isHidden = !showState
        leftPanel.isHidden = showState
        rightPanel.isHidden = showState
        guard showState else { return }
        if let gateError {
            stateLabel.stringValue = gateError.errorDescription ?? L("Git недоступен.", "Git is unavailable.")
            stateLabel.textColor = NSColor.systemOrange
        } else if let lastError {
            stateLabel.stringValue = lastError.errorDescription ?? L("Не удалось прочитать Git.", "Couldn't read Git.")
            stateLabel.textColor = NSColor.systemOrange
        } else if loading {
            stateLabel.stringValue = L("Читаю Git…", "Reading Git…")
            stateLabel.textColor = PrismChrome.secondary
        } else {
            stateLabel.stringValue = L("Нет данных Git.", "No Git data.")
            stateLabel.textColor = PrismChrome.secondary
        }
        needsLayout = true
    }

    private func updateTabVisibility() {
        needsLayout = true
        changesScroll.isHidden = currentTab != .changes
        historyScroll.isHidden = currentTab != .history
        changesEmptyLabel.isHidden = currentTab != .changes || !changeRows.isEmpty
        historyEmptyLabel.isHidden = currentTab != .history || !(snapshot?.commits.isEmpty ?? true)
        if let snapshot {
            if changeRows.isEmpty {
                changesEmptyLabel.stringValue = snapshot.changes.isEmpty
                    ? L("Нет изменений\nРабочее дерево чистое", "No changes\nWorking tree is clean")
                    : L("Изменений нет", "No changes")
            }
            if snapshot.commits.isEmpty {
                historyEmptyLabel.stringValue = snapshot.historyNote ?? L("Коммитов пока нет", "No commits yet")
            }
        }
    }

    private func updateDiffChrome() {
        let selected = selection
        if case .file(let side, let path) = selected,
           let snapshot,
           let change = snapshot.changes.first(where: { $0.path == path }),
           let kind = change.kind(for: side) {
            diffTitleLabel.stringValue = change.displayPath
            diffTitleLabel.toolTip = change.displayPath
            diffTitleLabel.setAccessibilityLabel(change.displayPath)
            var detail = side.title + " · " + kind.title
            if !displayedDiff.summary.isEmpty { detail += " · " + displayedDiff.summary }
            if diffLoading { detail += L(" · загрузка…", " · loading…") }
            let viewed = isViewed(side: side, path: path)
            if viewed { detail += L(" · просмотрено", " · viewed") }
            diffDetailLabel.stringValue = detail
            diffDetailLabel.toolTip = diffTitleLabel.stringValue + "\n" + detail
            diffDetailLabel.setAccessibilityLabel(detail)
            viewedButton.isEnabled = true
            viewedButton.held = viewed
            let help = viewed ? L("Снять отметку просмотренного", "Unmark as viewed") : L("Отметить просмотренным", "Mark as viewed")
            viewedButton.toolTip = help
            viewedButton.setAccessibilityLabel(help)
            openButton.isEnabled = true
            openButton.toolTip = L("Открыть в редакторе: ", "Open in editor: ") + (snapshot.openPath(for: change))
        } else if case .commit(let hash) = selected,
                  let snapshot,
                  let commit = snapshot.commits.first(where: { $0.hash == hash }) {
            let title = (commit.isMerge ? L("Слияние · ", "Merge · ") : "") + commit.subject
            diffTitleLabel.stringValue = title
            diffTitleLabel.toolTip = title
            diffTitleLabel.setAccessibilityLabel(title)
            var detail = commit.shortHash
            if !commit.author.isEmpty { detail += " · " + commit.author }
            let date = PrismGitFormat.commitDate(commit)
            if !date.isEmpty { detail += " · " + date }
            if !displayedDiff.summary.isEmpty { detail += " · " + displayedDiff.summary }
            if diffLoading { detail += L(" · загрузка…", " · loading…") }
            diffDetailLabel.stringValue = detail
            diffDetailLabel.toolTip = title + "\n" + detail
            diffDetailLabel.setAccessibilityLabel(detail)
            viewedButton.isEnabled = false
            viewedButton.held = false
            viewedButton.toolTip = L("Отметки просмотра доступны для файлов", "Viewed marks are available for files only")
            openButton.isEnabled = false
            openButton.toolTip = L("Выберите файл в изменениях", "Select a file in Changes")
        } else {
            diffTitleLabel.stringValue = ""
            diffTitleLabel.toolTip = nil
            diffDetailLabel.stringValue = ""
            diffDetailLabel.toolTip = nil
            viewedButton.isEnabled = false
            viewedButton.held = false
            openButton.isEnabled = false
            openButton.toolTip = L("Выберите файл", "Select a file")
        }
        updateNavigationButtons()
        updateDiffMessage()
    }

    private func updateNavigationButtons() {
        if currentTab == .changes {
            let entries = changeRows.compactMap { row -> PrismGitFileEntry? in
                if case .entry(let entry) = row { return entry }
                return nil
            }
            let index = entries.firstIndex(where: { entry in
                if case .file(let side, let path) = selectedFile {
                    return entry.side == side && entry.path == path
                }
                return false
            })
            prevButton.isEnabled = index.map { $0 > 0 } ?? !entries.isEmpty
            nextButton.isEnabled = index.map { $0 < entries.count - 1 } ?? !entries.isEmpty
        } else {
            let count = snapshot?.commits.count ?? 0
            let index = selectedCommit.flatMap { commit in
                snapshot?.commits.firstIndex(where: { $0.hash == commit })
            }
            prevButton.isEnabled = index.map { $0 > 0 } ?? (count > 0)
            nextButton.isEnabled = index.map { $0 < count - 1 } ?? (count > 0)
        }
        prevButton.toolTip = currentTab == .changes ? L("Предыдущий файл", "Previous file") : L("Предыдущий коммит", "Previous commit")
        nextButton.toolTip = currentTab == .changes ? L("Следующий файл", "Next file") : L("Следующий коммит", "Next commit")
    }

    private func updateDiffMessage() {
        guard snapshot != nil else {
            diffMessageLabel.isHidden = true
            return
        }
        var message: String?
        var isError = false
        if diffLoading {
            message = L("Загружаю diff…", "Loading diff…")
        } else if let diffError {
            message = diffError
            isError = true
        } else if let selected = selection {
            if displayedDiff.isEmpty {
                switch selected {
                case .file: message = L("Нет различий для этого файла.", "No differences for this file.")
                case .commit: message = L("В коммите нет текстового патча.", "This commit has no text patch.")
                }
            }
        } else if currentTab == .changes {
            message = (snapshot?.changes.isEmpty == true)
                ? L("Рабочее дерево чистое.\nИзменений нет.", "Working tree is clean.\nNo changes.")
                : L("Выберите файл слева.", "Select a file on the left.")
        } else {
            message = (snapshot?.commits.isEmpty == true)
                ? L("Коммитов пока нет.", "No commits yet.")
                : L("Выберите коммит слева.", "Select a commit on the left.")
        }
        if let message {
            diffMessageLabel.stringValue = message
            diffMessageLabel.textColor = isError ? NSColor.systemOrange : PrismChrome.secondary
            diffMessageLabel.isHidden = false
        } else {
            diffMessageLabel.isHidden = true
        }
    }

    // MARK: - Layout

    private func configureTable(_ table: NSTableView, scroll: NSScrollView,
                                column: NSTableColumn, label: String) {
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(tableDoubleClicked(_:))
        table.setAccessibilityLabel(label)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table
        table.frame = CGRect(x: 0, y: 0, width: 100, height: 1)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }
        let compact = width < 640
        let inset: CGFloat = compact ? 12 : 16
        let framed = superview is DeskToolFrame
        let headerHeight: CGFloat = framed ? (compact ? 54 : 36) : 58
        projectLabel.isHidden = framed
        refreshButton.frame = CGRect(x: width - inset - 28, y: 6, width: 28, height: 28)
        projectLabel.frame = CGRect(x: inset, y: 11,
                                    width: max(20, refreshButton.frame.minX - 8 - inset), height: 18)

        if !branchPill.isHidden, !branchLabel.stringValue.isEmpty {
            let available = max(60, width - inset * 2)
            let textWidth = ceil(branchLabel.intrinsicContentSize.width)
            let pillWidth = min(max(52, textWidth + 18), min(230, available * 0.55))
            branchPill.frame = CGRect(x: inset, y: 34, width: pillWidth, height: 20)
            branchLabel.frame = CGRect(x: 9, y: 2, width: max(0, pillWidth - 18), height: 16)
            summaryLabel.frame = CGRect(x: branchPill.frame.maxX + 10, y: 35,
                                        width: max(0, width - inset - (branchPill.frame.maxX + 10)), height: 16)
        } else {
            summaryLabel.frame = CGRect(x: inset, y: 35, width: max(0, width - inset * 2), height: 16)
        }

        if framed {
            let hasBranch = !branchPill.isHidden && !branchLabel.stringValue.isEmpty
            if hasBranch {
                var pill = branchPill.frame
                pill.origin.y = 8
                pill.size.width = min(pill.width, max(0, width - inset * 2 - 36))
                branchPill.frame = pill
                branchLabel.frame.size.width = max(0, pill.width - 18)
            }
            refreshButton.frame.origin.y = 3
            let start = compact || !hasBranch ? inset : branchPill.frame.maxX + 10
            let end = compact ? width - inset : refreshButton.frame.minX - 8
            summaryLabel.frame = CGRect(x: start, y: compact ? 31 : 10, width: max(0, end - start), height: 16)
        }
        let contentY = headerHeight
        let contentHeight = max(0, height - contentY - inset)
        seam.isHidden = snapshot == nil || isCanvasLab
        if snapshot == nil {
            stateLabel.frame = CGRect(x: inset + 16, y: contentY + max(20, (contentHeight - 76) / 2),
                                      width: max(40, width - (inset + 16) * 2), height: 76)
            return
        }

        let sidebarWidth = min(340, max(184, floor((width - inset * 2) * 0.27)))
        leftPanel.frame = CGRect(x: inset, y: contentY, width: sidebarWidth, height: contentHeight)
        rightPanel.frame = CGRect(x: leftPanel.frame.maxX + 10, y: contentY,
                                  width: max(0, width - inset - (leftPanel.frame.maxX + 10)),
                                  height: contentHeight)

        if !isCanvasLab {
            let space = max(0,height-contentY)
            if width < 465 {
                // Leave room for the patch in a narrow split; both lists scroll.
                let header = min(space, max(44, min(144,floor(space*0.42))))
                leftPanel.frame = CGRect(x:0,y:contentY,width:width,height:header)
                seam.frame = CGRect(x:0,y:leftPanel.frame.maxY,width:width,height:1)
                rightPanel.frame = CGRect(x:0,y:seam.frame.maxY,width:width,height:max(0,space-header-1))
            } else {
                leftPanel.frame = CGRect(x:0,y:contentY,width:sidebarWidth,height:space)
                seam.frame = CGRect(x:sidebarWidth,y:contentY,width:1,height:space)
                rightPanel.frame = CGRect(x:sidebarWidth+1,y:contentY,width:width-sidebarWidth-1,height:space)
            }
        }
        let lw = leftPanel.bounds.width
        let lh = leftPanel.bounds.height
        let pad: CGFloat = 8
        tabs.frame = CGRect(x: pad, y: 8, width: max(20, lw - pad * 2), height: 28)
        let listY: CGFloat = 44
        let listHeight = max(0, lh - listY - 6)
        let listWidth = max(10, lw - 4)
        changesScroll.frame = CGRect(x: 2, y: listY, width: listWidth, height: listHeight)
        historyScroll.frame = CGRect(x: 2, y: listY, width: listWidth, height: listHeight)
        let emptyFrame = CGRect(x: 12, y: listY + max(16, (listHeight - 42) / 2),
                                width: max(0, lw - 24), height: 42)
        changesEmptyLabel.frame = emptyFrame
        historyEmptyLabel.frame = emptyFrame

        let newTableWidth = max(10, changesScroll.contentSize.width)
        changesColumn.width = newTableWidth
        historyColumn.width = newTableWidth
        changesTable.frame.size.width = newTableWidth
        historyTable.frame.size.width = newTableWidth
        if abs(newTableWidth - lastListWidth) > 0.5 {
            lastListWidth = newTableWidth
            // Column width changes are handled by the table; reloading keeps
            // custom cell frames aligned after an adaptive resize.
            updatingTables = true
            changesTable.reloadData()
            historyTable.reloadData()
            syncTableSelection(scroll: false)
            updatingTables = false
        }

        let rw = rightPanel.bounds.width
        let rh = rightPanel.bounds.height
        let rpad: CGFloat = 12
        let controlSize: CGFloat = 28
        let controlGap: CGFloat = 4
        let openGap: CGFloat = 10
        let shortOpenWidth: CGFloat = 84
        let longOpenWidth: CGFloat = 172
        let minPathWidth: CGFloat = 140
        let pathIfLong = rw - rpad - longOpenWidth - openGap - controlSize - controlGap
            - controlSize - controlGap - controlSize - 8 - rpad
        let rCompact = pathIfLong < minPathWidth
        openButton.updateTitle(rCompact ? L("Открыть", "Open") : L("Открыть в редакторе", "Open in editor"))
        openButton.setAccessibilityLabel(L("Открыть в редакторе", "Open in editor"))
        let openWidth: CGFloat = rCompact ? shortOpenWidth : longOpenWidth
        var x = rw - rpad
        openButton.frame = CGRect(x: x - openWidth, y: 9, width: openWidth, height: 28)
        openButton.isHidden = currentTab == .history
        viewedButton.isHidden = currentTab == .history
        if !openButton.isHidden { x = openButton.frame.minX - openGap }
        viewedButton.frame = CGRect(x: x - controlSize, y: 9, width: controlSize, height: controlSize)
        if !viewedButton.isHidden { x -= controlSize + controlGap }
        nextButton.frame = CGRect(x: x - controlSize, y: 9, width: controlSize, height: controlSize)
        x -= controlSize + controlGap
        prevButton.frame = CGRect(x: x - controlSize, y: 9, width: controlSize, height: controlSize)
        x -= controlSize + 8
        let titleWidth = max(0, x - rpad)
        diffTitleLabel.frame = CGRect(x: rpad, y: 7, width: titleWidth, height: 18)
        diffDetailLabel.frame = CGRect(x: rpad, y: 24, width: titleWidth, height: 16)
        diffScroll.frame = CGRect(x: 0, y: 46, width: rw, height: max(0, rh - 46))
        diffMessageLabel.frame = CGRect(x: 18, y: diffScroll.frame.minY + max(16, (diffScroll.frame.height - 54) / 2),
                                        width: max(20, rw - 36), height: 54)
        updateDiffDocumentSize()
    }

    private func updateDiffDocumentSize() {
        let viewport = diffScroll.contentSize
        guard viewport.width > 1 else { return }
        let width = max(viewport.width, diffView.preferredWidth)
        let height = max(viewport.height, diffView.contentHeight)
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        if diffView.frame != target { diffView.frame = target }
        if resetDiffScroll {
            resetDiffScroll = false
            diffScroll.contentView.scroll(to: .zero)
            diffScroll.reflectScrolledClipView(diffScroll.contentView)
        }
    }
}
