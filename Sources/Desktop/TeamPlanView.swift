import AppKit

struct TeamPlanDrafts: Equatable {
    private var values = [String:String]()
    private(set) var detached: [String] = []

    var hasDraft: Bool { !values.isEmpty || !detached.isEmpty }

    mutating func discardShown(_ shown: [String]) {
        // A fresh plan can arrive while the recovery sheet is open.
        guard detached.starts(with:shown) else { return }
        detached.removeFirst(shown.count)
    }

    func text(for id: String) -> String { values[id] ?? "" }

    mutating func set(_ text: String, for id: String) {
        values[id] = text.isEmpty ? nil : text
    }

    mutating func clear(_ id: String) {
        values[id] = nil
    }

    mutating func retain(previous: TeamPlan?, next: TeamPlan) {
        // A lead can replace a plan and reuse a step ID. Never submit the old
        // note to a different step or silently discard it on a background poll.
        for id in values.keys.sorted() {
            let old = previous?.steps.first { $0.id == id }
            if let old, next.title == previous?.title,
               next.steps.contains(where: { $0.id == id && $0.title == old.title }) { continue }
            if let text = values.removeValue(forKey:id) {
                let title = [previous?.title, old?.title ?? id].compactMap { $0 }.joined(separator:" / ")
                detached.append(title + "\n" + text)
            }
        }
    }
}

extension ProjectChannel {
    func planReply<T: Decodable>(_ request: [String:Any]) async throws -> T {
        let reply = try await call(request)
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: reply))
    }
}

private extension TeamPlan.Status {
    var label: String {
        switch self {
        case .pending: return L("Ждёт зависимостей", "Waiting on dependencies")
        case .running: return L("В работе", "In progress")
        case .blocked: return L("Заблокирован", "Blocked")
        case .interrupted: return L("Прерван", "Interrupted")
        case .done: return L("Завершён", "Done")
        }
    }
}

@MainActor
final class TeamPlanView: Surface, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var showReport: ((String) -> Void)?
    var lookupReport: ((String) -> TeamReport?)?
    private let channel: ProjectChannel?
    private let hasTeam: Bool
    private let paint: Paint
    private let heading, counts, progressText, stepTitle, hint: NSTextField
    private let progress = NSProgressIndicator()
    private let reload = FlowButton(L("Обновить", "Refresh"), .secondary)
    private let unsent = FlowButton(L("Черновики заметок","Unsent Notes"), .secondary)
    private let table = NSTableView()
    private let inspector = Surface()
    private let report = FlowButton()
    private let history = NSTextView()
    private let note = NSTextField()
    private let saveNote = FlowButton(L("Сохранить", "Save Note"), .secondary)
    private let block = FlowButton(L("Заблокировать", "Block"), .secondary)
    private let advance = FlowButton("", .primary)

    private var plan: TeamPlan?
    private var selected: TeamPlan.Row?
    private var detail: TeamPlan.Detail?
    private var drafts = TeamPlanDrafts()
    private var selecting = false
    private var saving = false
    private var polling, reading: Task<Void,Never>?
    private var readError, warning: String?
    private var ink: NSColor { usesPrismSettings ? PrismChrome.text : paint.text }
    private var subtle: NSColor { usesPrismSettings ? PrismChrome.secondary : paint.secondary }
    private var ruleInk: NSColor { usesPrismSettings ? PrismChrome.hair : paint.line }
    var hasDraft: Bool { drafts.hasDraft }

    init(channel: ProjectChannel?, paint: Paint, hasTeam: Bool) {
        self.hasTeam = hasTeam
        self.channel = channel
        self.paint = paint
        let prism = usesPrismSettings
        heading = caption("", 17, .semibold, prism ? PrismChrome.text : paint.text)
        counts = caption("", 12, .regular, prism ? PrismChrome.secondary : paint.secondary)
        progressText = caption("", 12, .medium, prism ? PrismChrome.text : paint.text)
        stepTitle = caption("", 13, .semibold, prism ? PrismChrome.text : paint.text)
        hint = caption("", 12, .regular, prism ? PrismChrome.secondary : paint.secondary)
        super.init()
        heading.frame = CGRect(x:0,y:2,width:368,height:24)
        counts.frame = CGRect(x:0,y:31,width:752,height:20)
        progressText.frame = CGRect(x:370,y:6,width:104,height:20)
        progressText.alignment = .right
        progress.frame = CGRect(x:486,y:10,width:136,height:12)
        progress.style = .bar
        progress.isIndeterminate = false
        progress.controlSize = .small
        progress.setAccessibilityLabel(L("Выполнение плана", "Plan progress"))
        progress.isHidden = true
        reload.frame = CGRect(x:642,y:0,width:110,height:30)
        reload.target = self
        reload.action = #selector(refresh)
        hint.frame = CGRect(x:0,y:370,width:752,height:20)
        let topRule = Surface()
        topRule.frame = CGRect(x:0,y:58,width:752,height:1)
        topRule.layer?.backgroundColor = (prism ? PrismChrome.hair : paint.line).cgColor
        unsent.frame = CGRect(x:584,y:362,width:168,height:30)
        unsent.isHidden = true
        unsent.target = self
        unsent.action = #selector(showUnsent)
        add(heading,counts,progressText,progress,reload,topRule,hint,unsent)

        let list = NSScrollView(frame:CGRect(x:0,y:70,width:268,height:286))
        list.drawsBackground = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.scrollerStyle = .overlay
        let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("PlanStep"))
        column.width = list.contentSize.width
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil
        table.rowHeight = 47
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.allowsEmptySelection = false
        table.setAccessibilityLabel(L("Шаги плана", "Plan steps"))
        table.dataSource = self
        table.delegate = self
        table.frame = list.bounds
        list.documentView = table
        inspector.frame = CGRect(x:282,y:70,width:470,height:286)
        inspector.isHidden = true
        add(list,inspector)
        let divider = Surface()
        divider.frame = CGRect(x:0,y:0,width:1,height:286)
        divider.layer?.backgroundColor = (prism ? PrismChrome.hair : paint.line).cgColor
        stepTitle.frame = CGRect(x:16,y:4,width:454,height:20)
        report.frame = CGRect(x:323,y:0,width:147,height:28)
        report.target = self
        report.action = #selector(openReport)
        let scroll = NSScrollView(frame:CGRect(x:12,y:33,width:458,height:171))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        history.frame = NSRect(origin:.zero,size:scroll.contentSize)
        history.isEditable = false
        history.isSelectable = true
        history.drawsBackground = false
        history.isVerticallyResizable = true
        history.autoresizingMask = [.width]
        history.textContainer?.widthTracksTextView = true
        history.setAccessibilityLabel(L("Зависимости и контрольные точки", "Dependencies and checkpoints"))
        scroll.documentView = history
        note.frame = CGRect(x:16,y:214,width:336,height:26)
        note.placeholderString = L("Заметка к шагу (необязательно)", "Optional step note")
        note.setAccessibilityLabel(note.placeholderString)
        note.usesSingleLineMode = true
        note.font = Prism.font(13,.regular)
        if prism {
            note.isBordered = false
            note.drawsBackground = true
            note.backgroundColor = PrismChrome.control
            note.textColor = PrismChrome.text
            note.wantsLayer = true
            note.layer?.cornerRadius = PrismChrome.radius
            note.layer?.cornerCurve = .continuous
            note.layer?.masksToBounds = true
            history.textColor = PrismChrome.secondary
        }
        note.delegate = self
        saveNote.frame = CGRect(x:360,y:212,width:110,height:30)
        saveNote.action = #selector(addNote)
        block.frame = CGRect(x:172,y:254,width:142,height:30)
        block.action = #selector(markBlocked)
        advance.frame = CGRect(x:322,y:254,width:148,height:30)
        advance.action = #selector(markNext)
        for button in [saveNote,block,advance] { button.target = self }
        inspector.add(divider,stepTitle,report,scroll,note,saveNote,block,advance)
    }

    required init?(coder: NSCoder) { fatalError() }

    // Use the same table, detail and controls in the isolated flow check.
    func previewReplacedStep() {
        guard isFlowPreview, let plan else { return }
        drafts.set("Unsent acceptance note",for:"check")
        display(TeamPlan(revision:plan.revision+1,title:plan.title,steps:plan.steps.filter { $0.id != "check" },
                         ready:["notes"],blocked:[],running:[],interrupted:[],done:["build"]))
    }

    private func previewPlan() {
        let job = "0123456789abcdef01234567"
        let steps: [TeamPlan.Row] = [
            .init(id:"build",title:L("Собрать приложение","Build the app"),status:.done,job:nil,checkpoints:2),
            .init(id:"check",title:L("Проверить обновление","Check the update"),status:.running,job:job,checkpoints:1),
            .init(id:"notes",title:L("Обновить документацию","Update the guide"),status:.pending,job:nil,checkpoints:0)
        ]
        display(TeamPlan(revision:4,title:L("Подготовка сборки","Prepare a build"),steps:steps,
                         ready:[],blocked:["notes"],running:["check"],interrupted:[],done:["build"]))
        let point = TeamPlan.Checkpoint(revision:4,status:.running,job:job,
            note:L("Проверяем сохранность сессий.","Checking that sessions survive the update."),artifacts:nil)
        let result = TeamPlan.Detail(revision:4,step:.init(id:"check",status:.running,deps:["build"],unmet:[],checkpoints:[point]))
        detail = result
        render(result)
        controls()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(refreshVisiblePlan(_:)),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
    }

    // Skip helper launches while covered. On return, read once without
    // interrupting an explicit refresh, edit or save.
    @objc private func refreshVisiblePlan(_ note: Notification? = nil) {
        guard polling != nil, window?.occlusionState.contains(.visible) == true,
              !isHiddenOrHasHiddenAncestor, reading == nil, !saving else { return }
        load(background:true)
    }

    func start() {
        guard polling == nil else { return }
        guard let channel else {
            if isFlowPreview { previewPlan() } else { empty() }
            reload.isEnabled = false
            return
        }
        let delay: Duration = channel.remote == nil ? .seconds(6) : .seconds(15)
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:delay) } catch { return }
                guard let self else { return }
                self.refreshVisiblePlan()
            }
        }
        refresh()
    }

    func stop() {
        polling?.cancel()
        polling = nil
        reading?.cancel()
        reading = nil
    }

    @objc private func refresh() {
        warning = nil
        load()
    }

    // A poll reads just the summary when nothing changed. Reads can be
    // superseded by selection or dismissal, but a write is never replayed.
    private func load(_ knownPlan: TeamPlan? = nil, background: Bool = false) {
        guard let channel, polling != nil, !saving else { return }
        reading?.cancel()
        if !background { reload.isEnabled = false }
        if plan == nil { set(heading,L("Загружаю план…", "Loading plan…")) }
        reading = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.reading = nil
                    self?.controls()
                }
            }
            do {
                try Task.checkCancellation()
                var summary = knownPlan
                for _ in 0..<2 {
                    let current: TeamPlan
                    if let summary { current = summary }
                    else { current = try await channel.planReply(["op":"plan_resume"]) }
                    try Task.checkCancellation()
                    guard let self else { return }
                    readError = nil
                    if current != plan { display(current) }
                    guard let selected, detail == nil else { return }
                    let result: TeamPlan.Detail = try await channel.planReply(["op":"plan_detail","id":selected.id])
                    try Task.checkCancellation()
                    if result.matches(current,selected) {
                        detail = result
                        render(result)
                        return
                    }
                    // A change between the two reads requires a fresh pair.
                    summary = nil
                }
                self?.readFailed(L("План меняется. Обнови данные.", "The plan is changing. Refresh to try again."))
            } catch {
                guard !Task.isCancelled, let self else { return }
                if plan == nil { set(heading,L("План недоступен", "Plan unavailable")) }
                readFailed(L("Не удалось загрузить план. Попробуй обновить.", "Couldn’t load the plan. Try refreshing."))
            }
        }
    }

    private func readFailed(_ message: String) {
        readError = message
        if detail == nil { history.string = "" }
    }

    private func set(_ field: NSTextField, _ value: String) {
        field.stringValue = value
        field.setAccessibilityLabel(value)
        field.toolTip = value
    }

    private func empty() {
        set(heading,L("Плана пока нет", "No plan yet"))
        set(counts,hasTeam ?
            L("Попроси оркестратора составить план проекта.", "Ask the orchestrator to create a project plan.") :
            L("Настрой команду во вкладке «Состав», затем попроси оркестратора составить план.",
              "Set up the team in Roster, then ask the orchestrator to create a plan."))
        progress.isHidden = true
        set(progressText,"")
    }

    private func display(_ next: TeamPlan) {
        let previous = plan
        plan = next
        if let title = next.title, !next.steps.isEmpty {
            set(heading,title)
            let fraction = "\(next.done.count)/\(next.steps.count)"
            set(progressText,L("Готово \(fraction)", "\(fraction) done"))
            progress.isHidden = false
            progress.maxValue = Double(next.steps.count)
            progress.doubleValue = Double(next.done.count)
            set(counts,[
                L("Готовы к работе \(next.ready.count)", "Ready \(next.ready.count)"),
                L("В работе \(next.running.count)", "In progress \(next.running.count)"),
                L("Ожидают \(next.waitingCount)", "Waiting \(next.waitingCount)"),
                L("Заблокированы \(next.blockedCount)", "Blocked \(next.blockedCount)"),
                L("Прерваны \(next.interrupted.count)", "Interrupted \(next.interrupted.count)"),
                L("Версия \(next.revision)", "Revision \(next.revision)")
            ].joined(separator:"  ·  "))
        } else { empty() }

        drafts.retain(previous: previous, next: next)
        updateUnsentButton()
        let row = next.selection(selected?.id)
        if let row, drafts.text(for: row.id) != "", warning == nil {
            warning = L("План изменился. Проверь шаг перед сохранением заметки.",
                        "The plan changed. Review this step before saving your note.")
        }
        selecting = true
        table.reloadData()
        if let row, let index = next.steps.firstIndex(of:row) {
            table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
            if row.id != selected?.id { table.scrollRowToVisible(index) }
        }
        selecting = false
        select(row)
    }

    private func updateUnsentButton() {
        unsent.isHidden = drafts.detached.isEmpty
        hint.frame.size.width = unsent.isHidden ? 752 : 570
    }

    @objc private func showUnsent() {
        let shown = drafts.detached
        guard let window, window.attachedSheet == nil, !shown.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = unsent.title
        alert.informativeText = L("Эти шаги плана изменились. Скопируй нужный текст перед закрытием команды.",
                                  "These steps changed. Copy any notes you need before closing Team.")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = CGRect(x:0,y:0,width:360,height:148)
        guard let body = scroll.documentView as? NSTextView else { return }
        body.isEditable = false
        body.isSelectable = true
        body.font = Prism.font(13,.regular)
        body.textContainerInset = NSSize(width:6,height:6)
        body.setAccessibilityLabel(unsent.title)
        body.string = shown.joined(separator:"\n\n")
        alert.accessoryView = scroll
        let keep = alert.addButton(withTitle:L("Оставить","Keep"))
        keep.keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle:L("Удалить показанные","Discard Shown Notes"))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = ""
        alert.beginSheetModal(for:window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            drafts.discardShown(shown)
            updateUnsentButton()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { plan?.steps.count ?? 0 }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        PrismListRow(fill: usesPrismSettings ? PrismChrome.chosen : paint.text.withAlphaComponent(0.12))
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let plan, plan.steps.indices.contains(row) else { return nil }
        let step = plan.steps[row]
        let ready = plan.ready.contains(step.id)
        let state = ready ? L("Готов к работе", "Ready") : step.status.label
        let cell = Surface()
        let title = caption(step.title,13,.medium,ink)
        let status = caption(state + "   ·   " + step.id,12,.regular,usesPrismSettings ? PrismChrome.muted : paint.secondary)
        title.frame = CGRect(x:10,y:6,width:244,height:18)
        status.frame = CGRect(x:10,y:25,width:244,height:17)
        let separator = Surface()
        separator.frame = CGRect(x:10,y:46,width:248,height:1)
        separator.layer?.backgroundColor = ruleInk.cgColor
        cell.add(separator,title,status)
        cell.toolTip = "\(step.title) · \(state) · \(step.id)"
        cell.setAccessibilityLabel(cell.toolTip)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !selecting, !saving, let plan, plan.steps.indices.contains(table.selectedRow) else { return }
        let row = plan.steps[table.selectedRow]
        guard row.id != selected?.id else { return }
        warning = nil
        select(row)
        load(plan)
    }

    private func select(_ row: TeamPlan.Row?) {
        selected = row
        detail = nil
        inspector.isHidden = row == nil
        guard let row else { return }
        let draft = drafts.text(for: row.id)
        if note.stringValue != draft { note.stringValue = draft }
        set(stepTitle,row.title)
        stepTitle.frame.size.width = row.job == nil ? 454 : 303
        report.isHidden = row.job == nil
        refreshAssignment()
        history.string = L("Загружаю шаг…", "Loading step…")
        history.textColor = subtle
        controls()
    }

    func refreshAssignment() {
        guard let job = selected?.job else { return }
        let task = lookupReport?(job)
        let worker = task?.profile.title ?? String(job.prefix(8))
        report.title = L("Задание", "Task") + " · " + worker
        report.toolTip = task.map { $0.taskLabel + "\n" + job } ?? job
        report.setAccessibilityHelp(report.toolTip)
    }

    @objc private func openReport() {
        if let job = selected?.job { showReport?(job) }
    }

    private func render(_ result: TeamPlan.Detail) {
        let step = result.step
        let text = NSMutableAttributedString()
        func line(_ value: String, secondary: Bool = false, weight: NSFont.Weight = .regular) {
            let attributes: [NSAttributedString.Key:Any] = [
                .font:Prism.font(secondary ? 12 : 13,weight),
                .foregroundColor:secondary ? subtle : ink
            ]
            text.append(NSAttributedString(string:value + "\n",attributes:attributes))
        }
        if step.deps.isEmpty {
            line(L("Нет зависимостей", "No dependencies"),secondary:true)
        } else {
            line(L("Зависимости", "Dependencies"),weight:.medium)
            for id in step.deps {
                let title = plan?.steps.first { $0.id == id }?.title ?? id
                let waiting = step.unmet.contains(id)
                let state = waiting ? L("Ожидание", "Waiting") : L("Готово", "Done")
                line("\(state)   ·   \(title)   ·   \(id)",secondary:!waiting)
            }
        }
        line("\n" + L("Контрольные точки", "Checkpoints") + "   \(step.checkpoints.count)/32",weight:.medium)
        if step.checkpoints.isEmpty {
            line(L("Здесь появятся изменения статуса и заметки.", "Status changes and notes will appear here."),secondary:true)
        }
        for point in step.checkpoints.reversed() {
            let job = point.job.map { "   ·   " + String($0.prefix(8)) } ?? ""
            let revision = L("Версия \(point.revision)", "Revision \(point.revision)")
            line("\(revision)   ·   \(point.status.label)\(job)",secondary:true,weight:.medium)
            if let note = point.note { line(note) }
            for reference in point.artifacts ?? [] { line(reference,secondary:true) }
            line("",secondary:true)
        }
        history.textStorage?.setAttributedString(text)
        history.scrollToBeginningOfDocument(nil)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let selected else { return }
        drafts.set(note.stringValue, for: selected.id)
        controls()
    }

    private func controls() {
        let text = note.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let valid = TeamPlan.Detail.validNote(text)
        let status = selected?.status
        let running = status == .running
        let editable = selected != nil && status != .done
        let canNote = detail.map { $0.permits($0.step.status) } == true
        let canBlock = status != .blocked && detail?.permits(.blocked) == true
        let canAdvance = detail?.permits(running ? .done : .running) == true
        table.isEnabled = !saving
        reload.isEnabled = !saving && reading == nil && channel != nil
        note.isHidden = !editable && text.isEmpty
        if note.isEditable != (editable && !saving) { note.isEditable = editable && !saving }
        if !editable { note.isSelectable = true }
        history.enclosingScrollView?.frame.size.height = note.isHidden ? 251 : 171
        saveNote.isHidden = !canNote
        note.frame.size.width = canNote ? 336 : 454
        saveNote.isEnabled = !saving && valid && !text.isEmpty && canNote
        block.isHidden = !canBlock
        block.isEnabled = !saving && valid && canBlock
        block.frame.origin.x = canAdvance ? 172 : 328
        advance.isHidden = !canAdvance
        advance.isEnabled = !saving && valid && canAdvance
        advance.title = running ? L("Завершить", "Mark Done") :
            status == .pending ? L("В работу", "Mark Running") : L("Возобновить", "Resume")

        let message = readError ?? warning
        hint.textColor = message != nil || !valid ? .systemOrange : subtle
        if saving {
            set(hint,L("Сохраняю…", "Saving…"))
        } else if !valid {
            set(hint,L("Заметка должна занимать одну строку и не более 512 байт.", "Use one line and up to 512 bytes for the note."))
        } else if let message {
            set(hint,message)
        } else if let first = detail?.step.unmet.first {
            let title = plan?.steps.first { $0.id == first }?.title ?? first
            set(hint,L("Сначала заверши «\(title)».", "Finish “\(title)” first."))
        } else if status == .running && selected?.job == nil {
            set(hint,L("Задание не привязано. Уточни у оркестратора, кто выполняет шаг.",
                       "No task linked. Ask the orchestrator who is working on this step."))
        } else if editable {
            set(hint,L("Кнопки меняют только план. Исполнители не запускаются.", "Actions update the plan only. No workers will launch."))
        } else {
            set(hint,"")
        }
    }

    @objc private func addNote() {
        if let selected { update(selected.status) }
    }

    @objc private func markBlocked() { update(.blocked) }
    @objc private func markNext() { update(selected?.status == .running ? .done : .running) }

    private func update(_ next: TeamPlan.Status) {
        guard let channel, polling != nil, !saving, let plan, let selected, let detail,
              detail.matches(plan,selected), let request = detail.update(next,note:note.stringValue) else { return }
        reading?.cancel()
        reading = nil
        saving = true
        readError = nil
        warning = nil
        controls()
        Task { [weak self] in
            let reply: TeamPlan?
            do {
                reply = try await channel.planReply(request)
                self?.drafts.clear(selected.id)
                self?.note.stringValue = ""
            } catch {
                reply = nil
                if let failure = error as? ProjectChannel.Failure, failure.message.contains("revision conflict") {
                    self?.warning = L("Версия изменилась. Проверь обновлённый план перед повтором.",
                                      "Revision changed. Review the refreshed plan before trying again.")
                } else {
                    self?.warning = L("Не удалось подтвердить изменение. Проверь план перед повтором.",
                                      "Couldn’t confirm the change. Check the plan before trying again.")
                }
            }
            guard let self else { return }
            saving = false
            self.detail = nil
            controls()
            load(reply)
        }
    }
}
