import AppKit

struct QuickResult {
    enum Target: Equatable {
        case project(UUID), session(UUID), worker(UUID,String)
        case toolbar(String), settingsPage(SettingsSection), review, newAgent, newTerminal
#if PRISM_OPTICS
        case optical(Int)
#endif
        case namedDesk(UUID), desk, overview, settings, newProject, openFolder, team, sidebar

        var isAction: Bool {
            switch self {
            case .desk, .overview, .namedDesk, .project, .session, .worker: return false
            default: return true
            }
        }
    }
    let target: Target
    let title: String
    let detail: String
    let symbol: String
    // Bridge labels once per entry so each keystroke can reuse them within this palette.
    private let searchTitle: NSString
    private let keywords: NSString

    init(_ target: Target, _ title: String, _ detail: String, _ symbol: String, extra: String = "") {
        self.target = target
        self.title = title
        self.detail = detail
        self.symbol = symbol
        searchTitle = title as NSString
        keywords = [title,detail,extra].joined(separator:" ") as NSString
    }

    // Search cached labels only. Opening the palette never starts a terminal,
    // reads its output, or connects to a remote machine.
    static func matches(_ query: String, in entries: [QuickResult]) -> [QuickResult] {
        var text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let actionsOnly = text.first == ">"
        if actionsOnly { text = text.dropFirst().trimmingCharacters(in:.whitespacesAndNewlines) }
        guard !text.isEmpty else { return actionsOnly ? entries.filter { $0.target.isAction } : entries }
        let words = text.split(whereSeparator:\.isWhitespace).map(String.init)
        var buckets = Array(repeating:[QuickResult](),count:4)
        for item in entries where (!actionsOnly || item.target.isAction) && words.allSatisfy({ item.keywords.localizedStandardContains($0) }) {
            let rank: Int
            if item.searchTitle.localizedCaseInsensitiveCompare(text) == .orderedSame { rank = 0 }
            else {
                switch item.searchTitle.localizedStandardRange(of:text).location {
                case 0: rank = 1
                case NSNotFound: rank = 3
                default: rank = 2
                }
            }
            buckets[rank].append(item)
        }
        return buckets.flatMap { $0 }
    }
}

// Settings search is label-based. It never reads the user's installed
// tools, connects to a server or opens an account just to build the list.
extension SettingsSection {
    var paletteEntry: QuickResult {
        let words: String
        switch self {
        case .general: words = "language update startup notifications язык запуск уведомления обновления"
        case .appearance: words = "personalization appearance theme colors fonts panes motion тема шрифт оформление цвета анимации панели"
        case .terminal: words = "terminal cursor shell scrollback terminal font терминал курсор прокрутка"
        case .agents: words = "agents install agent login sign in setup permissions access cli codex claude agentastic pi opencode devin cursor daimon установить установка агента агенты вход доступ разрешения"
        case .browser: words = "browser links localhost external links open in Mac браузер ссылки ссылки из терминала"
        case .keys: words = "keyboard shortcuts hotkeys gestures bindings сочетания клавиш жесты горячие клавиши"
        case .extensions: words = "skills skill mcp extensions install skill добавить навык установить навык навыки скилы скиллы расширения"
        case .servers: words = "servers ssh host linux connect server ai серверы сервер подключить"
        case .remote: words = "remote mobile phone iphone pairing qr удаленный доступ телефон подключить"
        case .statistics: words = "usage statistics tokens cost limits квота лимиты токены расход статистика"
        }
        return QuickResult(.settingsPage(self), title, L("Настройки", "Settings"), icon,
                           extra: "settings preferences настройки " + words)
    }
}

extension Host {
    func quickResults() -> [QuickResult] {
        var entries = [QuickResult(.desk,workspace.desk.displayName,"⌘2","rectangle.3.group"),
                       QuickResult(.overview,L("Обзор", "Overview"),"⌘1","square.grid.2x2")]
        for desk in workspace.savedDesks ?? [] {
            entries.append(QuickResult(.namedDesk(desk.id),desk.displayName,L("Рабочий стол", "Desk"),"rectangle.3.group",extra:L("стол", "desk")))
        }
        var sessions = [QuickResult]()
        for p in navigationProjects {
            let path = p.remote == nil ? (p.path as NSString).abbreviatingWithTildeInPath : p.path
            entries.append(QuickResult(.project(p.id),p.title,isOpticsLab ? L("Проект", "Project") : path,
                                       p.pinnedAt == nil ? icon(p) : "pin.fill",extra:L("проект", "project")))
            for session in p.sessions {
                let lead = p.leaderID == session.id
                let label = session.kind.title
                let detail = (session.displayName == label ? "" : label + " · ") + p.title
                sessions.append(QuickResult(.session(session.id),session.displayName,detail,
                    lead ? "crown.fill" : session.kind.symbol,
                    extra:session.title + " " + L("терминал \(session.kind.rawValue) ", "terminal \(session.kind.rawValue) ") + (lead ? L("оркестратор", "orchestrator") : "")))
            }
            for job in feeds[p.id]?.jobs ?? [] where job.workerID != nil {
                sessions.append(QuickResult(.worker(p.id,job.id),job.title ?? job.profile.title,
                    job.profileTitle + " · " + p.title,job.profile.symbol,extra:L("терминал исполнитель воркер", "terminal worker")))
            }
        }
        entries += sessions

        var commands = [QuickResult]()
        if !examples, let p = teamProject {
            commands.append(QuickResult(.team,L("Команда", "Team"),p.title,"person.3",
                extra:"team workers roster swarm orchestrator команда оркестратор воркеры исполнители рой"))
        }
        if usesPrismSettings {
            for tool in root.extraTools where tool.isEnabled {
                let symbol = tool.symbolName
                guard !["person.3","person.3.fill","slider.horizontal.3"].contains(symbol),
                      let help = tool.toolTip else { continue }
                let title: String, detail: String, extra: String
                switch symbol {
                case "project.graph":
                    title = L("Граф проекта","Project Graph")
                    detail = "⌥⌘G"
                    extra = "tasks dependencies graph plan agents граф задачи план зависимости"
                case "artboard":
                    title = L("Холст","Canvas")
                    detail = "⌥⌘C"
                    extra = "canvas design artboard холст дизайн"
                case "safari":
                    title = L("Браузер","Browser")
                    detail = "⌥⌘B"
                    extra = "browser localhost preview браузер предпросмотр"
                default:
                    title = help
                    detail = L("Рабочая область","Workspace")
                    extra = ""
                }
                commands.append(QuickResult(.toolbar(symbol),title,detail,symbol,extra:help + " " + extra))
            }
            if root.strip.canReview {
                commands.append(QuickResult(.review,L("Изменения Git","Review changes"),"Git Diff","prism.git",
                    extra:"git diff changes review commit branch push pull request изменения коммит ветка"))
            }
        }
        if let project = commandProject, location != .overview, project.station == nil, !examples, window?.canvas?.onDesk != true {
            commands.append(QuickResult(.newAgent,L("Новый агент…","New Agent…"),"⇧⌘T","plus",
                extra:"new agent add agent создать добавить агента"))
            commands.append(QuickResult(.newTerminal,L("Новый терминал","New Terminal"),"⌘T","terminal",
                extra:"shell zsh new terminal терминал оболочка"))
        }
        commands += [
            QuickResult(.newProject,L("Новый проект", "New Project"),"⌘N","plus",extra:"new project clone github repo server создать клонировать репозиторий сервер"),
            QuickResult(.openFolder,L("Открыть папку", "Open Folder"),"⌘O","folder",extra:"open folder открыть папку"),
            QuickResult(.settings,L("Настройки", "Settings"),"⌘,","gearshape",extra:"settings preferences настройки"),
            QuickResult(.sidebar,workspace.sidebar ? L("Скрыть боковую панель", "Hide Sidebar") : L("Показать боковую панель", "Show Sidebar"),"⌘B","sidebar.left")
        ]
        commands += SettingsSection.allCases.map(\.paletteEntry)
        // Keep navigation destinations near the top while ensuring workspace
        // controls remain reachable with many dozens of projects.
        entries.insert(contentsOf: commands.prefix(6), at: 2)
        entries += commands.dropFirst(6)
        return entries
    }

    func openSearch() {
        guard isPrism, window.attachedSheet == nil else { return }
        if let quickOpen { quickOpen.close(); return }
        guard window.isKeyWindow else { return }
        window.endCommand()
        let panel = QuickOpenPanel(host:self)
        quickOpen = panel
        panel.present()
    }

    func navigate(to target: QuickResult.Target) {
        switch target {
#if PRISM_OPTICS
        case .optical: return // Handled by the current experimental menu.
#endif
        case .project(let id):
            root.sidebar.reveal(id)
            show(.project(id))
        case .session(let id):
            guard let project = workspace.owner(id) else { return }
            let here = location == .personal && workspace.pins.contains(id)
            if here { root.sidebar.reveal(project.id,session:id) }
            show(here ? .personal : .project(project.id), focus:id)
        case .worker(let project,let key):
            guard let feed = feeds[project], feed.jobs.contains(where:{ $0.id == key && $0.workerID != nil }) else { return }
            if let lab = window.canvas,lab.onDesk,let id = feed.jobs.first(where:{$0.id == key})?.workerID,lab.space.owner(id) != nil {
                lab.focus(id); lab.reveal(id); return
            }
            if !workerProjects.contains(project) || window.canvas?.onDesk == true { show(.project(project)) }
            root.workers.prefer(key)
            feed.setHidden(false,job:key)
            root.layoutSubtreeIfNeeded()
            if let pane = root.workers.terminal(key) { _ = window.makeFirstResponder(pane.term) }
        case .namedDesk(let id): if workspace.switchDesk(id) {show(.personal)}
        case .desk: show(.personal)
        case .overview: show(.overview)
        case .settings: preferences()
        case .settingsPage(let section): preferences(section:section)
        case .newAgent: chooseAgent()
        case .newTerminal: newTerminal()
        case .sidebar: toggleSidebar()
        case .review: root.strip.openReview()
        case .toolbar(let name):
            if let tool = root.extraTools.first(where:{$0.symbolName == name && $0.isEnabled}) {
                // Menus need an on-screen anchor even if their toolbar icon
                // has moved into More in a narrow window.
                let menu: NSMenu? = switch name {
                case "rectangle.stack.person.crop": workerMenu()
                case "eye.slash": hiddenMenu()
                case "pin": window.canvas?.pinMenu()
                default: nil
                }
                if let menu {
                    menu.popUp(positioning:nil, at:NSPoint(x:max(0,root.bounds.width-menu.size.width-16),y:46), in:root)
                } else { tool.invoke() }
            }
        case .newProject: newProject()
        case .openFolder: openFolder()
        case .team:
            openCurrentTeam()
        }
    }
}

private final class ResultRow: NSTableRowView {
    override func drawSelection(in dirtyRect:NSRect) {
        NSColor(white:0.135,alpha:1).setFill()
        NSBezierPath(roundedRect:bounds.insetBy(dx:0,dy:1),xRadius:6,yRadius:6).fill()
    }
}

final class QuickOpenPanel: NSPanel, NSTextFieldDelegate, NSTableViewDelegate, NSTableViewDataSource {
    private weak var host:Host?
    private let entries: [QuickResult]
#if PRISM_OPTICS
    private(set) var optics: OpticalControls?
#endif
    private let surface = Surface(15)
    private let input = NSTextField()
    private let escapeLabel = caption("esc",12,.regular,.secondaryLabelColor)
    private let separator = Surface()
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let empty = caption(L("Ничего не найдено", "No results"),13,.regular,.secondaryLabelColor)
    private(set) var results = [QuickResult]()
    override var canBecomeKey: Bool { true }

    init(host: Host) {
        self.host = host
        entries = host.quickResults()
        super.init(contentRect:.zero,styleMask:[.borderless],backing:.buffered,defer:false)
        title = L("Поиск и команды", "Search and Commands")
        appearance = host.window.appearance
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        contentView = surface
        surface.layer?.backgroundColor = NSColor(white:0.044,alpha:1).cgColor
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor(white:0.20,alpha:1).cgColor
        let icon = NSImageView()
        icon.image = glyph("magnifyingglass",size:16,weight:.medium)
        icon.contentTintColor = host.paint.secondary
        icon.frame = CGRect(x:17,y:17,width:20,height:20)
        input.placeholderString = L("Найти проект, терминал или > команду", "Search projects, terminals or > commands")
        input.setAccessibilityLabel(title)
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = Prism.font(15,.regular)
        input.textColor = host.paint.text
        input.usesSingleLineMode = true
        input.delegate = self
        input.frame = CGRect(x:47,y:17,width:470,height:23)
        let escape = escapeLabel
        escape.textColor = host.paint.secondary
        escape.frame = CGRect(x:532,y:19,width:33,height:18)
        let rule = separator
        rule.frame = CGRect(x:14,y:53,width:548,height:1)
        rule.layer?.backgroundColor = host.paint.line.cgColor
        let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("entry"))
        column.width = 558
        table.addTableColumn(column)
        table.setAccessibilityLabel(L("Результаты поиска", "Search results"))
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 39
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.refusesFirstResponder = true
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(choose)
        table.setAccessibilityLabel(L("Результаты поиска", "Search results"))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table
        empty.alignment = .center
        empty.frame = CGRect(x:10,y:83,width:556,height:20)
        surface.add(icon,input,escape,rule,scroll,empty)
#if PRISM_OPTICS
        if isOpticsLab {
            optics = OpticalControls(self,host:host,base:surface,entries:entries)
            input.placeholderAttributedString = NSAttributedString(string:L("Проект, терминал или действие", "Project, terminal or action"),attributes:[.foregroundColor:PrismChrome.muted])
        }
#endif
        initialFirstResponder = input
    }

    func present() {
        guard let host else { return }
        filter("")
        host.window.addChildWindow(self,ordered:.above)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(input)
        PrismMotion.appear(contentView)
        (input.currentEditor() as? NSTextView)?.insertionPointColor = .white
#if PRISM_OPTICS
        optics?.update()
#endif
    }

    override func resignKey() {
        super.resignKey()
        // A click outside the panel must go to the clicked view.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.isKeyWindow else { return }
            self.close()
        }
    }
    override func close() {
#if PRISM_OPTICS
        optics?.stop()
#endif
        let restore = isKeyWindow
        parent?.removeChildWindow(self)
        host?.quickOpen = nil
        super.close()
        if restore, let host, host.window.isVisible, NSApp.isActive { host.window.makeKey() }
    }
    override func cancelOperation(_ sender:Any?) { close() }
    static func isShortcut(_ event:NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.shift,.control,.option,.command]) == [.command] else { return false }
        // macOS can report the Cyrillic character at the physical K key.
        let key = event.charactersIgnoringModifiers?.lowercased()
        return key == "k" || (event.keyCode == 40 && key == "л")
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
#if PRISM_OPTICS
        if optics?.handle(event) == true { return true }
#endif
        if Self.isShortcut(event) { close(); return true }
        return super.performKeyEquivalent(with:event)
    }
    func controlTextDidChange(_ obj:Notification) { filter(input.stringValue) }
    func filter(_ query:String) {
        guard let host else { return }
#if PRISM_OPTICS
        results = QuickResult.matches(query,in:optics?.items ?? entries)
#else
        results = QuickResult.matches(query,in:entries)
#endif
        empty.isHidden = !results.isEmpty
        scroll.isHidden = results.isEmpty
        let height = CGFloat(max(2,min(8,results.count))) * table.rowHeight
        let frame = host.window.frame
        let top = frame.maxY - min(126,floor(frame.height*0.14))
        let size = CGSize(width:576,height:height+72)
        var target=CGRect(x:floor(frame.midX-size.width/2),y:top-size.height,width:size.width,height:size.height)
#if PRISM_OPTICS
        if let optics {
            target=optics.position(target)
            input.frame.size.width = target.width-106
            input.placeholderString = optics.placeholder
            escapeLabel.frame.origin.x = target.width-50
            separator.frame.size.width = target.width-28
            empty.frame.size.width = target.width-20
        }
#endif
        setFrame(target,display:true)
#if PRISM_OPTICS
        optics?.update()
#endif
        scroll.frame = CGRect(x:9,y:62,width:target.width-18,height:height)
        table.frame.size.width = scroll.contentSize.width
        table.reloadData()
        scroll.contentView.scroll(to:.zero)
        if !results.isEmpty { select(0) }
    }
#if PRISM_OPTICS
    func resetOpticalInput() {
        input.stringValue = ""
        if let field = input.currentEditor() { field.string="" }
        filter("")
        makeFirstResponder(input)
    }
#endif
    private func select(_ i: Int) {
        guard results.indices.contains(i) else { return }
        table.selectRowIndexes(IndexSet(integer:i),byExtendingSelection:false)
        table.scrollRowToVisible(i)
    }
    @objc private func choose() {
        guard results.indices.contains(table.selectedRow) else { return }
        let item = results[table.selectedRow]
#if PRISM_OPTICS
        if case .optical(let index) = item.target { optics?.invoke(index);return }
#endif
        let owner = host
        close()
        owner?.navigate(to:item.target)
    }
    func control(_ control:NSControl, textView:NSTextView, doCommandBy selector:Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow+1)
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow-1)
        case #selector(NSResponder.insertNewline(_:)): choose()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }
    func numberOfRows(in tableView:NSTableView) -> Int { results.count }
    func tableView(_ tableView:NSTableView, rowViewForRow row:Int) -> NSTableRowView? { ResultRow() }
    func tableView(_ tableView:NSTableView, viewFor tableColumn:NSTableColumn?, row:Int) -> NSView? {
        guard let host, results.indices.contains(row) else { return nil }
        let entry = results[row]
        let view = NSTableCellView()
        let icon = NSImageView()
        icon.image = glyph(entry.symbol,size:13,weight:.medium)
#if PRISM_OPTICS
        if let image = optics?.mark(for:entry.target) {icon.image=image}
#endif
        icon.contentTintColor = host.paint.secondary
        icon.frame = CGRect(x:9,y:9,width:21,height:20)
        let name = caption(entry.title,13,.medium,host.paint.text)
        let detail = caption(entry.detail,11.5,.regular,host.paint.secondary)
        let right = isOpticsLab ? tableView.bounds.width-14 : 544
        let width = min(242,ceil(detail.intrinsicContentSize.width)+4)
        name.frame = CGRect(x:38,y:11,width:max(30,right-51-width),height:19)
        detail.alignment = .right
        detail.lineBreakMode = .byTruncatingMiddle
        detail.frame = CGRect(x:right-width,y:12,width:width,height:18)
        view.addSubview(icon)
        view.addSubview(name)
        view.addSubview(detail)
        view.toolTip = entry.title + "   " + entry.detail
        view.setAccessibilityLabel(entry.title + " " + entry.detail)
        return view
    }
}
