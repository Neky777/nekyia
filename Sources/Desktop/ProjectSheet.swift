import AppKit

/// A new folder is the only path that may provision GitHub. Opening an
/// existing folder just selects the first process for that workspace.
final class ProjectSheet: NSPanel, NSTextFieldDelegate {
    private weak var host: Host?
    private let existing: URL?
    private var parentFolder: URL
    private let nameField = NSTextField()
    private let folderButton = NSButton()
    private let github = settingsAgentBox(L("Приватный репозиторий на GitHub", "Private repository on GitHub"))
    private let repository = caption("", 12, .regular, .secondaryLabelColor)
    private let agents = NSPopUpButton()
    private var kinds = AgentKind.allCases
    private var macAgent = AgentKind.zsh
    private var serverAgent: AgentKind?
    private let device = NSPopUpButton()
    private let serverSummary = caption("", 12, .medium, .secondaryLabelColor)
    private let reload = NSButton()
    private var devices = [ServerDestination]()
    private var server: ServerDestination? {
        let index = device.indexOfSelectedItem - 1
        return devices.indices.contains(index) ? devices[index] : nil
    }
    private var remote: RemoteTarget?
    private let serverGitHub = settingsAgentBox(L("Приватный репозиторий на GitHub", "Private repository on GitHub"))
    private var canPublishOnServer = false
    private var directory = ""
    private var inspection: Task<Void,Never>?
    private var inspectionError: String?
    // A connection can drop after the host has already created a project.
    // Keep each unresolved destination for the lifetime of this sheet. A
    // different Linux path can still name the same GitHub repository.
    private var folderIssues = [String:[String:String]]()
    private var unconfirmedRepositories = [String:Set<String>]()
    private enum Source: Int { case new, clone }
    private let source = NSSegmentedControl(labels: [L("Новый", "New"), L("Из GitHub", "From GitHub")],
                                            trackingMode: .selectOne, target: nil, action: nil)
    private let repositoryField = NSTextField()
    private let nameLabel = NSTextField(labelWithString: L("Название", "Name"))
    private let repoLabel = NSTextField(labelWithString: L("Репозиторий", "Repository"))
    private let nameDivider = Surface()
    private let folderLabel = NSTextField(labelWithString: L("Папка", "Folder"))
    private var sourceMode: Source = .new
    private var autoName = ""
    private var nameEdited = false
    private let hint = caption("", 12, .regular, .secondaryLabelColor)
    private let submit = FlowButton("",.primary)
    private let dismiss = FlowButton()
    private let browse = FlowButton()
    private let spinner = NSProgressIndicator()
    // Only path lookup: never runs gh or touches the network while opening the form.
    private let canPublish: Bool
    private(set) var busy = false
    var selected: AgentKind {
        let index = agents.indexOfSelectedItem
        return kinds.indices.contains(index) ? kinds[index] : .zsh
    }

    init(_ host: Host, existing: URL? = nil, parent: URL) {
        self.host = host
        self.existing = existing
        self.parentFolder = parent
        let creating = existing == nil
        self.canPublish = isFlowPreview || host.runtime.executable("gh") != nil
        let h: CGFloat = usesPrismSettings ? (creating ? 400 : 232) : (creating ? 420 : 240)
        super.init(contentRect: NSRect(x: 0, y: 0, width: usesPrismSettings ? 472 : 448, height: h),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        appearance = host.window.effectiveAppearance
        title = creating ? L("Новый проект", "New Project") : L("Открыть проект", "Open Project")
        let body = Surface()
        contentView = body
        body.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        func label(_ text: String, _ y: CGFloat, _ large: Bool = false) -> NSTextField {
            let field = caption(text, large ? 20 : 13, large ? .bold : .medium, .labelColor)
            field.frame = CGRect(x: 24, y: y, width: 400, height: large ? 29 : 18)
            body.addSubview(field)
            return field
        }
        func button(_ view: NSButton, _ title: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
            view.title = title
            view.bezelStyle = .rounded
            view.target = self
            view.action = action
            view.frame = CGRect(x: x, y: y, width: w, height: 32)
            body.addSubview(view)
        }
        let heading = label(existing?.lastPathComponent ?? title, 21, true)
        if let existing {
            let path = caption((existing.path as NSString).abbreviatingWithTildeInPath, 12, .regular, .secondaryLabelColor)
            path.lineBreakMode = .byTruncatingMiddle
            path.toolTip = existing.path
            path.frame = CGRect(x: 24, y: 53, width: 400, height: 18)
            if usesPrismSettings {
                path.frame = CGRect(x:26,y:55,width:420,height:19)
                path.textColor = SettingsInk.secondary
            }
            body.addSubview(path)
        } else {
            source.selectedSegment = 0
            source.segmentDistribution = .fillEqually
            source.target = self
            source.action = #selector(changeSource)
            source.setAccessibilityLabel(L("Источник проекта", "Project Source"))
            source.frame = CGRect(x: 24, y: 56, width: 400, height: 27)
            body.addSubview(source)
            nameField.placeholderString = L("Название проекта", "Project Name")
            nameField.setAccessibilityLabel(L("Название проекта", "Project Name"))
            nameField.frame = CGRect(x: 24, y: 91, width: 400, height: 30)
            nameField.controlSize = .large
            nameField.font = .systemFont(ofSize: 14)
            nameField.bezelStyle = .roundedBezel
            nameField.usesSingleLineMode = true
            nameField.delegate = self
            initialFirstResponder = nameField
            body.addSubview(nameField)
            repositoryField.placeholderString = L("owner/repo или https://github.com/owner/repo",
                                                  "owner/repo or https://github.com/owner/repo")
            repositoryField.setAccessibilityLabel(L("Репозиторий GitHub", "GitHub Repository"))
            repositoryField.frame = CGRect(x: 24, y: 91, width: 400, height: 30)
            repositoryField.controlSize = .large
            repositoryField.font = .systemFont(ofSize: 14)
            repositoryField.bezelStyle = .roundedBezel
            repositoryField.usesSingleLineMode = true
            repositoryField.delegate = self
            repositoryField.isHidden = true
            body.addSubview(repositoryField)
            button(folderButton, "", #selector(chooseParent), 19, 126, 410)
            folderButton.image = glyph("folder", size: 13)
            folderButton.imagePosition = .imageLeading
            folderButton.cell?.lineBreakMode = .byTruncatingMiddle
            github.state = host.options.autoRepository ? .on : .off
            github.toolTip = L("Создаёт приватный репозиторий с начальным коммитом и основной веткой. Локальные файлы не отправляются.",
                               "Creates a private repository with an initial commit and default branch. Local files are not uploaded.")
            github.target = self
            github.action = #selector(refreshForm)
            github.frame = CGRect(x: 22, y: 147, width: 402, height: 23)
            repository.frame = CGRect(x: 44, y: 173, width: 380, height: 18)
            body.add(github, repository)
            button(browse, L("Открыть папку…", "Open Folder…"), #selector(openExisting), 18, h - 55, 137)
        }
        let agentLabel = label(L("Начать с", "Start With"), h - 157)
        agents.frame = CGRect(x: 20, y: h - 132, width: 408, height: 34)
        agents.controlSize = .large
        agents.autoenablesItems = false
        agents.target = self
        agents.action = #selector(refreshForm)
        agents.setAccessibilityLabel(L("Агент или терминал", "Agent or Terminal"))
        macAgent = host.options.firstAgent ?? host.favorite
        localAgents(host)
        hint.frame = CGRect(x: 24, y: h - 93, width: 404, height: 19)
        body.add(agents, hint)
        button(dismiss, L("Отмена", "Cancel"), #selector(cancelSheet), 207, h - 55, 100)
        dismiss.keyEquivalent = "\u{1b}"
        button(submit, creating ? L("Создать", "Create") : L("Открыть", "Open"), #selector(accept), 318, h - 55, 111)
        submit.keyEquivalent = "\r"
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = CGRect(x: 192, y: h - 48, width: 16, height: 16)
        body.addSubview(spinner)
        if usesPrismSettings {
            body.layer?.backgroundColor = NSColor.black.cgColor
            backgroundColor = .black
            appearance = NSAppearance(named:.darkAqua)
            heading.frame = CGRect(x:26,y:22,width:420,height:26)
            heading.font = Prism.font(18,.semibold)
            heading.textColor = PrismChrome.text
            func rule(_ y:CGFloat) {
                let hair = Surface()
                hair.frame = CGRect(x:26,y:y,width:420,height:1)
                hair.layer?.backgroundColor = SettingsInk.line.cgColor
                body.add(hair)
            }
            if creating {
                FlowInk.field(nameField)
                FlowInk.field(repositoryField)
                nameField.placeholderString = L("Название проекта", "Project name")
                repositoryField.placeholderString = L("owner/repo или ссылка GitHub", "owner/repo or GitHub URL")
                for label in [nameLabel,repoLabel,folderLabel] {
                    label.font = Prism.font(13,.regular)
                    label.textColor = PrismChrome.primary
                    label.setAccessibilityElement(false)
                    body.addSubview(label)
                }
                rule(116)
                nameDivider.frame = CGRect(x:26,y:148,width:420,height:1)
                nameDivider.layer?.backgroundColor = SettingsInk.line.cgColor
                body.addSubview(nameDivider)
                folderButton.image = nil
                SettingsInk.action(folderButton,icon:"chevron.right")
                rule(254)
                browse.frame = CGRect(x:15,y:h-55,width:142,height:32)
                source.font = Prism.font(13,.medium)
                SettingsInk.segments(source)
                source.frame = CGRect(x:26,y:54,width:420,height:27)
            } else {
                rule(84)
            }
            agentLabel.frame = CGRect(x:26,y:h-128,width:122,height:20)
            agentLabel.textColor = PrismChrome.primary
            agents.controlSize = .regular
            agents.frame = CGRect(x:164,y:h-135,width:286,height:30)
            hint.frame = CGRect(x:26,y:h-96,width:420,height:20)
            hint.textColor = SettingsInk.secondary
            dismiss.frame = CGRect(x:236,y:h-55,width:90,height:32)
            submit.frame = CGRect(x:336,y:h-55,width:110,height:32)
            spinner.frame.origin = CGPoint(x:203,y:h-47)
        }
        if creating {
            devices = isFlowPreview
                ? [ServerDestination(host:"fixture.invalid", name:"Server AI", paired:false)]
                : ServerDestination.choices(host)
            if !devices.isEmpty {
                let x: CGFloat = usesPrismSettings ? 236 : 214
                heading.frame.size.width = x - heading.frame.minX - 8
                device.frame = CGRect(x:x,y:19,width:210,height:30)
                device.addItems(withTitles:[L("Этот Mac","This Mac")] + devices.map(\.name))
                for (index,item) in devices.enumerated() { device.item(at:index+1)?.toolTip = item.host }
                device.target = self
                device.action = #selector(changeDevice)
                device.setAccessibilityLabel(L("Где создать проект","Project destination"))
                SettingsInk.menu(device)
                serverSummary.frame = CGRect(x:github.frame.minX,y:148,width:github.frame.width-104,height:21)
                serverSummary.lineBreakMode = .byTruncatingTail
                button(reload,L("Обновить","Refresh"),#selector(inspectServer),x+111,141,99)
                if usesPrismSettings { SettingsInk.action(reload,icon:"arrow.clockwise") }
                serverGitHub.state = .off
                serverGitHub.toolTip = L("Создать приватный репозиторий через gh на этом сервере и клонировать его в новую папку.",
                                        "Create a private repository with this server’s gh account and clone it into the new folder.")
                serverGitHub.target = self
                serverGitHub.action = #selector(refreshForm)
                body.add(device,serverSummary,serverGitHub)
                serverSummary.isHidden = true
                reload.isHidden = true
            }
        }
        if creating { layoutFields() }
        refreshForm()
    }

    /// Keeps both source modes inside the same sheet bounds in both layouts.
    private func layoutFields() {
        guard existing == nil else { return }
        let remote = server != nil
        if usesPrismSettings {
            let cloning = sourceMode == .clone
            let nameY: CGFloat = cloning ? 120 : 88
            nameLabel.frame = CGRect(x:26,y:nameY+3,width:98,height:20)
            nameField.frame = CGRect(x:128,y:nameY,width:318,height:25)
            repoLabel.frame = CGRect(x:26,y:91,width:98,height:20)
            repoLabel.isHidden = !cloning
            nameDivider.isHidden = !cloning
            switch sourceMode {
            case .new:
                folderLabel.frame = CGRect(x:26,y:137,width:98,height:22)
                folderButton.frame = CGRect(x:128,y:130,width:318,height:30)
                github.frame = CGRect(x:26,y:168,width:416,height:24)
                repository.frame = CGRect(x:remote ? 26 : 50,y:196,width:remote ? 420 : 396,height:19)
            case .clone:
                repositoryField.frame = CGRect(x:128,y:88,width:318,height:25)
                folderLabel.frame = CGRect(x:26,y:168,width:98,height:22)
                folderButton.frame = CGRect(x:128,y:161,width:318,height:30)
                repository.frame = CGRect(x:26,y:198,width:420,height:19)
            }
            if remote {
                serverSummary.frame = CGRect(x:26,y:224,width:316,height:20)
                reload.frame = CGRect(x:350,y:218,width:96,height:28)
            } else {
                serverSummary.frame = CGRect(x:github.frame.minX,y:170,width:github.frame.width-104,height:21)
                reload.frame = CGRect(x:350,y:164,width:96,height:28)
            }
        } else {
            switch sourceMode {
            case .new:
                nameField.frame = CGRect(x:24,y:91,width:400,height:30)
                folderButton.frame = CGRect(x:19,y:126,width:410,height:32)
                github.frame = CGRect(x:22,y:167,width:402,height:23)
                repository.frame = CGRect(x:remote ? 24 : 44,y:196,width:remote ? 400 : 380,height:18)
            case .clone:
                repositoryField.frame = CGRect(x:24,y:91,width:400,height:30)
                nameField.frame = CGRect(x:24,y:125,width:400,height:30)
                folderButton.frame = CGRect(x:19,y:160,width:410,height:32)
                repository.frame = CGRect(x:24,y:196,width:400,height:18)
            }
            if remote {
                serverSummary.frame = CGRect(x:24,y:218,width:296,height:21)
                reload.frame = CGRect(x:322,y:213,width:99,height:28)
            } else {
                serverSummary.frame = CGRect(x:github.frame.minX,y:167,width:github.frame.width-104,height:21)
                reload.frame = CGRect(x:323,y:163,width:99,height:28)
            }
        }
        submit.title = sourceMode == .clone ? L("Клонировать", "Clone") : L("Создать", "Create")
        github.isHidden = sourceMode == .clone || remote
        serverGitHub.frame = github.frame
        serverGitHub.isHidden = sourceMode == .clone || !remote
        repositoryField.isHidden = sourceMode != .clone
        repositoryField.isEnabled = !busy && sourceMode == .clone
        folderLabel.isHidden = !usesPrismSettings
    }

    private func localAgents(_ host:Host) {
        agents.removeAllItems()
        kinds = AgentKind.allCases
        for kind in AgentKind.allCases {
            let enabled = isFlowPreview || host.runtime.has(kind)
            agents.addItem(withTitle: enabled ? kind.title : L("\(kind.title) · не найден", "\(kind.title) · not found"))
            agents.lastItem?.isEnabled = enabled
            agents.lastItem?.image = glyph(kind.symbol, size: 13)
            agents.lastItem?.toolTip = enabled ? kind.detail : L("\(kind.title) не найден в PATH", "\(kind.title) not found in PATH")
        }
        let preferred = isFlowPreview || host.runtime.has(macAgent) ? macAgent : kinds.first(where:host.runtime.has) ?? .zsh
        agents.selectItem(at:kinds.firstIndex(of:preferred) ?? 0)
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === repositoryField {
            suggestName()
        } else if let field = obj.object as? NSTextField, field === nameField {
            nameEdited = !field.stringValue.isEmpty && field.stringValue != autoName
        }
        refreshForm()
    }

    private func suggestName() {
        guard sourceMode == .clone, existing == nil else { return }
        let suggestion = ProjectCreation.repository(from: repositoryField.stringValue)?.name ?? ""
        let current = nameField.stringValue
        if current.isEmpty || !nameEdited || current == autoName {
            nameField.stringValue = suggestion
            autoName = suggestion
            nameEdited = false
        }
    }

    @objc private func changeSource() {
        guard !busy, existing == nil else { return }
        sourceMode = Source(rawValue: source.selectedSegment) ?? .new
        if sourceMode == .clone {
            serverGitHub.state = .off
            suggestName()
        }
        layoutFields()
        refreshForm()
        makeFirstResponder(sourceMode == .clone ? repositoryField : nameField)
    }

    @objc private func refreshForm() {
        guard !busy else { return }
        hint.stringValue = selected.detail
        hint.setAccessibilityLabel(hint.stringValue)
        if usesPrismSettings {
            FlowInk.menu(agents)
            let name = agents.title as NSString
            let width = min(286,ceil(name.size(withAttributes:[.font:agents.font ?? Prism.font(12.5)]).width)+55)
            agents.frame = CGRect(x:450-width,y:agents.frame.minY,width:width,height:30)
        }
        if existing != nil { return }
        if let server { refreshServer(server); return }
        let name = nameField.stringValue
        folderButton.title = "  " + (parentFolder.path as NSString).abbreviatingWithTildeInPath
        folderButton.toolTip = L("Выбрать родительскую папку", "Choose a parent folder")
        if usesPrismSettings {
            folderButton.title = isFlowPreview ? (parentFolder == host?.exampleRoot ? "~/Developer" : "~/Developer/Studio") : (parentFolder.path as NSString).abbreviatingWithTildeInPath
            folderButton.toolTip = folderButton.title
            folderButton.setAccessibilityLabel(L("Папка проекта", "Project Folder"))
        }
        let cloneMode = sourceMode == .clone
        let repositoryChoice = cloneMode ? ProjectCreation.repository(from: repositoryField.stringValue) : nil
        let slug = ProjectCreation.slug(for: name)
        let destination = try? ProjectCreation.location(parent: parentFolder, name: name)
        var issue: String?
        if !name.isEmpty {
            if destination == nil { issue = L("Проверь название папки", "Check the folder name") }
            else if let destination, FileManager.default.fileExists(atPath: destination.path) {
                issue = L("Папка уже существует. Открой её через ⌘O.", "The folder already exists. Open it with ⌘O.")
            } else if !cloneMode && github.state == .on && canPublish && !ProjectCreation.validSlug(slug) {
                issue = L("Выбери другое имя для GitHub", "Choose a different name for GitHub")
            }
        }
        if cloneMode, issue == nil {
            let raw = repositoryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty, repositoryChoice == nil {
                issue = L("Проверь адрес GitHub: owner/repo или ссылка", "Check the GitHub address: owner/repo or a link")
            }
        }
        repository.textColor = issue == nil ? (usesPrismSettings ? SettingsInk.secondary : .secondaryLabelColor) : .systemOrange
        if cloneMode {
            repository.stringValue = issue ?? (repositoryChoice.map {
                L("GitHub · \($0.slug)", "GitHub · \($0.slug)")
            } ?? L("owner/repo или https://github.com/owner/repo", "owner/repo or https://github.com/owner/repo"))
            repository.setAccessibilityLabel(repository.stringValue)
            repository.toolTip = repositoryChoice.map {
                L("Клонирует \($0.slug) в новую папку. Приватные репозитории используют вход gh, если он доступен.",
                  "Clones \($0.slug) into a new folder. Private repositories use the gh sign-in when available.")
            } ?? repository.stringValue
            submit.isEnabled = destination != nil && issue == nil && repositoryChoice != nil
            return
        }
        let ghMissing = github.state == .on && !canPublish
        repository.stringValue = issue ?? (ghMissing
            ? (ProjectCreation.validSlug(slug)
                ? L("Нет gh. Подключи GitHub позже из меню проекта.",
                    "No gh. Connect GitHub later from the project menu.")
                : L("gh не найден — только локальный Git", "gh not found — local Git only"))
            : github.state == .off ? L("Только локальный Git", "Local Git only") :
            (slug.isEmpty ? L("В текущем аккаунте GitHub CLI", "In your current GitHub CLI account") :
                L("Приватный GitHub · \(slug) · ветка для команды", "Private GitHub · \(slug) · team-ready default branch")))
        repository.setAccessibilityLabel(repository.stringValue)
        repository.toolTip = repository.stringValue
        if issue == nil, github.state == .on, canPublish, !slug.isEmpty, server == nil {
            repository.toolTip = L("GitHub создаст приватный репозиторий с начальным коммитом. NEKYIA получит основную ветку и настроит отслеживание; локальные файлы не отправляются.",
                                   "GitHub creates a private repository with an initial commit. NEKYIA fetches and tracks its default branch; local files are not uploaded.")
        }
        submit.isEnabled = destination != nil && issue == nil
    }

    @objc private func changeDevice() {
        guard let host, !busy else { return }
        if reload.isHidden { macAgent = selected }
        serverAgent = host.options.firstAgent ?? macAgent
        // A local preference (or another server) cannot opt this account in.
        serverGitHub.state = .off
        canPublishOnServer = false
        inspection?.cancel()
        inspection = nil
        remote = nil
        directory = ""
        layoutFields()
        reload.isHidden = server == nil
        serverSummary.isHidden = server == nil
        if let server {
            device.toolTip = server.host
            inspectServer()
        } else {
            device.toolTip = nil
            spinner.stopAnimation(nil)
            localAgents(host)
            agents.isEnabled = true
            browse.isEnabled = true
            folderButton.isEnabled = true
            refreshForm()
        }
    }

    @objc private func inspectServer() {
        guard !busy, let server else { return }
        if remote?.host == server.host && !kinds.isEmpty { serverAgent = selected }
        let preferred = serverAgent ?? macAgent
        inspection?.cancel()
        inspectionError = nil
        remote = nil
        kinds = []
        agents.removeAllItems()
        spinner.startAnimation(nil)
        inspection = Task { [weak self] in
            let result: Result<(RemoteTarget, String, Bool), Error>
            if isFlowPreview {
                let fixture = RemoteTarget(host:server.host, architecture:"x86_64", agents:[.codex,.pi,.zsh])
                result = self?.previewOffline == true ? .failure(SSHIssue()) : .success((fixture,"/home/studio",true))
            } else {
                result = await Task.detached(priority:.userInitiated) {
                    Result { try server.inspectProject() }
                }.value
            }
            guard let self, !Task.isCancelled, self.server == server, sheetParent != nil else { return }
            inspection = nil
            spinner.stopAnimation(nil)
            do {
                let (target,home,canCreate) = try result.get()
                remote = target
                canPublishOnServer = canCreate
                if directory.isEmpty { directory = home }
                kinds = AgentKind.allCases.filter(target.agents.contains)
                for kind in kinds {
                    agents.addItem(withTitle:kind == .zsh ? L("Оболочка сервера","Server Shell") : kind.title)
                    agents.lastItem?.image = glyph(kind.symbol, size:13)
                }
                agents.selectItem(at:kinds.firstIndex(of:preferred) ?? 0)
            } catch { inspectionError = error.localizedDescription }
            refreshForm()
        }
        refreshForm()
    }

    var previewOffline = false

    private func refreshServer(_ server: ServerDestination) {
        let ready = remote?.host == server.host
        serverGitHub.isEnabled = ready && (canPublishOnServer || serverGitHub.state == .on)
        reload.isEnabled = inspection == nil
        folderButton.isEnabled = ready
        agents.isEnabled = ready
        browse.isEnabled = ready
        folderButton.title = ready ? directory : "—"
        folderButton.setAccessibilityLabel(L("Папка на сервере","Server folder"))
        let names = kinds.filter { $0 != .zsh }.map(\.title)
        serverSummary.stringValue = !ready ? (inspectionError == nil ? L("Проверяю SSH и агентов…","Checking SSH and agents…") :
            L("Сервер недоступен","Server unavailable")) :
            (names.isEmpty ? L("Доступна только оболочка","Only the server shell is available")
             : L("Установлены", "Installed") + " · " + names.joined(separator:" · "))
        serverSummary.toolTip = serverSummary.stringValue
        let name = nameField.stringValue
        let path = ServerDestination.destination(parent:directory, name:name)
        folderButton.toolTip = ready ? (path ?? directory) : nil
        let cloneMode = sourceMode == .clone
        let repositoryChoice = cloneMode ? ProjectCreation.repository(from: repositoryField.stringValue) : nil
        let publish = !cloneMode && serverGitHub.state == .on
        let slug = publish ? ProjectCreation.slug(for:name) : ""
        var issue = inspectionError
        if ready && !name.isEmpty {
            if path == nil { issue = L("Проверь название папки", "Check the folder name") }
            else if let path, let previous = folderIssues[server.host]?[path] { issue = previous }
            else if publish, unconfirmedRepositories[server.host]?.contains(slug.lowercased()) == true {
                issue = ServerDestination.ProjectIssue(code:"github_unconfirmed").localizedDescription
            }
            else if publish && !canPublishOnServer { issue = ServerDestination.ProjectIssue(code:"gh").localizedDescription }
            else if publish && !ProjectCreation.validSlug(slug) {
                issue = L("Выбери другое имя для GitHub", "Choose a different name for GitHub")
            }
        }
        if cloneMode, issue == nil {
            let raw = repositoryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty, repositoryChoice == nil {
                issue = L("Проверь адрес GitHub: owner/repo или ссылка", "Check the GitHub address: owner/repo or a link")
            }
        }
        repository.textColor = issue == nil ? (usesPrismSettings ? SettingsInk.secondary : .secondaryLabelColor) : .systemOrange
        if cloneMode {
            repository.stringValue = issue ?? (repositoryChoice.map {
                L("GitHub · \($0.slug)", "GitHub · \($0.slug)")
            } ?? L("owner/repo или https://github.com/owner/repo", "owner/repo or https://github.com/owner/repo"))
        } else if !ready {
            repository.stringValue = issue ?? server.host
        } else if publish {
            repository.stringValue = issue ?? (slug.isEmpty
                ? L("Используется аккаунт GitHub на сервере", "Uses the server’s GitHub account")
                : L("\(slug) · аккаунт GitHub на сервере", "\(slug) · server’s GitHub account"))
        } else {
            repository.stringValue = issue ?? (canPublishOnServer
                ? L("Только папка. Для команд с ветками нужен Git.", "Folder only. Teams with branches need Git.")
                : L("Только папка. Для GitHub нужны Git и gh на сервере.", "Folder only. Install Git and gh on the server to publish."))
        }
        let destination = ready ? (path ?? directory) : server.host
        repository.toolTip = repository.stringValue + "\n" + destination
        repository.setAccessibilityLabel(repository.stringValue + " · " + destination)
        hint.stringValue = !ready ? "" : selected == .zsh ? L("Оболочка пользователя по SSH", "Your login shell over SSH") : selected.detail
        hint.setAccessibilityLabel(hint.stringValue)
        submit.isEnabled = ready && issue == nil && path != nil && kinds.contains(selected) && (!cloneMode || repositoryChoice != nil)
    }

    private func browseServer(parent: Bool) {
        guard !busy, !isFlowPreview, let host, let server, let remote, attachedSheet == nil else { return }
        let picker = ServerSheet(host:host)
        beginSheet(picker) { [weak self, picker] result in
            picker.stopWork()
            guard let self, result == .OK, sheetParent != nil, self.server == server else { return }
            if parent, let path = picker.selectedParent {
                directory = path
                refreshForm()
            } else if !parent, let (target,path) = picker.selection {
                sheetParent?.endSheet(self)
                host.openLinuxProject(target,dir:path,firstAgent:target.agents.contains(selected) ? selected : nil)
            }
        }
        picker.pickFolder(on:server,target:remote,path:directory,parent:parent)
    }

    private func create(on server: ServerDestination, agent: AgentKind) {
        let parent = directory, name = nameField.stringValue
        let clone = sourceMode == .clone ? ProjectCreation.repository(from: repositoryField.stringValue) : nil
        let privateSlug = sourceMode == .new && serverGitHub.state == .on ? ProjectCreation.slug(for:name) : nil
        guard privateSlug == nil || canPublishOnServer, let host, let remote, let path = ServerDestination.destination(parent:parent,name:name),
              sourceMode == .new || clone != nil else { return }
        busy = true
        let controls: [NSControl] = [device,source,nameField,repositoryField,folderButton,serverGitHub,agents,submit,dismiss,browse,reload]
        controls.forEach { $0.isEnabled = false }
        spinner.startAnimation(nil)
        hint.stringValue = clone.map {
            L("Клонирую \($0.slug) на сервере…","Cloning \($0.slug) on the server…")
        } ?? (privateSlug == nil
            ? L("Создаю папку на сервере…","Creating folder on server…")
            : L("Создаю приватный репозиторий…", "Creating a private repository…"))
        Task { @MainActor in
            defer { busy = false; spinner.stopAnimation(nil) }
            do {
                let (target,folder) = try await Task.detached(priority:.userInitiated) {
                    try server.create(target:remote,parent:parent,name:name,agent:agent,
                                      repository:clone?.slug,privateSlug:privateSlug)
                }.value
                guard sheetParent != nil else { return }
                sheetParent?.endSheet(self)
                host.openLinuxProject(target,dir:folder,firstAgent:agent)
            } catch {
                busy = false
                controls.forEach { $0.isEnabled = true }
                repositoryField.isEnabled = sourceMode == .clone
                showCreationError(error, server:server, path:path, privateSlug:privateSlug)
            }
        }
    }

    private func showCreationError(_ error: Error, server: ServerDestination, path: String, privateSlug: String?) {
        if let issue = error as? ServerDestination.ProjectIssue {
            if let created = issue.repository {
                // A successful POST must never be repeated after a failed checkout.
                serverGitHub.state = .off
                sourceMode = .clone
                source.selectedSegment = sourceMode.rawValue
                repositoryField.stringValue = created
                nameEdited = true
                layoutFields()
            } else if issue.checkFolder {
                folderIssues[server.host,default:[:]][path] = issue.localizedDescription
                if issue.code == "github_unconfirmed", let privateSlug {
                    unconfirmedRepositories[server.host,default:[]].insert(privateSlug.lowercased())
                }
            }
        }
        refreshForm()
        repository.textColor = .systemOrange
        repository.stringValue = error.localizedDescription
        repository.toolTip = repository.stringValue
        repository.setAccessibilityLabel(repository.stringValue)
    }

    func previewCreationError(confirmed: Bool) {
        guard isFlowPreview, let server,
              let path = ServerDestination.destination(parent:directory,name:nameField.stringValue) else { return }
        let issue = confirmed ? ServerDestination.ProjectIssue(code:"github_created", repository:"studio/Orbit")
                              : ServerDestination.ProjectIssue(code:"github_unconfirmed")
        showCreationError(issue, server:server, path:path, privateSlug:ProjectCreation.slug(for:nameField.stringValue))
    }

    @objc private func chooseParent() {
        if server != nil { browseServer(parent:true); return }
        if isFlowPreview, let host {
            parentFolder = parentFolder == host.exampleRoot ? host.exampleRoot.appendingPathComponent("Studio") : host.exampleRoot
            refreshForm()
            return
        }
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true
        chooser.canChooseFiles = false
        chooser.canCreateDirectories = true
        chooser.directoryURL = parentFolder
        chooser.prompt = L("Выбрать", "Choose")
        chooser.beginSheetModal(for: self) { [weak self] status in
            if status == .OK, let path = chooser.url {
                self?.parentFolder = path
                self?.refreshForm()
            }
        }
    }
    @objc private func openExisting() {
        if server != nil { browseServer(parent:false); return }
        sheetParent?.endSheet(self, returnCode:.continue)
    }
    @objc private func cancelSheet() { if !busy { sheetParent?.endSheet(self, returnCode: .cancel) } }

    private func setControlsEnabled(_ enabled: Bool) {
        for view: NSControl in [source, nameField, repositoryField, folderButton, github, agents, submit, dismiss, browse, device] {
            view.isEnabled = enabled
        }
        if enabled { repositoryField.isEnabled = sourceMode == .clone }
    }

    func setDraft(_ name: String, github useGitHub: Bool, kind: AgentKind) {
        nameField.stringValue = name
        github.state = useGitHub ? .on : .off
        agents.selectItem(at: AgentKind.allCases.firstIndex(of: kind)!)
        refreshForm()
    }

    @objc func accept() {
        guard let host, !busy, submit.isEnabled else { return }
        if isFlowPreview { sheetParent?.endSheet(self,returnCode:.OK); return }
        let kind = selected
        if let existing {
            sheetParent?.endSheet(self)
            host.include(existing, kind: kind)
            return
        }
        if let server { create(on:server, agent:kind); return }
        let parent = parentFolder, name = nameField.stringValue
        if sourceMode == .clone {
            guard let clone = ProjectCreation.repository(from: repositoryField.stringValue) else { return }
            let job = ProjectCreation(runtime: host.runtime)
            busy = true
            setControlsEnabled(false)
            spinner.startAnimation(nil)
            hint.stringValue = L("Клонирую \(clone.slug)…", "Cloning \(clone.slug)…")
            Task { @MainActor in
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try job.clone(parent: parent, name: name, repository: clone.slug)
                    }.value
                    self.busy = false
                    self.spinner.stopAnimation(nil)
                    self.sheetParent?.endSheet(self)
                    host.rememberParent(parent)
                    host.include(result.folder, kind: kind, repo: result.repo)
                } catch {
                    self.busy = false
                    self.spinner.stopAnimation(nil)
                    self.setControlsEnabled(true)
                    self.refreshForm()
                    self.repository.textColor = .systemOrange
                    self.repository.stringValue = error.localizedDescription
                    self.repository.toolTip = error.localizedDescription
                    self.repository.setAccessibilityLabel(error.localizedDescription)
                }
            }
            return
        }
        // Honor the local-only message even if gh appears while the sheet is open.
        let publish = github.state == .on && canPublish
        let slug = ProjectCreation.slug(for: name.trimmingCharacters(in: .whitespacesAndNewlines))
        let deferred: ProjectRepo? = github.state == .on && !canPublish && ProjectCreation.validSlug(slug)
            ? .pending(slug) : nil
        let job = ProjectCreation(runtime: host.runtime)
        busy = true
        setControlsEnabled(false)
        spinner.startAnimation(nil)
        hint.stringValue = publish ? L("Создаю приватный репозиторий и получаю основную ветку…", "Creating private repository and fetching its default branch…") : L("Создаю папку и локальный Git…", "Creating folder and local Git…")
        Task { @MainActor in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try job.create(parent: parent, name: name, github: publish)
                }.value
                self.busy = false
                self.sheetParent?.endSheet(self)
                host.rememberParent(parent)
                host.include(result.folder, kind: kind, repo: result.repo ?? deferred)
                if let issue = result.issue {
                    host.info(L("Папка открыта локально. \(issue)", "Folder opened locally. \(issue)"))
                }
            } catch {
                self.busy = false
                self.spinner.stopAnimation(nil)
                self.setControlsEnabled(true)
                self.refreshForm()
                self.repository.textColor = .systemOrange
                self.repository.stringValue = error.localizedDescription
                self.repository.toolTip = error.localizedDescription
                self.repository.setAccessibilityLabel(error.localizedDescription)
            }
        }
    }
}
