import AppKit

final class GraphLeadContainer:Surface {}

/// A bounded project view. Never duplicates a PTY or opens a new conversation.
final class ProjectGraph:Surface, NSSearchFieldDelegate {
    enum Page:Int {case architecture, tasks, agents}
    private weak var host:Host?
    let project:Project
    private var pane:SessionView?
    private var paneWasHidden = false
    private weak var previousFocus:NSResponder?
    private var showLead = true
    private var forceLead = false
    private let leadContainer = GraphLeadContainer()
    private let leadLabel = caption("",13,.semibold,PrismChrome.text)
    private let leftEdge = Surface()
    private let line = Surface()
    private let header = Surface()
    private let trail = caption("",12.5,.medium,PrismChrome.primary)
    private let count = caption("",11.5,.regular,PrismChrome.secondary)
    private let message = caption("",13,.regular,PrismChrome.secondary)
    private let tip = caption("",11.5,.regular,PrismChrome.muted)
    private let segment = NSSegmentedControl(labels:[L("Структура","Architecture"),L("Задачи","Tasks"),L("Агенты","Agents")],
        trackingMode:.selectOne,target:nil,action:nil)
    private let search = NSSearchField()
    private let scroller = NSScrollView()
    let diagram = GraphDiagram()
    private let inspector = GraphInspector()
    private let follow = NSButton(checkboxWithTitle:L("Следить","Follow"),target:nil,action:nil)
    private lazy var sidebar = Tool("sidebar.left",L("Терминал оркестратора","Orchestrator terminal"),PrismChrome.primary) { [weak self] in self?.toggleLead() }
    private lazy var back = Tool("chevron.left",L("Назад   Esc","Back   Esc"),PrismChrome.primary) { [weak self] in self?.goBack() }
    private lazy var refresh = Tool("arrow.clockwise",L("Обновить","Refresh"),PrismChrome.primary) { [weak self] in self?.refreshAll() }
    private lazy var close = Tool("xmark",L("К терминалам   ⌥⌘G","Back to terminals   ⌥⌘G"),PrismChrome.primary) { [weak self] in self?.exit() }
    private lazy var prev = Tool("chevron.left",L("Предыдущие","Previous"),PrismChrome.primary) { [weak self] in self?.move(-1) }
    private lazy var next = Tool("chevron.right",L("Следующие","Next"),PrismChrome.primary) { [weak self] in self?.move(1) }
    private(set) var map:GraphMap?
    private var scan:Task<GraphMap?,Never>?
    private var reading:Task<Void,Never>?
    private var polling:Task<Void,Never>?
    private var alive = true
    private var scanFailed = false
    private var activity = GraphActivity()
    private var page = Page.architecture
    private var trailIDs = [String]()
    private var path:String {trailIDs.last ?? ""}
    private var query:String {search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var selected = [String]()
    private var following:String?
    private var offset = 0, total = 0
    private let batch = 10
    private let reader = GraphActivity.Reader()
    private var showingLead = false
    private var items:[GraphActivity.Item] { page == .tasks ? activity.tasks : activity.agents }
    private var local:Bool { project.remote == nil && project.station == nil }

    init(host:Host,project:Project,initial:GraphMap? = nil) {
        self.host = host
        self.project = project
        self.map = initial
        previousFocus = host.window.firstResponder
        super.init()
        layer?.backgroundColor = NSColor.black.cgColor
        line.layer?.backgroundColor = PrismChrome.line.cgColor
        leftEdge.layer?.backgroundColor = PrismChrome.line.cgColor
        leadContainer.add(leadLabel,leftEdge)
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = diagram
        segment.target = self; segment.action = #selector(tabChanged)
        segment.segmentStyle = .rounded
        segment.selectedSegment = 0
        segment.segmentDistribution = .fillProportionally
        search.placeholderString = L("Файл или символ","File or symbol")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        message.alignment = .center
        message.maximumNumberOfLines = 3
        message.lineBreakMode = .byWordWrapping
        count.alignment = .right
        follow.target = self; follow.action = #selector(setFollow)
        follow.font = Prism.font(12,.medium)
        follow.toolTip = L("Следить по локальным событиям без запросов к модели","Follow observed events without model requests")
        for b in [sidebar,back,refresh,close,prev,next] {b.styleToolbar()}
        header.add(sidebar,segment,search,refresh,close,back,trail,count,prev,next,line,follow)
        add(leadContainer,scroller,header,tip,message,inspector)
        inspector.isHidden = true
        inspector.dismiss = { [weak self] in self?.clearChoice() }
        diagram.pick = { [weak self] in self?.choose($0,extend:$1,drill:$2) }
        diagram.clearSelection = { [weak self] in self?.clearChoice() }
        update()
    }
    required init?(coder:NSCoder) {fatalError()}
    override var acceptsFirstResponder:Bool {true}
    override var mouseDownCanMoveWindow:Bool {false}
    override func mouseDown(with event:NSEvent) { window?.makeFirstResponder(self) }

    func mount() {
        guard let host else {return}
        if let lead = project.leaderID, let view = host.windows[lead], view.kind.canLead,
           view.superview === host.root.stage || host.window.canvas.map({view.isDescendant(of:$0)}) == true,
           view.started || (host.testing && isFlowPreview) {
            paneWasHidden = view.isHidden
            pane = view
            leadLabel.stringValue = L("Оркестратор","Orchestrator") + "   /   " + view.kind.title
            leadContainer.addSubview(view)
            view.isHidden = false
        }
        sidebar.isEnabled = pane != nil
        sidebar.toolTip = pane == nil ? L("Открой беседу оркестратора в проекте","Open the orchestrator conversation in the project") : sidebar.toolTip
        window?.makeFirstResponder(self)
        refreshAll()
        needsLayout = true
    }

    func unmount(restoreFocus:Bool) {
        alive = false
        scan?.cancel(); reading?.cancel(); polling?.cancel(); inspector.stop()
        guard let host else {return}
        if let view = pane, view.superview === leadContainer {
            view.removeFromSuperview()
            if host.windows[view.id] === view {
                host.root.stage.addSubview(view)
                view.isHidden = paneWasHidden
            }
        }
        pane = nil
        removeFromSuperview()
        host.root.stage.needsLayout = true
        if let desk = host.window.canvas, desk.onDesk {desk.displaySpace()}
        if restoreFocus {
            host.root.layoutSubtreeIfNeeded()
            if let v = previousFocus as? NSView, v.window === host.window, !v.isHiddenOrHasHiddenAncestor,
               host.window.makeFirstResponder(v) {return}
            _ = host.window.makeFirstResponder(host.current.focus.flatMap {host.windows[$0]?.term})
        }
    }
    private func exit() { host?.root.closeGraph() }

    func refreshAll() {
        if local && scan == nil {
            scanFailed = false
            let root = project.url
            let prior = map?.index
            let task = Task.detached(priority:.utility) { () -> GraphMap? in
                guard let index = try? GraphIndex.scan(root:root,previous:prior), !Task.isCancelled else {return nil}
                return GraphMap(root:root,index:index)
            }
            scan = task
            reading = Task { [weak self] in
                let value = await task.value
                guard let self, alive, !Task.isCancelled else {return}
                self.scan = nil
                map = value
                scanFailed = value == nil
                while !trailIDs.isEmpty && value?.contains(path) != true {trailIDs.removeLast()}
                if page == .architecture {
                    selected.removeAll {value?.contains($0) != true}
                    update()
                    inspect()
                }
            }
        }
        if !isFlowPreview { poll() }
        update()
    }

    private func poll() {
        guard let host else {return}
        polling?.cancel()
        polling = Task { [weak self, weak host] in
            while !Task.isCancelled {
                guard let host, let id = self?.project.id, let p = host.workspace.project(id),
                      self?.alive == true else {return}
                if self?.window?.isVisible == true && host.window.occlusionState.contains(.visible) {
                    guard let reader = self?.reader else {return}
                    let incoming = await GraphActivity.read(host:host,project:p,reader:reader,planVisible:self?.page == .tasks)
                    guard !Task.isCancelled, self?.alive == true else {return}
                    self?.display(incoming)
                }
                if self?.page == .architecture && self?.following == nil {return}
                try? await Task.sleep(for:.seconds(p.remote == nil ? 3 : 8))
            }
        }
    }

    func display(_ model:GraphActivity) {
        guard model != activity else {return}
        let old = items.first { $0.id == selected.first }
        activity = model
        if let target = following, !activity.agents.contains(where:{$0.id == target}) {
            following = nil
        }
        if page != .architecture {
            selected.removeAll { id in !items.contains { $0.id == id } }
            if old != items.first(where: { $0.id == selected.first }) {inspect()}
        }
        update()
        revealFollowed()
    }

    private func revealFollowed() {
        guard page == .agents, let id = following else {return}
        layoutSubtreeIfNeeded()
        diagram.reveal(id)
    }
    @objc private func setFollow() {
        following = follow.state == .on ? selected.first : nil
        update()
        revealFollowed()
    }

    private func toggleLead() {
        showLead = !showingLead
        forceLead = showLead
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(showingLead ? (pane?.term as NSResponder?) : self)
    }
    private func move(_ step:Int) {
        offset = max(0,offset+batch*step)
        update(reset:true)
    }
    func change(to next:Page) {
        page = next
        segment.selectedSegment = next.rawValue
        selected = []
        if page == .agents, let id = following { selected = [id] }
        update(reset:true)
        inspect()
        if !isFlowPreview { poll() }
        revealFollowed()
    }
    @objc private func tabChanged() {
        if let next = Page(rawValue:segment.selectedSegment) {change(to:next)}
    }
    func controlTextDidChange(_ obj:Notification) {
        offset = 0
        clearChoice()
        update(reset:true)
    }
    func goBack() {
        if !selected.isEmpty { clearChoice(); return }
        if page == .architecture {
            if !query.isEmpty { search.stringValue = "" }
            else if !trailIDs.isEmpty { trailIDs.removeLast() }
            else { exit(); return }
            offset = 0
            update(reset:true)
        } else {exit()}
    }
    func handle(_ event:NSEvent) -> Bool {
        guard event.type == .keyDown, window?.attachedSheet == nil else {return false}
        let modifiers = event.modifierFlags.intersection([.command,.shift,.option,.control])
        if event.keyCode == 3 && modifiers == [.command] && page == .architecture && local {
            window?.makeFirstResponder(search); return true
        }
        if window?.firstResponder === pane?.term {return false}
        if event.keyCode == 53 && modifiers.isEmpty {
            if search.currentEditor() != nil {
                search.stringValue = ""; offset = 0
                window?.makeFirstResponder(self); update(reset:true)
            } else { goBack() }
            return true
        }
        if event.keyCode == 36 && modifiers.isEmpty && window?.firstResponder === self,
           let id = selected.first {
            choose(id,drill:true)
            return true
        }
        return false
    }
    private func clearChoice() {
        selected = []
        diagram.selection = []
        inspect()
        update()
    }
    func choose(_ id:String,extend:Bool = false,drill:Bool = false) {
        window?.makeFirstResponder(self)
        if page == .architecture, let map, map.contains(id), drill,
           map.children[id] != nil || !map.links(id).isEmpty {
            if let previous = trailIDs.firstIndex(of:id) {trailIDs = Array(trailIDs.prefix(previous+1))}
            else {trailIDs.append(id)}
            search.stringValue = ""
            offset = 0; selected = []
            inspect(); update(reset:true)
            return
        }
        if extend && page == .architecture {
            if selected.contains(id) {selected.removeAll { $0 == id }}
            else if selected.count < 32 {selected.append(id)}
        } else {
            selected = [id]
            if page == .agents && following != nil {following = id}
        }
        update()
        inspect()
    }
    private func inspect() {
        guard let id = selected.first else {
            inspector.isHidden = true; inspector.stop()
            needsLayout = true
            return
        }
        let hidden = inspector.isHidden
        inspector.isHidden = false
        if page == .architecture, let map {
            let single = selected.count == 1
            let entry = single ? map.entries[id] : nil
            let links = single && !map.links(id).isEmpty
            let drill = single && (map.children[id] != nil || links)
            var sections = [String]()
            if let entry {
                if !entry.summary.isEmpty { sections.append(entry.summary) }
                sections.append(L("Строк · ","Lines · ") + String(entry.lines))
                if !entry.dependencies.isEmpty {
                    sections.append(L("Импортирует\n","Imports\n") + entry.dependencies.joined(separator:"\n"))
                }
                if let users = map.consumers[id] {
                    sections.append(L("Используется в\n","Used by\n") + users.joined(separator:"\n"))
                }
                if !entry.symbols.isEmpty {
                    sections.append(L("Символы\n","Symbols\n") + entry.symbols.joined(separator:"\n"))
                }
            } else if single {
                sections.append(L("Файлы внутри · ","Files within · ") + String(map.counts[id] ?? 0))
                sections.append((map.children[id] ?? []).prefix(48).map(GraphMap.name).joined(separator:"\n"))
            } else {
                sections.append(selected.joined(separator:"\n"))
            }
            let context = GraphMap.context(selected)
            let canPaste = pane?.available == true && bounds.width >= 650 && context != nil
            inspector.present(name:single ? GraphMap.name(id) : L("Выбрано · ","Selection · ")+String(selected.count),
                caption:single ? id : project.title,body:sections.joined(separator:"\n\n"),
                root:map.root,file:entry?.path,
                primary:drill ? (links ? L("Показать связи","Show connections") : L("Войти в модуль","Explore folder")) : nil,
                perform:{ [weak self] in self?.choose(id,drill:true) },
                secondary:context == nil ? nil : canPaste ? L("Вставить в запрос","Insert into prompt") : L("Скопировать пути","Copy paths"),
                other:{ [weak self] in
                    guard let self, let context else {return}
                    if canPaste { paste(context) }
                    else {NSPasteboard.general.clearContents(); NSPasteboard.general.setString(context,forType:.string)}
                })
        } else if let item = items.first(where:{$0.id == id}) {
            let terminal = item.session != nil
            inspector.present(name:item.title,caption:item.subtitle,body:item.detail,
                primary:terminal ? L("К терминалу","Open terminal") : nil,
                perform:{ [weak self] in self?.reveal(item) },
                secondary:item.url == nil ? nil : L("Открыть на GitHub","View on GitHub"),
                other:{ if let url = item.url {NSWorkspace.shared.open(url)} })
        }
        needsLayout = true
        if hidden {PrismMotion.appear(inspector)}
    }
    private func paste(_ text:String) {
        guard let host, let pane, pane.available, host.windows[pane.id] === pane,
              host.workspace.project(project.id)?.leaderID == pane.id, pane.kind.canLead else {NSSound.beep();return}
        showLead = true
        forceLead = true
        clearChoice()
        layoutSubtreeIfNeeded()
        if showingLead, window?.makeFirstResponder(pane.term) == true {
            pane.term.pasteTerminalString(text)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType:.string)
            tip.stringValue = L("Пути скопированы", "Paths copied")
        }
    }

    private func reveal(_ item:GraphActivity.Item) {
        guard let id = item.session, let host else {return}
        if host.workspace.owner(id)?.id == project.id {
            exit(); host.navigate(to:.session(id))
        } else if let report = host.feeds[project.id]?.jobs.first(where:{$0.workerID == id}) {
            exit(); host.navigate(to:.worker(project.id,report.id))
        } else { NSSound.beep() }
    }
    private func update(reset:Bool = false) {
        let structure = page == .architecture
        search.isHidden = !structure || !local
        follow.isHidden = page != .agents
        follow.isEnabled = !selected.isEmpty || following != nil
        follow.state = following == nil ? .off : .on
        back.isHidden = !structure || (path.isEmpty && query.isEmpty)
        var nodes = [GraphNode]()
        var empty = ""
        var rootName = project.title, rootCaption = ""
        tip.stringValue = ""
        trail.stringValue = project.title
        if structure {
            if !local {
                empty = L("Индекс кода доступен в локальных проектах. Задачи и агенты — в соседних вкладках.",
                          "Source indexing is local. Use Tasks and Agents for this server project.")
            } else if let map {
                let term = query
                let connections = map.entries[path] != nil
                let paths = !term.isEmpty ? map.results(term) : connections ? map.links(path) : (map.children[path] ?? [])
                total = paths.count
                offset = min(offset,max(0,(total-1)/batch*batch))
                let target = activity.agents.first { $0.id == following }
                let marked = Set(target?.paths ?? activity.agents.filter(\.active).flatMap(\.paths))
                rootName = !term.isEmpty ? L("Поиск","Search") : path.isEmpty ? project.title : GraphMap.name(path)
                rootCaption = !term.isEmpty ? "\(total)" : connections ? L("Связи · \(total)","Links · \(total)") :
                    L("Файлы · \(map.counts[path] ?? 0)","Files · \(map.counts[path] ?? 0)")
                trail.stringValue = project.title + (term.isEmpty ? path.isEmpty ? "" : "  /  " + path.replacingOccurrences(of:"/",with:"  /  ") : L("  /  Поиск","  /  Search"))
                for id in paths.dropFirst(offset).prefix(batch) {
                    let entry = map.entries[id]
                    let links = entry == nil ? [] : map.links(id)
                    let sub:String
                    if !term.isEmpty {sub = id}
                    else if connections {
                        let uses = map.entries[path]?.dependencies.contains(id) == true
                        let used = map.consumers[path]?.contains(id) == true
                        sub = uses && used ? L("Взаимный импорт","Mutual import") : uses ? L("Импорт","Import") : L("Использует файл","Imports this file")
                    } else if let entry {
                        sub = L("\(entry.lines) стр.","\(entry.lines) lines") + (links.isEmpty ? "" : L(" · связей \(links.count)"," · links \(links.count)"))
                    } else {sub = L("Файлы · \(map.counts[id] ?? 0)","Files · \(map.counts[id] ?? 0)")}
                    let hot = marked.contains(id) || (entry == nil && marked.contains { $0.hasPrefix(id+"/") })
                    nodes.append(GraphNode(id:id,name:GraphMap.name(id),subtitle:sub,kind:entry == nil ? .folder : .file,
                                           active:hot,expandable:entry == nil || !links.isEmpty,tooltip:id))
                }
                if paths.isEmpty {
                    empty = term.isEmpty ? L("В этой папке нет доступных исходников.","No supported source files in this folder.") :
                        L("Нет совпадений","No matches")
                }
                tip.stringValue = map.index.truncated ? L("Индекс неполный · достигнут лимит","Partial index · scan limit reached") :
                    L("Двойной клик — внутрь   ·   ⌘ клик — выбрать несколько","Double-click to explore   ·   ⌘ click to select more")
                if let target {
                    tip.stringValue = L("Следим за ","Following ") + target.title + " · " + (target.paths.isEmpty ?
                        L("нет данных о файлах","no reported files") : target.paths.prefix(2).joined(separator:" · "))
                }
            } else {
                empty = scanFailed ? L("Не удалось прочитать папку. Проверь доступ и обнови граф.","Could not read this folder. Check access and refresh.") :
                    L("Индексирую исходники…","Indexing source files…")
            }
        } else {
            for item in items {
                nodes.append(GraphNode(id:item.id,name:item.title,subtitle:item.subtitle,
                    kind:page == .tasks ? .task : .agent,parents:item.parents,active:item.active,blocked:item.blocked,
                    tooltip:item.title + " · " + item.subtitle, symbol:item.harness?.symbol))
            }
            empty = page == .tasks ? L("В проекте пока нет задач. Попроси оркестратора составить план.","No tasks yet. Ask your orchestrator to create a plan.") :
                L("В проекте пока нет агентов.","No agents yet.")
            if let notice = activity.notice {tip.stringValue = notice}
            else if let item = items.first(where:{$0.id == following}) {tip.stringValue = L("Следим за ","Following ")+item.title+" · "+item.subtitle}
            total = nodes.count
        }
        trail.toolTip = trail.stringValue
        message.isHidden = !nodes.isEmpty
        message.stringValue = empty
        tip.toolTip = tip.stringValue
        count.stringValue = structure && total > batch ?
            "\(offset+1)–\(min(total,offset+batch))  /  \(total)" : ""
        prev.isHidden = !structure || total <= batch
        next.isHidden = prev.isHidden
        prev.isEnabled = offset > 0
        next.isEnabled = offset+batch < total
        refresh.isEnabled = scan == nil
        diagram.selection = Set(selected)
        diagram.show(nodes,radial:structure,title:rootName,subtitle:rootCaption)
        needsLayout = true
        if reset {
            scroller.contentView.scroll(to:.zero)
            scroller.reflectScrolledClipView(scroller.contentView)
            PrismMotion.appear(diagram,from:0.65)
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let details = !inspector.isHidden
        let leadWidth = round(min(420,max(310,w*0.31)))
        showingLead = showLead && pane != nil && (forceLead ? w >= 650 : w >= (details ? 1160 : 880))
        let left:CGFloat = showingLead ? leadWidth : 0
        let available = w-left
        let inspectorWidth = round(min(368,max(292,w*0.285)))
        let overlay = details && available-inspectorWidth < 350
        let right:CGFloat = !details || overlay ? 0 : inspectorWidth
        let content = available-right
        let compact = available < 600
        let band:CGFloat = compact && !search.isHidden ? 123 : 88
        sidebar.isEnabled = pane != nil && w >= 650
        sidebar.held = showingLead
        if !showingLead, let pane, window?.firstResponder === pane.term {
            window?.makeFirstResponder(self)
        }
        leadContainer.isHidden = !showingLead
        if showingLead {
            leadContainer.frame = CGRect(x:0,y:0,width:left,height:h)
            leftEdge.frame = CGRect(x:left-1,y:0,width:1,height:h)
            leadLabel.frame = CGRect(x:16,y:16,width:left-30,height:20)
            let f = CGRect(x:1,y:46,width:left-4,height:max(1,h-48))
            if pane?.frame != f {pane?.frame = f}
        }
        header.frame = CGRect(x:left,y:0,width:available,height:band)
        line.frame = CGRect(x:0,y:0,width:available,height:1)
        sidebar.frame = CGRect(x:8,y:11,width:30,height:30)
        let tabWidth = min(292,max(170,available-120))
        segment.frame = CGRect(x:45,y:12,width:tabWidth,height:28)
        close.frame = CGRect(x:available-39,y:11,width:30,height:30)
        refresh.frame = close.frame.offsetBy(dx:-34,dy:0)
        let searchWidth = min(222,available-tabWidth-141)
        search.frame = compact ? CGRect(x:16,y:51,width:available-32,height:26) :
            CGRect(x:available-searchWidth-88,y:13,width:searchWidth,height:26)
        let navY = band-35
        back.frame = CGRect(x:8,y:navY,width:26,height:26)
        let start:CGFloat = back.isHidden ? 18 : 38
        let end:CGFloat = !next.isHidden ? 168 : !follow.isHidden ? 116 : 18
        trail.frame = CGRect(x:start,y:navY+4,width:max(1,available-start-end),height:18)
        next.frame = CGRect(x:available-38,y:navY,width:26,height:26)
        prev.frame = next.frame.offsetBy(dx:-30,dy:0)
        count.frame = CGRect(x:available-157,y:navY+4,width:80,height:19)
        follow.frame = CGRect(x:available-104,y:navY+1,width:92,height:24)
        let graph = CGRect(x:left,y:band,width:max(0,content),height:max(1,h-band-34))
        scroller.frame = graph
        let width = scroller.contentSize.width
        let size = CGSize(width:width,height:max(scroller.contentSize.height,diagram.height(for:width)))
        if diagram.frame.size != size {diagram.setFrameSize(size)}
        message.frame = CGRect(x:left+25,y:graph.midY-36,width:max(1,content-50),height:72)
        tip.frame = CGRect(x:left+18,y:h-28,width:max(1,content-34),height:19)
        if details {
            inspector.frame = CGRect(x:w-min(available,inspectorWidth),y:band,width:min(available,inspectorWidth),height:max(1,h-band))
        }
    }
}
