import AppKit
import Darwin

/// Project file tree for a narrow side panel or canvas tile.
@MainActor
final class PrismFilesPanel: Surface, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let project: Project
    private let paint: Paint
    private let backend: (any PrismFileBackend)?
    private let backendError: PrismFileError?

    private let titleLabel: NSTextField
    private let statusLabel: NSTextField
    private let messageLabel: NSTextField
    private let searchField = NSSearchField()
    private let rule = Surface()
    private let scroll = NSScrollView()
    private let table = PrismFilesTable()
    private lazy var refreshTool: Tool = Tool("arrow.clockwise", L("Обновить список файлов", "Refresh file list"),
                                              PrismChrome.secondary, size: 16) { [weak self] in self?.refresh() }

    private var tree = PrismFilesTreeModel()
    private var rows: [PrismFilesTreeRow] = []
    private var rowDirectoryCount = 0
    private var loadTasks: [String: Task<Void, Never>] = [:]
    private var generation = 0
    private var selectedPath: String?
    private var isProgrammaticSelection = false

    private var query = ""
    private var searchResults: [PrismFileEntry]?
    private var searchTruncated = false
    private var searchLoading = false
    private var searchError: PrismFileError?
    private var debounceTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0

    /// Called with a validated relative path on double click or Return.
    var onOpen: ((String) -> Void)?

    init(project: Project) {
        self.project = project
        let style = Paint(style: DesktopStyle())
        paint = style
        titleLabel = caption(L("Файлы", "Files"), 13, .medium, PrismChrome.text)
        statusLabel = caption("", 12, .regular, PrismChrome.muted)
        messageLabel = NSTextField(wrappingLabelWithString: "")
        messageLabel.font = Prism.font(12, .regular)
        messageLabel.textColor = PrismChrome.secondary
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 4
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.isSelectable = false
        messageLabel.isHidden = true

        let made = PrismFileBackendFactory.make(for: project)
        switch made {
        case .success(let value):
            backend = value
            backendError = nil
        case .failure(let error):
            backend = nil
            backendError = error
        }
        super.init(isCanvasLab ? 10 : 0)

        layer?.backgroundColor = (isCanvasLab ? style.panel : PrismChrome.bar).cgColor
        layer?.borderWidth = isCanvasLab ? 1 : 0
        layer?.borderColor = style.line.cgColor
        layer?.masksToBounds = true
        frame = CGRect(x: 0, y: 0, width: 264, height: 460)
        autoresizingMask = [.width, .height]

        titleLabel.toolTip = project.remote == nil ? project.path : project.title
        titleLabel.setAccessibilityLabel(L("Файлы проекта", "Project files"))
        refreshTool.setAccessibilityLabel(L("Обновить список файлов", "Refresh file list"))
        refreshTool.isEnabled = backend != nil
        refreshTool.alphaValue = backend == nil ? 0.35 : 1

        searchField.placeholderString = L("Поиск файлов", "Search files")
        searchField.font = Prism.font(13, .medium)
        searchField.textColor = PrismChrome.text
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchSubmitted)
        searchField.setAccessibilityLabel(L("Поиск файлов", "Search files"))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.resizingMask = .autoresizingMask
        column.width = 260
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowHeight = 24
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.focusRingType = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked)
        table.onOpen = { [weak self] in self?.openSelected() }
        table.onCollapse = { [weak self] in self?.collapseSelected() }
        table.onExpand = { [weak self] in self?.expandSelected() }
        table.setAccessibilityLabel(L("Файлы проекта", "Project files"))

        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table

        rule.layer?.backgroundColor = PrismChrome.hair.cgColor
        refreshTool.styleToolbar()
        add(rule, titleLabel, refreshTool, searchField, scroll, messageLabel, statusLabel)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        debounceTask?.cancel()
        searchTask?.cancel()
        for task in loadTasks.values { task.cancel() }
    }

    // MARK: - Public

    /// Reloads the root and every open folder off the main thread.
    func refresh() {
        guard let backend else {
            rows = []
            rowDirectoryCount = 0
            table.reloadData()
            updateChrome()
            return
        }
        generation += 1
        let token = generation
        for task in loadTasks.values { task.cancel() }
        loadTasks.removeAll()
        let reopen = tree.invalidate()
        loadPath("", backend: backend, generation: token)
        for path in reopen { loadPath(path, backend: backend, generation: token) }
        if !trimmedQuery.isEmpty {
            startSearch(trimmedQuery, immediate: true)
        } else {
            rebuildRows()
        }
    }

    // MARK: - Loading

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchMode: Bool { !trimmedQuery.isEmpty }

    private func loadPath(_ path: String, backend: any PrismFileBackend, generation token: Int) {
        guard loadTasks[path] == nil else { return }
        tree.beginLoading(path)
        loadTasks[path] = Task { [weak self, backend] in
            let result: Result<PrismFileListing, PrismFileError>
            do {
                let listing = try await Task.detached(priority: .userInitiated) {
                    try backend.list(path)
                }.value
                result = .success(listing)
            } catch let error as PrismFileError {
                result = .failure(error)
            } catch {
                result = .failure(.io(code: EIO))
            }
            guard !Task.isCancelled, let self else { return }
            self.finishLoad(path, result, generation: token)
        }
    }

    private func finishLoad(_ path: String, _ result: Result<PrismFileListing, PrismFileError>, generation token: Int) {
        guard token == generation else { return }
        loadTasks[path] = nil
        switch result {
        case .success(let listing):
            tree.setListing(listing, for: path)
        case .failure(let error):
            tree.fail(error, for: path)
        }
        rebuildRows()
    }

    // MARK: - Search

    @objc private func searchSubmitted() {
        let next = trimmedQuery
        if next != query {
            query = next
            startSearch(next, immediate: true)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        let next = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next != query else { return }
        query = next
        startSearch(next, immediate: false)
    }

    private func startSearch(_ text: String, immediate: Bool) {
        debounceTask?.cancel()
        searchTask?.cancel()
        searchGeneration += 1
        let token = searchGeneration
        searchTruncated = false
        searchError = nil
        if text.isEmpty {
            searchResults = nil
            searchLoading = false
            rebuildRows()
            return
        }
        searchLoading = true
        searchResults = []
        rebuildRows()

        debounceTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(self?.project.station == nil ? 180 : 410))
                guard !Task.isCancelled else { return }
            }
            guard let self, self.searchGeneration == token else { return }
            self.performSearch(text, generation: token)
        }
    }

    private func performSearch(_ text: String, generation token: Int) {
        guard let backend else {
            searchLoading = false
            searchError = backendError ?? .remoteUnsupported
            rebuildRows()
            return
        }
        searchTask?.cancel()
        let limit = PrismFileLimits.maxSearchResults
        searchTask = Task { [weak self, backend] in
            do {
                let listing = try await Task.detached(priority: .userInitiated) {
                    try backend.search(text, limit: limit)
                }.value
                guard !Task.isCancelled, let self, self.searchGeneration == token else { return }
                self.searchResults = listing.results
                self.searchTruncated = listing.truncated
                self.searchLoading = false
                self.searchError = nil
                self.rebuildRows()
            } catch let error as PrismFileError {
                guard !Task.isCancelled, let self, self.searchGeneration == token else { return }
                self.searchLoading = false
                self.searchError = error
                self.searchResults = []
                self.rebuildRows()
            } catch {
                guard !Task.isCancelled, let self, self.searchGeneration == token else { return }
                self.searchLoading = false
                self.searchError = .io(code: EIO)
                self.searchResults = []
                self.rebuildRows()
            }
        }
    }

    // MARK: - Rows and selection

    private func rebuildRows() {
        let keep = selectedPath
        if isSearchMode {
            rows = (searchResults ?? []).map {
                PrismFilesTreeRow(entry: $0, depth: 0, isExpanded: false, isLoading: false)
            }
        } else {
            rows = tree.rows()
        }
        rowDirectoryCount = rows.reduce(into: 0) { count, row in
            if row.entry.isDirectory { count += 1 }
        }
        table.reloadData()
        let contentWidth = max(1, scroll.contentSize.width)
        let frame = CGRect(x: 0, y: 0, width: contentWidth, height: max(1, CGFloat(rows.count) * 24))
        if table.frame != frame { table.frame = frame }
        if let column = table.tableColumns.first, abs(column.width - contentWidth) > 0.5 {
            column.width = contentWidth
        }
        restoreSelection(keep)
        updateChrome()
    }

    private func restoreSelection(_ path: String?) {
        isProgrammaticSelection = true
        defer { isProgrammaticSelection = false }
        guard let path, let index = rows.firstIndex(where: { $0.entry.path == path }) else {
            table.deselectAll(nil)
            selectedPath = nil
            return
        }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        selectedPath = rows[index].entry.path
    }

    private func toggleDirectory(_ entry: PrismFileEntry) {
        guard entry.isDirectory, !isSearchMode, let backend else { return }
        selectedPath = entry.path
        if tree.isExpanded(entry.path) {
            tree.collapse(entry.path)
        } else {
            tree.expand(entry.path)
            if tree.listing(for: entry.path) == nil && !tree.isLoading(entry.path) {
                loadPath(entry.path, backend: backend, generation: generation)
            }
        }
        rebuildRows()
    }

    private func openSelected() {
        guard rows.indices.contains(table.selectedRow) else { return }
        let entry = rows[table.selectedRow].entry
        if entry.isDirectory {
            toggleDirectory(entry)
        } else {
            onOpen?(entry.path)
        }
    }

    private func collapseSelected() {
        guard rows.indices.contains(table.selectedRow) else { return }
        let entry = rows[table.selectedRow].entry
        if entry.isDirectory && tree.isExpanded(entry.path) {
            toggleDirectory(entry)
            return
        }
        if let parent = PrismFilePath.parent(of: entry.path),
           let index = rows.firstIndex(where: { $0.entry.path == parent && $0.entry.isDirectory }) {
            isProgrammaticSelection = true
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            isProgrammaticSelection = false
            selectedPath = parent
            updateChrome()
        }
    }

    private func expandSelected() {
        guard rows.indices.contains(table.selectedRow) else { return }
        let entry = rows[table.selectedRow].entry
        guard entry.isDirectory, !isSearchMode else { return }
        if !tree.isExpanded(entry.path) {
            toggleDirectory(entry)
        } else if table.selectedRow + 1 < rows.count, rows[table.selectedRow + 1].depth > rows[table.selectedRow].depth {
            let next = table.selectedRow + 1
            isProgrammaticSelection = true
            table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            table.scrollRowToVisible(next)
            isProgrammaticSelection = false
            selectedPath = rows[next].entry.path
            updateChrome()
        }
    }

    @objc private func rowDoubleClicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row) else { return }
        if table.selectedRow != row {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            selectedPath = rows[row].entry.path
        }
        openSelected()
    }

    // MARK: - Table data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        24
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        PrismListRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("PrismFileCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? PrismFileCellView)
            ?? PrismFileCellView(paint: paint)
        cell.identifier = identifier
        let item = rows[row]
        cell.configure(item, showPath: isSearchMode, paint: paint) { [weak self] in
            self?.toggleDirectory(item.entry)
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection else { return }
        let row = table.selectedRow
        selectedPath = rows.indices.contains(row) ? rows[row].entry.path : nil
        updateChrome()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            guard !rows.isEmpty else { return true }
            window?.makeFirstResponder(table)
            selectRow(0)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if isSearchMode, !rows.isEmpty {
                selectRow(0)
                openSelected()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            searchField.stringValue = ""
            query = ""
            startSearch("", immediate: true)
            return true
        }
        return false
    }

    private func selectRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        isProgrammaticSelection = true
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        isProgrammaticSelection = false
        selectedPath = rows[index].entry.path
        updateChrome()
    }

    // MARK: - Chrome

    private func updateChrome() {
        let messageWasHidden = messageLabel.isHidden
        let statusWasHidden = statusLabel.isHidden
        defer {
            if messageLabel.isHidden != messageWasHidden || statusLabel.isHidden != statusWasHidden {
                needsLayout = true
            }
        }
        refreshTool.isEnabled = backend != nil
        refreshTool.alphaValue = backend == nil ? 0.35 : 1
        if let backendError {
            messageLabel.stringValue = backendError.localizedDescription
            messageLabel.toolTip = backendError.localizedDescription
            messageLabel.isHidden = false
            statusLabel.stringValue = ""
            statusLabel.toolTip = nil
            return
        }
        if isSearchMode {
            if searchLoading {
                messageLabel.stringValue = L("Поиск…", "Searching…")
                messageLabel.toolTip = nil
                messageLabel.isHidden = false
                statusLabel.stringValue = L("Поиск…", "Searching…")
            } else if let searchError {
                messageLabel.stringValue = searchError.localizedDescription
                messageLabel.toolTip = searchError.localizedDescription
                messageLabel.isHidden = false
                statusLabel.stringValue = searchError.localizedDescription
            } else if rows.isEmpty {
                messageLabel.stringValue = L("Ничего не найдено", "No results")
                messageLabel.toolTip = nil
                messageLabel.isHidden = false
                statusLabel.stringValue = ""
            } else {
                messageLabel.isHidden = true
                statusLabel.stringValue = L("Найдено: \(rows.count)", "Found: \(rows.count)") + (searchTruncated ? L(" · есть ещё", " · more") : "")
            }
            statusLabel.toolTip = statusLabel.stringValue
            return
        }
        if tree.isRootLoading && rows.isEmpty {
            messageLabel.stringValue = L("Загрузка…", "Loading…")
            messageLabel.toolTip = nil
            messageLabel.isHidden = false
        } else if let rootError = tree.rootError {
            messageLabel.stringValue = rootError.localizedDescription
            messageLabel.toolTip = rootError.localizedDescription
            messageLabel.isHidden = false
        } else if rows.isEmpty {
            messageLabel.stringValue = L("Папка пуста", "Folder is empty")
            messageLabel.toolTip = nil
            messageLabel.isHidden = false
        } else {
            messageLabel.isHidden = true
        }
        if let selectedPath, let error = tree.error(for: selectedPath) {
            statusLabel.stringValue = error.localizedDescription
        } else if let rootError = tree.rootError {
            statusLabel.stringValue = rootError.localizedDescription
        } else if rows.isEmpty {
            statusLabel.stringValue = tree.isRootLoading ? L("Загрузка…", "Loading…") : ""
        } else {
            let directories = rowDirectoryCount
            let files = rows.count - directories
            var summary = L("Папок: \(directories) · файлов: \(files)", "Folders: \(directories) · files: \(files)")
            if let root = tree.listing(for: ""), root.truncated { summary += L(" · показаны не все", " · partial list") }
            statusLabel.stringValue = summary
        }
        statusLabel.toolTip = statusLabel.stringValue
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }
        let pad: CGFloat = 8
        let refreshSize: CGFloat = 28
        titleLabel.frame = CGRect(x: 12, y: 6, width: max(10, width - 12 - refreshSize - 14), height: 18)
        refreshTool.frame = CGRect(x: width - refreshSize - 6, y: 1, width: refreshSize, height: refreshSize)

        let inline = superview is DeskToolFrame && width >= 150
        let showSearch = height >= 96
        titleLabel.isHidden = inline && showSearch
        searchField.isHidden = !showSearch
        let searchY: CGFloat = inline ? 4 : 32
        let searchHeight: CGFloat = 26
        refreshTool.frame.origin.y = inline && showSearch ? 3 : 1
        searchField.frame = CGRect(x: pad, y: searchY, width: max(10, width - pad * 2 - (inline ? 34 : 0)), height: searchHeight)
        let listTop: CGFloat = showSearch ? searchY + searchHeight + 6 : 32

        let showStatus = height >= 76
        statusLabel.isHidden = !showStatus
        let statusHeight: CGFloat = showStatus ? 22 : 0
        let listHeight = max(0, height - listTop - statusHeight)
        rule.isHidden = listHeight <= 0
        rule.frame = CGRect(x: 0, y: listTop - 3, width: width, height: 1)
        scroll.isHidden = listHeight <= 0
        scroll.frame = CGRect(x: 0, y: listTop, width: width, height: listHeight)
        let contentWidth = max(1, scroll.contentSize.width)
        let tableFrame = CGRect(x: 0, y: 0, width: contentWidth, height: max(1, CGFloat(rows.count) * 24))
        if table.frame != tableFrame { table.frame = tableFrame }
        if let column = table.tableColumns.first, abs(column.width - contentWidth) > 0.5 {
            column.width = contentWidth
        }
        messageLabel.frame = CGRect(x: 12, y: listTop + max(6, (listHeight - 44) / 2),
                                    width: max(10, width - 24), height: 44)
        statusLabel.frame = CGRect(x: 12, y: height - statusHeight + 3, width: max(10, width - 24), height: 16)
    }
}

// MARK: - Table and row views

@MainActor
final class PrismFilesTable: NSTableView {
    var onOpen: (() -> Void)?
    var onCollapse: (() -> Void)?
    var onExpand: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            onOpen?()
        case 123:
            onCollapse?()
        case 124:
            onExpand?()
        default:
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class PrismFileCellView: NSTableCellView {
    private let paint: Paint
    private let chevron: PrismFileChevronView
    private let icon: PrismFileIconView
    private let label: NSTextField
    private var onToggle: (() -> Void)?
    private var indent: CGFloat = 0

    init(paint: Paint) {
        self.paint = paint
        chevron = PrismFileChevronView(paint: paint)
        icon = PrismFileIconView(paint: paint)
        label = caption("", 13, .medium, PrismChrome.text)
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isEditable = false
        label.isSelectable = false
        chevron.onClick = { [weak self] in self?.onToggle?() }
        addSubview(chevron)
        addSubview(icon)
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: PrismFilesTreeRow, showPath: Bool, paint: Paint, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        indent = CGFloat(min(row.depth, 12)) * 12
        chevron.isHidden = !row.entry.isDirectory
        chevron.isExpanded = row.isExpanded
        chevron.setAccessibilityLabel(row.isExpanded ? L("Свернуть папку", "Collapse folder") : L("Раскрыть папку", "Expand folder"))
        icon.isDirectory = row.entry.isDirectory
        label.stringValue = showPath ? row.entry.path : row.entry.name
        label.lineBreakMode = showPath ? .byTruncatingMiddle : .byTruncatingTail
        label.toolTip = row.entry.path
        toolTip = row.entry.isDirectory ? row.entry.path + "/" : row.entry.path
        setAccessibilityLabel(row.entry.path)
        setAccessibilityRole(.button)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let start = 4 + indent
        chevron.frame = CGRect(x: start, y: 0, width: 16, height: height)
        icon.frame = CGRect(x: start + 16, y: 0, width: 16, height: height)
        let labelX = start + 34
        label.frame = CGRect(x: labelX, y: floor((height - 17) / 2),
                             width: max(1, bounds.width - labelX - 6), height: 17)
    }
}

@MainActor
private final class PrismFileChevronView: NSView {
    var onClick: (() -> Void)?
    var isExpanded = false { didSet { if isExpanded != oldValue { needsDisplay = true } } }
    private let paint: Paint

    init(paint: Paint) {
        self.paint = paint
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        let cx = bounds.midX
        let cy = bounds.midY
        if isExpanded {
            path.move(to: NSPoint(x: cx - 3.5, y: cy - 1.5))
            path.line(to: NSPoint(x: cx, y: cy + 2))
            path.line(to: NSPoint(x: cx + 3.5, y: cy - 1.5))
        } else {
            path.move(to: NSPoint(x: cx - 1.5, y: cy - 3.5))
            path.line(to: NSPoint(x: cx + 2, y: cy))
            path.line(to: NSPoint(x: cx - 1.5, y: cy + 3.5))
        }
        path.lineWidth = 1.3
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        PrismChrome.muted.setStroke()
        path.stroke()
    }
}

@MainActor
private final class PrismFileIconView: NSView {
    var isDirectory = false { didSet { if isDirectory != oldValue { needsDisplay = true } } }
    private let paint: Paint

    init(paint: Paint) {
        self.paint = paint
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden else { return }
        let stroke = PrismChrome.muted
        let fill = PrismChrome.text.withAlphaComponent(0.06)
        if isDirectory {
            let body = NSRect(x: floor(bounds.midX - 6), y: floor(bounds.midY - 4), width: 12, height: 9)
            let tab = NSRect(x: body.minX, y: body.minY - 2, width: 5.5, height: 4)
            let bodyPath = NSBezierPath(roundedRect: body, xRadius: 1.8, yRadius: 1.8)
            let tabPath = NSBezierPath(roundedRect: tab, xRadius: 1.2, yRadius: 1.2)
            fill.setFill()
            bodyPath.fill()
            tabPath.fill()
            stroke.setStroke()
            bodyPath.lineWidth = 1
            bodyPath.stroke()
            tabPath.lineWidth = 1
            tabPath.stroke()
        } else {
            let page = NSRect(x: floor(bounds.midX - 4.5), y: floor(bounds.midY - 6), width: 9, height: 12)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: page.minX, y: page.minY))
            path.line(to: NSPoint(x: page.maxX - 3, y: page.minY))
            path.line(to: NSPoint(x: page.maxX, y: page.minY + 3))
            path.line(to: NSPoint(x: page.maxX, y: page.maxY))
            path.line(to: NSPoint(x: page.minX, y: page.maxY))
            path.close()
            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = 1
            path.lineJoinStyle = .round
            path.stroke()
            let fold = NSBezierPath()
            fold.move(to: NSPoint(x: page.maxX - 3, y: page.minY))
            fold.line(to: NSPoint(x: page.maxX - 3, y: page.minY + 3))
            fold.line(to: NSPoint(x: page.maxX, y: page.minY + 3))
            fold.lineWidth = 1
            fold.lineJoinStyle = .round
            fold.stroke()
        }
    }
}
