import AppKit
import UniformTypeIdentifiers

@MainActor
final class ExtensionManagerView: Surface {
    private weak var host: Host?
    private var paint: Paint
    private let deviceLabel: NSTextField
    private let scopeLabel: NSTextField
    private let devicePopup = NSPopUpButton()
    private let category = NSSegmentedControl(labels:[L("Навыки","Skills"),"MCP"],
        trackingMode:.selectOne,target:nil,action:nil)
    private let scopePopup = NSPopUpButton()
    private let statusLabel: NSTextField
    private let refreshButton = NSButton(title: L("Обновить список", "Refresh list"), target: nil, action: nil)
    private let addButton = NSButton(title: L("Добавить…", "Add…"), target: nil, action: nil)
    private let search = NSSearchField()
    private var rows = [ExternalSkills.Row]()
    private let listPanel = Surface(14)
    private let scroll = Scroller()
    private let emptyLabel: NSTextField
    private let noticeLabel: NSTextField

    private var catalog = ExtensionManagerCatalog(projects: [], focusedProjectID: nil)
    private var catalogReady = false
    private var selectedDeviceID = ExtensionDevice.localID
    private var selectedScope: ExtensionScope = .global
    private var items = [ExtensionReceipt]()
    private var interactive = [NSControl]()
    private var errorMessage: String?
    private var loadedKey: String?
    private var loading = false
    private var working = false
    private var generation = 0
    private var listTask: Task<Void, Never>?
    private var operationTask: Task<Void, Never>?
    private var addPanel: ExtensionAddPanel?

    init(host: Host) {
        self.host = host
        let p = host.paint
        self.paint = p
        deviceLabel = caption(L("Устройство", "Device"), 12, .medium, p.secondary)
        scopeLabel = caption(L("Область", "Scope"), 12, .medium, p.secondary)
        statusLabel = caption("", 12, .regular, p.secondary)
        emptyLabel = NSTextField(wrappingLabelWithString: "")
        noticeLabel = NSTextField(wrappingLabelWithString: "")
        super.init()

        frame = CGRect(x: 0, y: 0, width: 520, height: 435)
        deviceLabel.frame = CGRect(x: 2, y: 6, width: 78, height: 18)
        devicePopup.frame = CGRect(x: 82, y: 1, width: 188, height: 28)
        devicePopup.target = self
        devicePopup.action = #selector(deviceChanged)
        devicePopup.setAccessibilityLabel(L("Устройство", "Device"))
        scopeLabel.frame = CGRect(x: 282, y: 6, width: 58, height: 18)
        scopePopup.frame = CGRect(x: 342, y: 1, width: 176, height: 28)
        scopePopup.target = self
        scopePopup.action = #selector(scopeChanged)
        scopePopup.setAccessibilityLabel(L("Область", "Scope"))
        statusLabel.frame = CGRect(x: 2, y: 37, width: 286, height: 18)

        refreshButton.controlSize = .small
        refreshButton.font = Prism.font(11.5, .medium)
        refreshButton.target = self
        refreshButton.action = #selector(reloadPressed)
        refreshButton.frame = CGRect(x: 292, y: 32, width: 114, height: 27)
        refreshButton.setAccessibilityLabel(L("Обновить список", "Refresh list"))
        addButton.controlSize = .small
        addButton.font = Prism.font(11.5, .medium)
        addButton.target = self
        addButton.action = #selector(addPressed)
        addButton.frame = CGRect(x: 412, y: 32, width: 106, height: 27)
        addButton.setAccessibilityLabel(L("Добавить навык или MCP", "Add skill or MCP"))

        listPanel.frame = CGRect(x: 0, y: 66, width: 520, height: 369)
        listPanel.layer?.backgroundColor = usesPrismSettings ? NSColor.clear.cgColor : paint.panel.cgColor
        scroll.frame = CGRect(x: 6, y: 6, width: 508, height: 357)
        scroll.document.frame = CGRect(x: 0, y: 0, width: 506, height: 1)

        emptyLabel.font = Prism.font(13, .medium)
        emptyLabel.textColor = paint.secondary
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.isSelectable = false
        noticeLabel.font = Prism.font(11.5, .medium)
        noticeLabel.textColor = .systemRed
        noticeLabel.alignment = .left
        noticeLabel.maximumNumberOfLines = 2
        noticeLabel.lineBreakMode = .byWordWrapping
        noticeLabel.isSelectable = false
        noticeLabel.isHidden = true
        listPanel.add(scroll, emptyLabel, noticeLabel)

        add(deviceLabel, devicePopup, scopeLabel, scopePopup, statusLabel,
            refreshButton, addButton, listPanel)
        if usesPrismSettings {
            deviceLabel.frame = CGRect(x:0,y:0,width:210,height:20)
            scopeLabel.frame = CGRect(x:232,y:0,width:288,height:20)
            devicePopup.frame = CGRect(x:-5,y:21,width:211,height:29)
            scopePopup.frame = CGRect(x:227,y:21,width:293,height:29)
            for popup in [devicePopup,scopePopup] {
                SettingsInk.menu(popup)
                popup.alignment = .left
            }
            SettingsInk.rule(self,y:66)
            category.target = self
            category.action = #selector(categoryChanged)
            category.selectedSegment = 0
            category.frame = CGRect(x:0,y:82,width:196,height:28)
            SettingsInk.segments(category)
            addSubview(category)
            statusLabel.frame = CGRect(x:207,y:86,width:158,height:21)
            search.frame = CGRect(x:207,y:83,width:170,height:26)
            search.setAccessibilityLabel(L("Искать по имени или агенту","Search by name or agent"))
            search.toolTip = search.accessibilityLabel()
            search.target = self
            search.action = #selector(searchChanged)
            search.sendsSearchStringImmediately = true
            addSubview(search)
            SettingsInk.action(refreshButton)
            refreshButton.title = ""
            refreshButton.image = glyph("arrow.clockwise",size:14)
            refreshButton.imagePosition = .imageOnly
            refreshButton.toolTip = L("Обновить список", "Refresh list")
            refreshButton.frame = CGRect(x:378,y:80,width:32,height:32)
            SettingsInk.action(addButton,icon:"plus")
            addButton.imagePosition = .imageTrailing
            addButton.title = L("Добавить ", "Add ")
            addButton.frame = CGRect(x:406,y:80,width:114,height:32)
            listPanel.frame = CGRect(x:0,y:119,width:520,height:310)
        }
        rebuildPopups(preserveDevice: nil, preserveScope: nil, fallbackToDefault: true)
        applyNotice()
        renderRows()
        updateControls()
        updateSummary()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshStyle(_ paint: Paint) {
        self.paint = paint
        deviceLabel.textColor = paint.secondary
        scopeLabel.textColor = paint.secondary
        statusLabel.textColor = paint.secondary
        listPanel.layer?.backgroundColor = usesPrismSettings ? NSColor.clear.cgColor : paint.panel.cgColor
        emptyLabel.textColor = paint.secondary
        renderRows()
        updateSummary()
    }

    // MARK: - Selection

    private var currentEntry: ExtensionManagerCatalog.Entry? {
        catalog.entry(selectedDeviceID)
    }

    private var currentTarget: ExtensionManagerTarget? {
        guard let entry = currentEntry else { return nil }
        return ExtensionManagerTarget(device: entry.device, scope: selectedScope)
    }

    private var isBusy: Bool { loading || working }

    private var libraryHome: URL? {
        guard let host else { return nil }
        let path = host.runtime.environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func activate() {
        guard let host else { return }
        let focus = host.current.focus.flatMap { host.workspace.owner($0)?.id }
        let newCatalog = ExtensionManagerCatalog(projects: host.workspace.projects, focusedProjectID: focus)
        let oldKey = currentTarget?.cacheKey
        if !catalogReady || newCatalog.entries != catalog.entries {
            let oldDevice = catalogReady ? selectedDeviceID : nil
            let oldScope = catalogReady ? selectedScope : nil
            let keepDevice = oldDevice.flatMap { newCatalog.entry($0) != nil ? $0 : nil }
            catalog = newCatalog
            catalogReady = true
            rebuildPopups(preserveDevice: keepDevice,
                          preserveScope: keepDevice != nil ? oldScope : nil,
                          fallbackToDefault: keepDevice == nil)
        }
        let newKey = currentTarget?.cacheKey
        if oldKey != newKey {
            generation += 1
            listTask?.cancel()
            listTask = nil
            operationTask?.cancel()
            operationTask = nil
            loading = false
            working = false
            items = []
            loadedKey = nil
            errorMessage = nil
            applyNotice()
            renderRows()
            updateControls()
            updateSummary()
        }
        if newKey != loadedKey && !loading && !working {
            reload()
        }
    }

    func deactivate() {
        generation += 1
        listTask?.cancel()
        listTask = nil
        operationTask?.cancel()
        operationTask = nil
        loading = false
        working = false
        loadedKey = nil
        if let panel = addPanel {
            addPanel = nil
            panel.cancel()
        }
        updateControls()
    }

    private func rebuildPopups(preserveDevice: String?, preserveScope: ExtensionScope?,
                               fallbackToDefault: Bool) {
        devicePopup.removeAllItems()
        devicePopup.addItems(withTitles: catalog.entries.map(\.device.title))
        let deviceID: String
        if let preserveDevice, catalog.entry(preserveDevice) != nil {
            deviceID = preserveDevice
        } else if catalog.entry(catalog.defaultDeviceID) != nil {
            deviceID = catalog.defaultDeviceID
        } else {
            deviceID = catalog.entries.first?.device.id ?? ExtensionDevice.localID
        }
        if let index = catalog.entries.firstIndex(where: { $0.device.id == deviceID }) {
            devicePopup.selectItem(at: index)
            selectedDeviceID = catalog.entries[index].device.id
        }
        devicePopup.toolTip = currentEntry?.device.title
        syncScopePopup(preferred: preserveScope, fallbackToDefault: fallbackToDefault)
    }

    private func syncScopePopup(preferred: ExtensionScope?, fallbackToDefault: Bool) {
        let scopes = catalog.scopes(for: selectedDeviceID)
        scopePopup.removeAllItems()
        scopePopup.addItems(withTitles: scopes.map(\.menuTitle))
        var index = 0
        if let preferred, let found = scopes.firstIndex(of: preferred) {
            index = found
        } else if usesPrismSettings {
            index = scopes.firstIndex(of:.global) ?? 0
        } else if fallbackToDefault, selectedDeviceID == catalog.defaultDeviceID,
                  let found = scopes.firstIndex(of: catalog.defaultScope) {
            index = found
        }
        if scopes.indices.contains(index) {
            scopePopup.selectItem(at: index)
            selectedScope = scopes[index]
        } else {
            selectedScope = .global
        }
        scopePopup.toolTip = selectedScope.menuTitle
    }

    @objc private func deviceChanged() {
        let index = devicePopup.indexOfSelectedItem
        guard catalog.entries.indices.contains(index) else { return }
        let id = catalog.entries[index].device.id
        guard id != selectedDeviceID else { return }
        selectedDeviceID = id
        devicePopup.toolTip = currentEntry?.device.title
        syncScopePopup(preferred: nil, fallbackToDefault: false)
        selectionChanged()
    }

    @objc private func scopeChanged() {
        let scopes = catalog.scopes(for: selectedDeviceID)
        let index = scopePopup.indexOfSelectedItem
        guard scopes.indices.contains(index) else { return }
        let scope = scopes[index]
        scopePopup.toolTip = scope.menuTitle
        guard scope != selectedScope else { return }
        selectedScope = scope
        selectionChanged()
    }

    @objc private func searchChanged() {
        renderRows()
        updateControls()
    }
    private func selectionChanged() {
        search.stringValue = ""
        generation += 1
        listTask?.cancel()
        listTask = nil
        operationTask?.cancel()
        operationTask = nil
        loading = false
        working = false
        items = []
        loadedKey = nil
        errorMessage = nil
        applyNotice()
        renderRows()
        updateControls()
        updateSummary()
        reload()
    }

    // MARK: - Loading and operations

    private func filtered(_ rows:[ExtensionReceipt]) -> [ExtensionReceipt] {
        guard usesPrismSettings else { return rows }
        return rows.filter { $0.kind == (category.selectedSegment == 1 ? "mcp" : "skill") }
    }

    private func reload() {
        generation += 1
        if isSettingsPreview {
            // In the isolated preview, changing scope must never consult a real installation.
            loadedKey = currentTarget?.cacheKey
            items = filtered(Self.examples)
            renderRows()
            updateControls()
            updateSummary()
            return
        }
        let gen = generation
        listTask?.cancel()
        listTask = nil
        loading = false
        loadedKey = nil
        items = []
        guard let entry = currentEntry else {
            errorMessage = ExtensionManagerIssue.invalidScope.errorDescription
            applyNotice()
            renderRows()
            updateControls()
            updateSummary()
            return
        }
        let target = ExtensionManagerTarget(device: entry.device, scope: selectedScope)
        guard target.isSupported else {
            errorMessage = nil
            applyNotice()
            renderRows()
            updateControls()
            updateSummary()
            updateEmptyState()
            return
        }
        let key = target.cacheKey
        loading = true
        errorMessage = nil
        applyNotice()
        renderRows()
        updateControls()
        updateSummary()
        updateEmptyState()
        let external = usesPrismSettings && category.selectedSegment == 0 && target.device.kind == .local
        let home = libraryHome
        listTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[ExtensionReceipt], ExtensionOperationFailure> in
                do {
                    let manager = try target.makeManager(home: home)
                    var rows = try manager.list(check:true)
                    if external, let home {
                        rows += ExternalSkills.list(home:home,root:target.root,managed:rows)
                    }
                    return .success(rows)
                } catch {
                    return .failure(ExtensionOperationFailure(message: ExtensionErrorText.message(error)))
                }
            }.value
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            self.listTask = nil
            self.loading = false
            switch result {
            case .success(let rows):
                self.items = self.filtered(rows)
                self.loadedKey = key
                self.errorMessage = nil
            case .failure(let failure):
                self.items = []
                self.loadedKey = nil
                self.errorMessage = failure.message
            }
            self.applyNotice()
            self.renderRows()
            self.updateControls()
            self.updateSummary()
        }
    }

    @objc private func categoryChanged() {
        search.stringValue = ""
        reloadPressed()
    }
    @objc private func reloadPressed() {
        guard !working else { return }
        errorMessage = nil
        applyNotice()
        reload()
    }

    private func runOperation(_ title: String,
                              _ operation: @escaping @Sendable (ExtensionManager) async throws -> ExtensionReceipt?) {
        guard !working, let target = currentTarget, target.isSupported else {
            renderRows()
            return
        }
        working = true
        errorMessage = nil
        statusLabel.stringValue = title
        statusLabel.toolTip = title
        applyNotice()
        updateControls()
        renderRows()
        let home = libraryHome
        let gen = generation
        operationTask?.cancel()
        operationTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<ExtensionReceipt?, ExtensionOperationFailure> in
                do {
                    let manager = try target.makeManager(home: home)
                    return .success(try await operation(manager))
                } catch {
                    return .failure(ExtensionOperationFailure(message: ExtensionErrorText.message(error)))
                }
            }.value
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            self.operationTask = nil
            self.working = false
            switch result {
            case .success:
                self.reload()
            case .failure(let failure):
                self.errorMessage = failure.message
                self.applyNotice()
                self.renderRows()
                self.updateControls()
                self.updateSummary()
            }
        }
    }

    @objc private func togglePressed(_ sender: NSControl) {
        guard let sender = sender as? SettingsToggle, !isBusy, items.indices.contains(sender.tag) else { return }
        let item = items[sender.tag]
        let wanted = sender.state == .on
        guard wanted != item.enabled else { return }
        if isSettingsPreview {
            items[sender.tag] = ExtensionReceipt(id:item.id,revision:item.revision,kind:item.kind,
                name:item.name,agents:item.agents,root:nil,repo:nil,source:item.source,commit:nil,
                enabled:wanted,intact:item.intact)
            renderRows()
            return
        }
        runOperation(wanted ? L("Включаю…", "Enabling…") : L("Отключаю…", "Disabling…")) { manager in
            try manager.setEnabled(item, wanted)
        }
    }

    @objc private func editAgentsPressed(_ sender: NSButton) {
        guard !working, items.indices.contains(sender.tag) else { return }
        presentAgentChooser(items[sender.tag])
    }

    @objc private func removePressed(_ sender: NSButton) {
        guard !working, items.indices.contains(sender.tag) else { return }
        requestRemove(items[sender.tag])
    }

    @objc private func updatePressed(_ sender: NSButton) {
        guard !working, items.indices.contains(sender.tag) else { return }
        updateSkill(items[sender.tag])
    }

    private func updateSkill(_ item:ExtensionReceipt) {
        guard item.kind == "skill", item.source != nil else {
            errorMessage = ExtensionManagerIssue.updateUnavailable.errorDescription
            applyNotice()
            renderRows()
            updateSummary()
            return
        }
        runOperation(L("Обновляю навык…", "Updating skill…")) { manager in
            try await manager.updateSkill(item)
        }
    }

    @objc private func showExternal(_ sender:NSButton) {
        guard !isSettingsPreview, !isBusy, let group = rows.first(where:{$0.index == sender.tag}),
              items[group.index].isExternal else {return}
        let menu = NSMenu()
        for i in group.copies {
            let item = items[i]
            let path = String(item.id.dropFirst("external:".count))
            let folder = URL(fileURLWithPath:path,isDirectory:true)
            let agents = item.agents.map(\.extensionTitle).joined(separator:", ")
            if !menu.items.isEmpty {menu.addItem(.separator())}
            menu.addItem(.sectionHeader(title:agents))
            let location = (path as NSString).abbreviatingWithTildeInPath
            menu.addItem(Item(location,icon:"folder") {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            })
            menu.addItem(Item(L("Открыть SKILL.md","Open SKILL.md"),icon:"doc.text") {
                let file = folder.appendingPathComponent("SKILL.md")
                NSWorkspace.shared.open(file)
            })
        }
        menu.popUp(positioning:nil,at:CGPoint(x:0,y:sender.bounds.height),in:sender)
    }

    @objc private func morePressed(_ sender:NSButton) {
        guard !isBusy, items.indices.contains(sender.tag) else {return}
        let item = items[sender.tag]
        let menu = NSMenu()
        menu.addItem(Item(L("Выбрать агентов…", "Choose agents…"),icon:"person.2") { [weak self] in self?.presentAgentChooser(item) })
        if item.kind == "skill", item.source != nil {
            menu.addItem(Item(L("Обновить навык", "Update skill"),icon:"arrow.clockwise") { [weak self] in self?.updateSkill(item) })
        }
        menu.addItem(.separator())
        menu.addItem(Item(L("Удалить…", "Delete…"),icon:"trash") { [weak self] in self?.requestRemove(item) })
        if isSettingsPreview {
            menu.autoenablesItems = false
            menu.items.forEach { $0.isEnabled = false }
        }
        menu.popUp(positioning:nil,at:CGPoint(x:0,y:sender.bounds.height),in:sender)
    }

    private func presentAgentChooser(_ item: ExtensionReceipt) {
        let alert = NSAlert()
        alert.messageText = L("Агенты для «\(item.name)»", "Agents for “\(item.name)”")
        alert.informativeText = L("Отметь CLI, для которых будет доступно расширение. Управляемые файлы обновятся сразу.", "Select the CLIs that can use this extension. Managed files update immediately.")
        let agents = ExtensionRules.supportedAgents
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 240, height: CGFloat(agents.count) * 28))
        var boxes = [(AgentKind, NSButton)]()
        for (index, kind) in agents.enumerated() {
            let box = settingsAgentBox(kind.extensionTitle)
            box.frame = CGRect(x: 0, y: index * 28, width: 240, height: 24)
            box.controlSize = .small
            box.font = Prism.font(12, .regular)
            box.state = item.agents.contains(kind) ? .on : .off
            container.addSubview(box)
            boxes.append((kind, box))
        }
        alert.accessoryView = container
        alert.addButton(withTitle: L("Сохранить", "Save"))
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let selected = boxes.filter { $0.1.state == .on }.map(\.0)
        guard !selected.isEmpty else {
            errorMessage = ExtensionManagerIssue.agentsRequired.errorDescription
            applyNotice()
            renderRows()
            updateSummary()
            return
        }
        runOperation(L("Сохраняю агентов…", "Saving agents…")) { manager in
            try manager.assign(item, agents: selected)
        }
    }

    private func requestRemove(_ item: ExtensionReceipt) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ExtensionManagerText.deleteTitle(item)
        alert.informativeText = ExtensionManagerText.deleteExplanation(
            item, target: currentTarget?.summary ?? selectedScope.title)
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        alert.addButton(withTitle: L("Удалить", "Delete"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        runOperation(L("Удаляю…", "Deleting…")) { manager in
            try manager.remove(item)
            return nil
        }
    }

    @objc private func addPressed() {
        guard !isBusy, let target = currentTarget, target.isSupported else { return }
        guard let window, addPanel == nil, window.attachedSheet == nil else { return }
        let panel = ExtensionAddPanel(target: target, home: libraryHome, paint: paint) { [weak self] receipt in
            guard let self else { return }
            self.addPanel = nil
            if let receipt {
                self.category.selectedSegment = receipt.kind == "skill" ? 0 : 1
                self.reload()
            }
        }
        if category.selectedSegment == 1 { panel.chooseMCP() }
        addPanel = panel
        window.beginSheet(panel)
    }

    // MARK: - Presentation

    private func applyNotice() {
        if let errorMessage, !errorMessage.isEmpty {
            noticeLabel.stringValue = errorMessage
            noticeLabel.isHidden = false
        } else {
            noticeLabel.stringValue = ""
            noticeLabel.isHidden = true
        }
        if noticeLabel.isHidden {
            scroll.frame = CGRect(x: 6, y: 6, width: 508, height: listPanel.bounds.height - 12)
        } else {
            noticeLabel.frame = CGRect(x: 12, y: 8, width: 496, height: 40)
            scroll.frame = CGRect(x: 6, y: 54, width: 508, height: listPanel.bounds.height - 60)
        }
        emptyLabel.frame = CGRect(x: 24, y: scroll.frame.midY - 30, width: 472, height: 60)
    }

    private func updateControls() {
        let entry = currentEntry
        let supported = entry?.device.isSupported == true
        devicePopup.isEnabled = !working
        scopePopup.isEnabled = !working && supported
        category.isEnabled = !isBusy && supported
        refreshButton.isEnabled = supported && !isBusy
        addButton.isEnabled = supported && !isBusy
        for control in interactive { control.isEnabled = !isBusy }
    }

    private func updateSummary() {
        if usesPrismSettings {
            let ready = !loading && errorMessage == nil && currentEntry?.device.isSupported == true
            search.isHidden = !ready
            statusLabel.isHidden = ready
            let count = ExternalSkills.rows(items).count
            search.placeholderString = category.selectedSegment == 1 ? L("Поиск MCP · \(count)","Search MCP · \(count)") : L("Поиск навыков · \(count)","Search skills · \(count)")
        }
        guard let entry = currentEntry else {
            statusLabel.stringValue = ""
            statusLabel.toolTip = nil
            return
        }
        if !entry.device.isSupported {
            statusLabel.stringValue = L("\(entry.device.title) · недоступно", "\(entry.device.title) · unavailable")
            statusLabel.toolTip = ExtensionManagerIssue.stationUnavailable.errorDescription
            return
        }
        let area: String
        switch selectedScope {
        case .global: area = L("Глобально", "Global")
        case .project(let project): area = L("Проект · \(project.title)", "Project · \(project.title)")
        }
        let prefix = entry.device.title + " · " + area
        if loading {
            statusLabel.stringValue = L("Загружаю…", "Loading…")
            statusLabel.toolTip = prefix
        } else if let errorMessage {
            statusLabel.stringValue = L("\(prefix) · ошибка", "\(prefix) · error")
            statusLabel.toolTip = errorMessage
        } else {
            let text = "\(prefix) · \(ExtensionManagerText.count(items.count))"
            statusLabel.stringValue = usesPrismSettings
                ? (isSettingsPreview ? L("Примеры", "Examples") : ExtensionManagerText.count(items.count)) : text
            statusLabel.toolTip = text
        }
    }

    private func updateEmptyState() {
        if let entry = currentEntry, !entry.device.isSupported {
            emptyLabel.stringValue = ExtensionManagerIssue.stationUnavailable.errorDescription
                ?? L("Управление навыками и MCP для этой станции Server AI недоступно.", "Skill and MCP management is unavailable for this Server AI station.")
            emptyLabel.isHidden = false
        } else if loading {
            emptyLabel.stringValue = L("Загружаю список…", "Loading list…")
            emptyLabel.isHidden = false
        } else if errorMessage != nil && items.isEmpty {
            emptyLabel.stringValue = L("Не удалось получить список расширений.", "Could not load the extensions list.")
            emptyLabel.isHidden = false
        } else if rows.isEmpty && !items.isEmpty {
            emptyLabel.stringValue = L("Совпадений нет. Проверь имя или агента.","No matching name or agent.")
            emptyLabel.isHidden = false
        } else if items.isEmpty {
            emptyLabel.stringValue = usesPrismSettings ? (category.selectedSegment == 1 ? L("Добавь MCP-сервер", "Add an MCP server") : L("Нажми «Добавить» и выбери GitHub, папку или ZIP", "Click Add to use GitHub, a folder or a ZIP")) : L("Пока ничего не добавлено. Нажми «Добавить…».", "Nothing added yet. Click “Add…”.")
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
    }

    private func stateText(_ item: ExtensionReceipt) -> String {
        var parts = [item.enabled ? L("Включён", "Enabled") : L("Отключён", "Disabled")]
        if item.intact == false {
            parts.append(L("файлы изменены или конфликт", "files changed or conflict"))
        } else if item.intact == nil {
            parts.append(L("состояние не проверено", "status not checked"))
        }
        return parts.joined(separator: " · ")
    }

    private func stateColor(_ item: ExtensionReceipt) -> NSColor {
        if item.intact == false { return .systemOrange }
        return item.enabled ? paint.accent : paint.secondary
    }

    private func renderRows() {
        interactive.removeAll()
        scroll.document.clear()
        let width: CGFloat = 506
        let rowHeight: CGFloat = 66
        rows = ExternalSkills.rows(items,query:search.stringValue)
        let height = max(CGFloat(rows.count) * rowHeight, 1)
        scroll.document.frame = CGRect(x: 0, y: 0, width: width, height: height)
        for (position,group) in rows.enumerated() {
            let index = group.index
            let item = items[index]
            let row = Surface()
            row.frame = CGRect(x: 0, y: CGFloat(position) * rowHeight, width: width, height: rowHeight)
            if !usesPrismSettings && index % 2 == 0 {
                row.layer?.backgroundColor = paint.text.withAlphaComponent(0.035).cgColor
            }
            let icon = NSImageView()
            icon.image = glyph(item.kind == "skill" ? "book.closed" : "puzzlepiece",
                               size: 13, weight: .medium)
            icon.contentTintColor = item.enabled ? paint.accent : paint.secondary
            icon.frame = CGRect(x: 12, y: 12, width: 18, height: 18)
            row.addSubview(icon)

            let name = caption(item.name, 13, .semibold, paint.text)
            name.lineBreakMode = .byTruncatingMiddle
            name.frame = CGRect(x: 36, y: 7, width: 222, height: 19)
            name.toolTip = item.name
            row.addSubview(name)

            let kindTitle = item.kind == "skill" ? L("Навык", "Skill") : "MCP"
            let agentNames = group.agents.map(\.extensionTitle).joined(separator: ", ")
            let detailText = agentNames.isEmpty ? kindTitle : kindTitle + " · " + agentNames
            let detail = caption(detailText, 11.5, .regular, paint.secondary)
            detail.frame = CGRect(x: 36, y: 26, width: 252, height: 16)
            var detailHelp = detailText
            if item.kind == "skill", let repo = item.repo, let source = item.source {
                detailHelp += "\n" + repo + "\n" + source
            }
            detail.toolTip = detailHelp
            row.addSubview(detail)

            let status = caption(stateText(item), 11, .medium, stateColor(item))
            status.frame = CGRect(x: 36, y: 44, width: 252, height: 15)
            status.toolTip = status.stringValue
            row.addSubview(status)

            let toggle = settingsToggle()
            toggle.controlSize = .small
            toggle.frame = CGRect(x: 294, y: 5, width: 42, height: 24)
            toggle.state = item.enabled ? .on : .off
            toggle.target = self
            toggle.action = #selector(togglePressed(_:))
            toggle.tag = index
            toggle.isEnabled = !isBusy
            toggle.setAccessibilityLabel(item.enabled ? L("Отключить \(item.name)", "Disable \(item.name)") : L("Включить \(item.name)", "Enable \(item.name)"))
            toggle.toolTip = item.enabled ? L("Отключить", "Disable") : L("Включить", "Enable")
            row.addSubview(toggle)
            interactive.append(toggle)

            if usesPrismSettings {
                let top:CGFloat = item.intact == true ? 14 : 5
                icon.frame = CGRect(x:0,y:top+1,width:18,height:18)
                name.frame = CGRect(x:31,y:top,width:368,height:19)
                name.font = Prism.font(13.5,.medium)
                detail.frame = CGRect(x:31,y:top+20,width:368,height:17)
                detail.lineBreakMode = .byTruncatingTail
                status.frame = CGRect(x:31,y:top+37,width:368,height:17)
                status.isHidden = item.intact == true
                toggle.frame = CGRect(x:417,y:17,width:40,height:32)
                if item.isExternal {
                    toggle.removeFromSuperview()
                    interactive.removeLast()
                    detail.stringValue = agentNames
                    let paths = group.copies.map { String(items[$0].id.dropFirst("external:".count)) }.joined(separator:"\n")
                    detail.toolTip = paths
                    let count = group.copies.count
                    let title = count == 1 ? L("Файлы","Files") : L("Папки · \(count)","\(count) locations")
                    let reveal = NSButton(title:title,target:self,action:#selector(showExternal(_:)))
                    SettingsInk.action(reveal,icon:"chevron.down")
                    reveal.frame = CGRect(x:378,y:17,width:128,height:32)
                    reveal.tag = index
                    reveal.toolTip = paths
                    reveal.setAccessibilityLabel(item.name + " · " + title)
                    name.frame.size.width = 340
                    detail.frame.size.width = 340
                    interactive.append(reveal)
                    row.addSubview(reveal)
                    if position > 0 { SettingsInk.rule(row,y:0,width:width) }
                    scroll.document.addSubview(row)
                    continue
                }
                let more = NSButton(title:"",target:self,action:#selector(morePressed(_:)))
                more.frame = CGRect(x:474,y:17,width:32,height:32)
                more.isBordered = false
                more.image = glyph("ellipsis",size:14)
                more.imagePosition = .imageOnly
                more.contentTintColor = paint.secondary
                more.setAccessibilityLabel(L("Действия · \(item.name)", "Actions · \(item.name)"))
                more.toolTip = L("Действия · \(item.name)", "Actions · \(item.name)")
                more.tag = index
                more.isEnabled = !isBusy
                row.add(more)
                interactive.append(more)
                if position > 0 { SettingsInk.rule(row,y:0,width:width) }
                scroll.document.addSubview(row)
                continue
            }

            let agents = NSButton(title: L("Агенты", "Agents"), target: self, action: #selector(editAgentsPressed(_:)))
            agents.bezelStyle = .rounded
            agents.controlSize = .small
            agents.font = Prism.font(11.5, .medium)
            agents.frame = CGRect(x: 340, y: 4, width: 70, height: 24)
            agents.tag = index
            agents.isEnabled = !isBusy
            agents.toolTip = L("Выбрать агентов", "Choose agents")
            agents.setAccessibilityLabel(L("Агенты для «\(item.name)»", "Agents for “\(item.name)”"))
            row.addSubview(agents)
            interactive.append(agents)

            let remove = NSButton(title: L("Удалить", "Delete"), target: self, action: #selector(removePressed(_:)))
            remove.bezelStyle = .rounded
            remove.controlSize = .small
            remove.font = Prism.font(11.5, .medium)
            remove.frame = CGRect(x: 414, y: 4, width: 82, height: 24)
            remove.tag = index
            remove.isEnabled = !isBusy
            remove.toolTip = L("Удалить с подтверждением", "Delete with confirmation")
            remove.setAccessibilityLabel(L("Удалить «\(item.name)»", "Delete “\(item.name)”"))
            row.addSubview(remove)
            interactive.append(remove)

            if item.kind == "skill", item.source != nil {
                let update = NSButton(title: L("Обновить", "Update"), target: self, action: #selector(updatePressed(_:)))
                update.bezelStyle = .rounded
                update.controlSize = .small
                update.font = Prism.font(11.5, .medium)
                update.frame = CGRect(x: 414, y: 34, width: 82, height: 24)
                update.tag = index
                update.isEnabled = !isBusy
                update.toolTip = L("Повторить установку из GitHub", "Reinstall from GitHub")
                update.setAccessibilityLabel(L("Обновить «\(item.name)»", "Update “\(item.name)”"))
                row.addSubview(update)
                interactive.append(update)
            }

            let line = Surface()
            line.frame = CGRect(x: 12, y: rowHeight - 1, width: width - 24, height: 1)
            line.layer?.backgroundColor = paint.line.cgColor
            row.addSubview(line)
            scroll.document.addSubview(row)
        }
        scroll.document.scroll(.zero)
        updateEmptyState()
    }
}

@MainActor
final class ExtensionAddPanel: NSPanel, NSTextFieldDelegate {
    private let target: ExtensionManagerTarget
    private let home: URL?
    private var paint: Paint
    private let onFinish: (ExtensionReceipt?) -> Void

    private let kind = NSSegmentedControl(labels: [L("Навыки", "Skills"), L("MCP-сервер", "MCP server")],
                                         trackingMode: .selectOne, target: nil, action: nil)
    private let skillView = Surface()
    private let mcpView = Surface()
    private let stdioView = Surface()
    private let httpView = Surface()
    private let source = NSTextField()
    private let preview = NSTextView()
    private let nameField = NSTextField()
    private let mode = NSSegmentedControl(labels: ["stdio", "http"],
                                         trackingMode: .selectOne, target: nil, action: nil)
    private let commandField = NSTextField()
    private let argsView = NSTextView()
    private let urlField = NSTextField()
    private let messageLabel: NSTextField
    private let cancelButton = NSButton(title: L("Отмена", "Cancel"), target: nil, action: nil)
    private let primary = NSButton(title: L("Проверить", "Check"), target: nil, action: nil)
    private let agentsLabel = NSTextField(labelWithString: "")
    private var agentBoxes = [(AgentKind, NSButton)]()
    private let localButton = NSButton(title:L("Папка или ZIP…","Folder or ZIP…"),target:nil,action:nil)
    private let reviewList = Scroller()
    private let previewScroll = NSScrollView()
    private var choices = [SkillReview]()
    private var checked = Set<Int>()
    private var visibleChoice = 0
    private var completed = Set<Int>()
    private var confirmed = false
    private var lastReceipt: ExtensionReceipt?
    private var skillSelection = Set(ExtensionRules.supportedAgents)
    private var mcpSelection: Set<AgentKind> = [.codex, .agy]
    private var showingSkills = true
    private var local = false
    private var request: Task<Void, Never>?
    private var busy = false
    private var installing = false
    private var finished = false

    init(target: ExtensionManagerTarget, home: URL?, paint: Paint,
         onFinish: @escaping (ExtensionReceipt?) -> Void) {
        self.target = target
        self.home = home
        self.paint = paint
        self.onFinish = onFinish
        messageLabel = NSTextField(wrappingLabelWithString: "")
        super.init(contentRect: CGRect(x: 0, y: 0, width: 600, height: 548),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        title = L("Добавить навык или MCP", "Add skill or MCP")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        let surface = Surface()
        contentView = surface
        surface.layer?.backgroundColor = paint.solid.cgColor

        let heading = caption(L("Добавить навык или MCP", "Add skill or MCP"), 20, .semibold, paint.text)
        heading.frame = CGRect(x: 24, y: 18, width: 420, height: 27)
        let whereLabel = caption(target.summary, 12, .medium, paint.secondary)
        whereLabel.frame = CGRect(x: 24, y: 46, width: 552, height: 18)
        whereLabel.toolTip = target.summary
        kind.frame = CGRect(x: 24, y: 74, width: 552, height: 28)
        kind.segmentDistribution = .fillEqually
        kind.selectedSegment = 0
        kind.selectedSegmentBezelColor = paint.accent.blended(withFraction: 0.47, of: .black)
        kind.target = self
        kind.action = #selector(kindChanged)
        kind.setAccessibilityLabel(L("Тип расширения", "Extension type"))

        buildSkillView()
        buildMCPView()
        skillView.frame = CGRect(x: 24, y: 112, width: 552, height: 250)
        mcpView.frame = CGRect(x: 24, y: 112, width: 552, height: 250)

        agentsLabel.font = Prism.font(12, .medium)
        agentsLabel.textColor = paint.secondary
        agentsLabel.frame = CGRect(x: 24, y: 370, width: 552, height: 18)
        let agents = ExtensionRules.supportedAgents
        for (index, agent) in agents.enumerated() {
            let box = settingsAgentBox(agent.extensionTitle)
            box.controlSize = .small
            box.font = Prism.font(12, .regular)
            let column = index % 3
            let row = index / 3
            box.frame = CGRect(x: 24 + CGFloat(column) * 184, y: 391 + CGFloat(row) * 26,
                               width: 174, height: 24)
            box.state = .on
            box.setAccessibilityLabel(agent.extensionTitle)
            surface.addSubview(box)
            agentBoxes.append((agent, box))
        }

        messageLabel.font = Prism.font(12, .regular)
        messageLabel.textColor = paint.secondary
        messageLabel.maximumNumberOfLines = 2
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.isSelectable = false
        messageLabel.frame = CGRect(x: 24, y: 448, width: 552, height: 34)

        cancelButton.controlSize = .regular
        cancelButton.target = self
        cancelButton.action = #selector(dismissAction)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = CGRect(x: 24, y: 492, width: 132, height: 34)
        cancelButton.setAccessibilityLabel(L("Отмена", "Cancel"))
        primary.controlSize = .regular
        primary.target = self
        primary.action = #selector(proceed)
        primary.frame = CGRect(x: 358, y: 492, width: 218, height: 34)
        primary.setAccessibilityLabel(L("Проверить или добавить", "Check or add"))
        if isPrism { primary.bezelColor = NSColor(white: 0.24, alpha: 1) }

        if usesPrismSettings {
            titlebarSeparatorStyle = .none
            heading.stringValue = L("Добавить расширение", "Add extension")
            heading.frame.origin.y = 25
            whereLabel.frame.origin.y = 54
            kind.frame = CGRect(x:301,y:24,width:275,height:30)
            heading.frame.size.width = 275
            SettingsInk.segments(kind)
            SettingsInk.segments(mode)
            SettingsInk.rule(surface,y:84,width:600)
            SettingsInk.action(cancelButton)
            cancelButton.alignment = .left
            for field in [source,nameField,commandField,urlField] {
                field.font = Prism.font(13,.regular)
                field.textColor = SettingsInk.foreground
            }
            preview.textContainerInset = NSSize(width:13,height:14)
            preview.backgroundColor = PrismChrome.rail
            argsView.backgroundColor = PrismChrome.rail
            if isSettingsPreview {
                primary.toolTip = L("Проверка и установка доступны в рабочем окне", "Checking and installation are available in the full app")
                whereLabel.stringValue = L("Тестовое окно · без установки", "Preview window · no installation")
            }
        }
        surface.add(heading, whereLabel, kind, skillView, mcpView, agentsLabel,
                    messageLabel, cancelButton, primary)
        initialFirstResponder = source
        displaySkillInstructions()
        updateKindViews()
        updateModeViews()
        updateControls()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildSkillView() {
        let label = caption(L("Репозиторий или папка на GitHub", "GitHub repository or skill folder"), 12, .medium, paint.secondary)
        label.frame = CGRect(x: 0, y: 0, width: 552, height: 18)
        source.bezelStyle = .roundedBezel
        source.usesSingleLineMode = true
        source.placeholderString = "https://github.com/owner/repository"
        source.frame = CGRect(x: 0, y: 22, width: 399, height: 29)
        localButton.frame = CGRect(x:405,y:20,width:147,height:32)
        localButton.target = self
        localButton.action = #selector(openLocal)
        if usesPrismSettings { SettingsInk.action(localButton) }
        reviewList.frame = CGRect(x:0,y:62,width:206,height:186)
        reviewList.isHidden = true
        source.delegate = self
        source.target = self
        source.action = #selector(findFromField)
        source.lineBreakMode = .byTruncatingMiddle
        source.setAccessibilityLabel(L("Ссылка GitHub", "GitHub link"))
        previewScroll.frame = CGRect(x: 0, y: 62, width: 552, height: 186)
        previewScroll.hasVerticalScroller = true
        previewScroll.hasHorizontalScroller = false
        previewScroll.drawsBackground = false
        previewScroll.borderType = .noBorder
        previewScroll.wantsLayer = true
        previewScroll.layer?.cornerRadius = 10
        previewScroll.layer?.masksToBounds = true
        previewScroll.layer?.backgroundColor = paint.panel.cgColor
        preview.isEditable = false
        preview.isSelectable = true
        preview.isRichText = false
        preview.isVerticallyResizable = true
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        preview.textContainerInset = NSSize(width: 10, height: 10)
        preview.backgroundColor = paint.panel
        preview.textColor = paint.text
        preview.font = Prism.font(12.5, .regular)
        preview.frame = previewScroll.bounds
        preview.setAccessibilityLabel(L("Просмотр навыка", "Skill preview"))
        previewScroll.documentView = preview
        skillView.add(label, source, localButton, reviewList, previewScroll)
    }

    private func buildMCPView() {
        let nameLabel = caption(L("Имя MCP-сервера", "MCP server name"), 12, .medium, paint.secondary)
        nameLabel.frame = CGRect(x: 0, y: 0, width: 300, height: 18)
        nameField.bezelStyle = .roundedBezel
        nameField.usesSingleLineMode = true
        nameField.placeholderString = L("латиница, цифры, - и _", "Latin letters, digits, - and _")
        nameField.frame = CGRect(x: 0, y: 22, width: 300, height: 29)
        nameField.delegate = self
        nameField.setAccessibilityLabel(L("Имя MCP-сервера", "MCP server name"))
        let modeLabel = caption(L("Транспорт", "Transport"), 12, .medium, paint.secondary)
        modeLabel.frame = CGRect(x: 320, y: 0, width: 232, height: 18)
        mode.frame = CGRect(x: 320, y: 20, width: 232, height: 30)
        mode.segmentDistribution = .fillEqually
        mode.selectedSegment = 0
        mode.selectedSegmentBezelColor = paint.accent.blended(withFraction: 0.47, of: .black)
        mode.target = self
        mode.action = #selector(modeChanged)
        mode.setAccessibilityLabel(L("Транспорт MCP", "MCP transport"))
        mcpView.add(nameLabel, nameField, modeLabel, mode)

        stdioView.frame = CGRect(x: 0, y: 64, width: 552, height: 186)
        let commandLabel = caption(L("Команда", "Command"), 12, .medium, paint.secondary)
        commandLabel.frame = CGRect(x: 0, y: 0, width: 552, height: 18)
        commandField.bezelStyle = .roundedBezel
        commandField.usesSingleLineMode = true
        commandField.placeholderString = L("/usr/local/bin/server или npx", "/usr/local/bin/server or npx")
        commandField.frame = CGRect(x: 0, y: 22, width: 552, height: 29)
        commandField.delegate = self
        commandField.setAccessibilityLabel(L("Команда MCP", "MCP command"))
        let argumentsLabel = caption(L("Аргументы — по одному в строке", "Arguments — one per line"), 12, .medium, paint.secondary)
        argumentsLabel.frame = CGRect(x: 0, y: 60, width: 552, height: 18)
        let argumentsScroll = NSScrollView(frame: CGRect(x: 0, y: 82, width: 552, height: 96))
        argumentsScroll.hasVerticalScroller = true
        argumentsScroll.hasHorizontalScroller = false
        argumentsScroll.drawsBackground = false
        argumentsScroll.borderType = .noBorder
        argumentsScroll.wantsLayer = true
        argumentsScroll.layer?.cornerRadius = 10
        argumentsScroll.layer?.masksToBounds = true
        argumentsScroll.layer?.backgroundColor = paint.panel.cgColor
        argsView.isEditable = true
        argsView.isSelectable = true
        argsView.isRichText = false
        argsView.allowsUndo = true
        argsView.isVerticallyResizable = true
        argsView.isHorizontallyResizable = false
        argsView.autoresizingMask = [.width]
        argsView.textContainer?.widthTracksTextView = true
        argsView.textContainerInset = NSSize(width: 8, height: 8)
        argsView.backgroundColor = paint.panel
        argsView.textColor = paint.text
        argsView.insertionPointColor = paint.text
        argsView.font = Prism.font(12.5, .regular)
        argsView.frame = argumentsScroll.bounds
        argsView.setAccessibilityLabel(L("Аргументы MCP", "MCP arguments"))
        argumentsScroll.documentView = argsView
        stdioView.add(commandLabel, commandField, argumentsLabel, argumentsScroll)

        httpView.frame = CGRect(x: 0, y: 64, width: 552, height: 186)
        let urlLabel = caption("URL", 12, .medium, paint.secondary)
        urlLabel.frame = CGRect(x: 0, y: 0, width: 552, height: 18)
        urlField.bezelStyle = .roundedBezel
        urlField.usesSingleLineMode = true
        urlField.placeholderString = "https://"
        urlField.frame = CGRect(x: 0, y: 22, width: 552, height: 29)
        urlField.delegate = self
        urlField.setAccessibilityLabel(L("URL MCP-сервера", "MCP server URL"))
        let hint = NSTextField(wrappingLabelWithString: L("Поддерживаются https:// и локальные http://localhost или http://127.0.0.1. Учётные данные и параметры запроса не сохраняются.", "Supports https:// and local http://localhost or http://127.0.0.1. Credentials and query parameters are not saved."))
        hint.font = Prism.font(12, .regular)
        hint.textColor = paint.secondary
        hint.frame = CGRect(x: 0, y: 62, width: 552, height: 52)
        hint.isSelectable = false
        httpView.add(urlLabel, urlField, hint)

        mcpView.add(stdioView, httpView)
        httpView.isHidden = true
    }

    private func displaySkillInstructions() {
        preview.textColor = paint.secondary
        preview.string = L("Навык — это инструкция для агента с примерами и вспомогательными файлами.\n\nВставь ссылку на GitHub или выбери папку либо ZIP. NEKYIA найдёт все навыки внутри.\n\nПроверь автора, файлы и инструкции до установки.",
                           "A skill gives an agent instructions, examples and supporting files.\n\nPaste a GitHub link or choose a folder or ZIP. NEKYIA will find the skills inside.\n\nReview the source, files and instructions before installing.")
        preview.scrollToBeginningOfDocument(nil)
    }

    private func resetPreview() {
        local = false
        confirmed = false
        choices.removeAll()
        checked.removeAll()
        completed.removeAll()
        reviewList.isHidden = true
        previewScroll.frame = CGRect(x:0,y:62,width:552,height:186)
        preview.setFrameSize(previewScroll.contentSize)
        displaySkillInstructions()
        updateControls()
    }

    func suggest(_ github: String, from name: String) {
        kind.selectedSegment = 0
        source.stringValue = github
        updateKindViews()
        showMessage(L("Предложение агента · \(name). Сначала проверь источник.",
                      "Agent suggestion · \(name). Review the source before installing."),error:false)
    }
    func chooseMCP() {
        kind.selectedSegment = 1
        updateKindViews()
        initialFirstResponder = nameField
    }

    @objc private func openLocal() {
        guard !busy, !isSettingsPreview else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = true
        picker.allowedContentTypes = [.zip,.folder]
        picker.allowsMultipleSelection = false
        picker.resolvesAliases = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        resetPreview()
        local = true
        source.stringValue = url.lastPathComponent
        scan { try await LocalSkills.importSkills(url) }
    }

    private func scan(_ fetch: @escaping @Sendable () async throws -> [SkillReview]) {
        guard !busy else { return }
        setBusy(true)
        showMessage(nil,error:false)
        primary.title = L("Ищу…","Finding…")
        preview.string = L("Проверяю папки и читаю SKILL.md…","Looking for skills and reading SKILL.md…")
        request = Task { @MainActor [weak self] in
            do {
                let rows = try await fetch()
                guard let self, !self.finished, !Task.isCancelled else { return }
                self.setBusy(false)
                self.showReviews(rows)
                let skipped = rows.first?.skipped ?? []
                let label = rows.count == 1
                    ? L("Проверь инструкции. Навык будет доступен при следующем запуске агента.",
                        "Review the instructions. Start a new agent session after installing.")
                    : L("Найдено навыков · \(rows.count). Нажми на название для просмотра. Отметь нужные навыки.",
                        "Found \(rows.count) skills. Click a name to review it. Check the skills to install.")
                self.showMessage(skipped.isEmpty ? label : L("Пропущено · \(skipped.count). ","Skipped \(skipped.count). ") + skipped.joined(separator:"\n"), error:!skipped.isEmpty)
            } catch {
                guard let self, !Task.isCancelled, !self.finished else { return }
                let fromFile = self.local
                self.resetPreview()
                if fromFile { self.source.stringValue = "" }
                self.primary.title = self.primaryTitle
                self.setBusy(false)
                self.showMessage(ExtensionErrorText.message(error),error:true)
            }
        }
    }

    func showReviews(_ rows:[SkillReview]) {
        choices = rows
        visibleChoice = 0
        checked = rows.count == 1 ? [0] : []
        reviewList.contentView.scroll(to:.zero)
        renderReviews()
    }

    @objc private func markSkill(_ sender:NSButton) {
        guard !busy else { return }
        if sender.tag == -1 {
            checked = sender.state == .on ? Set(choices.indices).subtracting(completed) : []
        } else {
            visibleChoice = sender.tag
            if sender.state == .on { checked.insert(sender.tag) }
            else { checked.remove(sender.tag) }
        }
        renderReviews()
    }
    @objc private func readChoice(_ sender:NSButton) {
        guard !busy else { return }
        visibleChoice = sender.tag
        renderReviews()
    }
    private func renderReviews() {
        guard choices.indices.contains(visibleChoice) else { return }
        let many = choices.count > 1
        reviewList.isHidden = !many
        reviewList.document.clear()
        if many {
            reviewList.document.frame = CGRect(x:0,y:0,width:196,height:(choices.count+1)*30)
            for i in -1..<choices.count {
                let y = (i+1)*30
                let title = i == -1 ? L("Все (\(choices.count))","All (\(choices.count))") : choices[i].name
                let check = settingsAgentBox("")
                check.tag = i
                check.frame = CGRect(x:0,y:y+3,width:23,height:24)
                check.state = (i < 0 ? checked.count+completed.count == choices.count : checked.contains(i) || completed.contains(i)) ? .on : .off
                check.isEnabled = !busy && !completed.contains(i) && !isSettingsPreview
                check.setAccessibilityLabel(title)
                check.target = self
                check.action = #selector(markSkill(_:))
                let label = NSButton(title:title,target:self,action:#selector(readChoice(_:)))
                label.isBordered = false
                label.alignment = .left
                label.tag = i
                label.font = Prism.font(12,i == visibleChoice ? .semibold : .regular)
                label.contentTintColor = i == visibleChoice ? paint.text : paint.secondary
                label.cell?.lineBreakMode = .byTruncatingTail
                label.frame = CGRect(x:25,y:y,width:168,height:29)
                label.toolTip = i < 0 ? title : choices[i].folder + "\n" + choices[i].summary
                if i < 0 {
                    label.target = check
                    label.action = #selector(NSButton.performClick(_:))
                }
                reviewList.document.add(check,label)
            }
        }
        previewScroll.frame = CGRect(x:many ? 212 : 0,y:62,width:many ? 340 : 552,height:186)
        let entry = choices[visibleChoice]
        let size = ByteCountFormatter.string(fromByteCount:Int64(entry.bytes),countStyle:.file)
        let files = entry.files.map(\.path).joined(separator:"\n")
        preview.textColor = paint.text
        preview.setFrameSize(previewScroll.contentSize)
        let count = L("Файлов · \(entry.files.count)",entry.files.count == 1 ? "1 file" : "\(entry.files.count) files")
        preview.string = "\(entry.name)\n\(count) · \(size)\n" +
            (entry.folder.isEmpty ? "" : "\(entry.folder)\n") +
            (entry.summary.isEmpty ? "" : "\n\(entry.summary)\n") +
            "\n" + L("Инструкции","Instructions") + "\n\n" + entry.instructions +
            "\n\n" + L("Файлы","Files") + "\n" + files
        preview.scrollToBeginningOfDocument(nil)
        primary.title = primaryTitle
        updateControls()
    }

    private func updateKindViews() {
        let skill = kind.selectedSegment == 0
        if skill, target.device.kind == .local, target.root == nil {
            agentsLabel.stringValue = L("Агенты · DAIMON также читает навыки Codex из ~/.agents/skills",
                                        "Agents · DAIMON also reads Codex skills from ~/.agents/skills")
        } else {
            agentsLabel.stringValue = L("Агенты", "Agents")
        }
        if skill != showingSkills {
            if showingSkills { skillSelection = Set(selectedAgents()) }
            else { mcpSelection = Set(selectedAgents()) }
            for (agent,box) in agentBoxes {
                box.state = (skill ? skillSelection : mcpSelection).contains(agent) ? .on : .off
            }
            showingSkills = skill
        }
        skillView.isHidden = !skill
        mcpView.isHidden = skill
        primary.title = primaryTitle
        updateControls()
    }

    private func updateModeViews() {
        let stdio = mode.selectedSegment == 0
        stdioView.isHidden = !stdio
        httpView.isHidden = stdio
    }

    private var primaryTitle: String {
        if kind.selectedSegment == 0 {
            if choices.isEmpty { return L("Найти навыки", "Find skills") }
            if completed.count == choices.count { return L("Готово","Done") }
            if checked.isEmpty {return L("Выбери навыки","Select skills")}
            return L("Установить (\(checked.count))", "Install (\(checked.count))")
        }
        return L("Добавить MCP", "Add MCP")
    }

    private func selectedAgents() -> [AgentKind] {
        agentBoxes.filter { $0.1.state == .on }.map(\.0)
    }

    private func showMessage(_ text: String?, error: Bool) {
        messageLabel.stringValue = text ?? ""
        messageLabel.textColor = error ? .systemRed : paint.secondary
        messageLabel.toolTip = text
    }

    private func updateControls() {
        source.isEnabled = !busy
        localButton.isEnabled = !busy && !isSettingsPreview
        nameField.isEnabled = !busy
        mode.isEnabled = !busy
        commandField.isEnabled = !busy
        argsView.isEditable = !busy
        urlField.isEnabled = !busy
        kind.isEnabled = !busy
        for (_, box) in agentBoxes { box.isEnabled = !busy }
        primary.isEnabled = !busy && !isSettingsPreview && (kind.selectedSegment != 0 || choices.isEmpty || !checked.isEmpty || completed.count == choices.count)
        cancelButton.isEnabled = !installing
    }

    private func setBusy(_ value: Bool) {
        busy = value
        updateControls()
    }

    @objc private func kindChanged() {
        guard !busy else { return }
        showMessage(nil, error: false)
        updateKindViews()
    }

    @objc private func modeChanged() {
        guard !busy else { return }
        showMessage(nil, error: false)
        updateModeViews()
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === source {
            resetPreview()
            request?.cancel()
            request = nil
            primary.title = primaryTitle
            showMessage(nil, error: false)
            displaySkillInstructions()
        } else if !busy {
            showMessage(nil, error: false)
        }
    }

    @objc private func proceed() {
        guard !busy, !isSettingsPreview else { return }
        if confirmed { complete(lastReceipt); return }
        if kind.selectedSegment == 0 {
            proceedSkill()
        } else {
            proceedMCP()
        }
    }

    @objc private func findFromField() {
        guard !busy, !isSettingsPreview, choices.isEmpty, !source.stringValue.isEmpty else {return}
        proceedSkill()
    }

    private func proceedSkill() {
        if choices.isEmpty {
            do {
                let url = try SkillSource(source.stringValue)
                scan { try await url.discover() }
            } catch { showMessage(ExtensionErrorText.message(error),error:true) }
            return
        }
        guard !checked.isEmpty else { if let lastReceipt { complete(lastReceipt) }; return }
        let agents: [AgentKind]
        do {
            agents = try ExtensionRules.validatedAgents(selectedAgents())
        } catch { showMessage(ExtensionErrorText.message(error),error:true); return }
        installing = true
        setBusy(true)
        let target = self.target, home = self.home
        let batch = checked.sorted()
        request = Task { @MainActor [weak self] in
            guard let self else { return }
            var failures = [String]()
            for (number,index) in batch.enumerated() {
                guard !Task.isCancelled, !self.finished else { return }
                let entry = self.choices[index]
                self.primary.title = "\(number+1) / \(batch.count)"
                self.showMessage(L("Устанавливаю \(entry.name)…","Installing \(entry.name)…"),error:false)
                do {
                    let bundle = try await entry.download()
                    try Task.checkCancellation()
                    let receipt = try await Task.detached(priority:.userInitiated) {
                        try target.makeManager(home:home).addSkill(bundle,agents:agents)
                    }.value
                    self.completed.insert(index)
                    self.checked.remove(index)
                    self.lastReceipt = receipt
                } catch {
                    failures.append(entry.name + " · " + ExtensionErrorText.message(error))
                }
            }
            guard !self.finished else { return }
            self.installing = false
            self.setBusy(false)
            if failures.isEmpty {
                self.renderReviews()
                self.primary.title = L("Готово","Done")
                self.primary.isEnabled = true
                self.source.isEnabled = false
                self.localButton.isEnabled = false
                self.kind.isEnabled = false
                self.cancelButton.isHidden = true
                for (_,box) in self.agentBoxes { box.isEnabled = false }
                for control in self.reviewList.document.subviews.compactMap({$0 as? NSControl}) { control.isEnabled = false }
                self.showMessage(L("Установлено · \(self.completed.count). Запусти новую сессию агента, чтобы использовать навыки.",
                                   "Installed · \(self.completed.count). Start a new agent session to use the skills."),error:false)
                self.confirmed = true
                return
            }
            self.renderReviews()
            self.showMessage(failures.joined(separator:"\n"),error:true)
        }
    }

    private func proceedMCP() {
        let draft = ExtensionMCPServerDraft(
            name: nameField.stringValue,
            mode: mode.selectedSegment == 0 ? .stdio : .http,
            command: commandField.stringValue,
            arguments: argsView.string,
            url: urlField.stringValue)
        let validated: (name: String, transport: ServerTransport)
        do {
            validated = try draft.validated()
        } catch {
            showMessage(ExtensionErrorText.message(error), error: true)
            return
        }
        let agents: [AgentKind]
        do {
            agents = try ExtensionRules.validatedAgents(selectedAgents())
        } catch {
            showMessage(ExtensionErrorText.message(error), error: true)
            return
        }
        installing = true
        setBusy(true)
        primary.title = L("Устанавливаю…", "Installing…")
        showMessage(L("Устанавливаю MCP-сервер…", "Installing MCP server…"), error: false)
        let target = self.target
        let home = self.home
        request?.cancel()
        request = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<ExtensionReceipt, ExtensionOperationFailure> in
                do {
                    let manager = try target.makeManager(home: home)
                    return .success(try manager.addServer(name: validated.name,
                                                          transport: validated.transport,
                                                          agents: agents))
                } catch {
                    return .failure(ExtensionOperationFailure(message: ExtensionErrorText.message(error)))
                }
            }.value
            guard let self, !self.finished else { return }
            self.installing = false
            switch result {
            case .success(let receipt):
                self.complete(receipt)
            case .failure(let failure):
                self.setBusy(false)
                self.primary.title = self.primaryTitle
                self.showMessage(failure.message, error: true)
            }
        }
    }

    @objc private func dismissAction() {
        dismiss()
    }

    func dismiss() {
        guard !installing else { return }
        request?.cancel()
        request = nil
        complete(lastReceipt)
    }

    func cancel() {
        request?.cancel()
        request = nil
        installing = false
        busy = false
        complete(nil)
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    private func complete(_ receipt: ExtensionReceipt?) {
        guard !finished else { return }
        finished = true
        request?.cancel()
        request = nil
        busy = false
        installing = false
        sheetParent?.endSheet(self)
        onFinish(receipt)
    }
}
