import AppKit

struct StationPool: Decodable, Sendable {
    struct Row:Codable,Sendable {
        let harness:String
        let model,level:String?
        let limit:Int
        var used:Int?
        var slot:TeamSlot? {
            guard let kind = AgentKind(rawValue:harness == "claude-code" ? "claude" : harness),
                  StationPool.kinds.contains(kind),(1...TeamRoster.maximum).contains(limit) else {return nil}
            return TeamSlot(kind:kind,options:ModelChoice(model:model,effort:level),quantity:limit)
        }
    }
    struct Catalog:Decodable,Sendable {
        struct Entry:Decodable,Sendable {let id:String; let levels:[String]}
        let models:[Entry]
        let missing:Bool
    }
    struct Edit:Encodable {let revision:UInt64;let rows:[Row]}
    static let kinds:Set<AgentKind> = [.codex,.pi,.opencode,.claude]
    static func harness(_ k:AgentKind)->String {k == .claude ? "claude-code" : k.rawValue}
    let revision:UInt64
    let rows:[Row]
    var slots:[TeamSlot]{rows.compactMap(\.slot)}
    var occupied:Int { rows.reduce(0){ $0+($1.used ?? 0) } }

    func encode(_ slots:[TeamSlot]) throws -> String {
        guard self.slots.count == rows.count, occupied == 0,
              slots.isEmpty || TeamRoster(slots:slots).validPool && slots.allSatisfy({Self.kinds.contains($0.kind)})
        else {throw SSHIssue(L("Проверь состав и дождись освобождения мест.", "Check the roster and wait for slots to become free."))}
        let updates=slots.map {Row(harness:Self.harness($0.kind),model:$0.options.model,level:$0.options.effort,limit:$0.quantity)}
        return String(decoding:try JSONEncoder().encode(Edit(revision:revision,rows:updates)),as:UTF8.self)
    }
}

/// Role changes and pool edits are independent transactions. A pool edit
/// always leaves the existing writer attached.
@MainActor
final class StationPoolPanel:NSPanel, TeamDraftEditor {
    private let link:StationLink
    private let paint:Paint
    private let body=Surface()
    private let list=Scroller()
    private let status=NSTextField(wrappingLabelWithString:"")
    private let plus=FlowButton(L("Добавить", "Add"),.secondary)
    private let apply=FlowButton(L("Применить", "Apply"),.primary)
    private let cancel=FlowButton(L("Закрыть", "Close"),.quiet)
    private var entries=[TeamWorkerRow]()
    private var pool:StationPool?
    private var catalogs=[AgentKind:[TeamModel]]()
    private var missing=Set<AgentKind>()
    private var loading=Set<AgentKind>()
    let modeSwitch = TeamPanel.makeModeSwitch()
    private var saving=false { didSet { modeSwitch.isEnabled = !saving } }
    var canSwitchMode: (() -> Bool)?
    var writingTeamChanges: Bool { saving }
    var hasDraft: Bool { selectedMode != link.permission || slots != (pool?.slots ?? []) }
    private let modePicker = NSSegmentedControl(labels:LeaderMode.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    private var selectedMode:LeaderMode {modePicker.selectedSegment == 1 ? .develop : .coordinate}
    var onMode: ((StationLink) -> Void)?
    var onChanging: ((Bool) -> Void)?
    private var slots:[TeamSlot] {entries.map(\.slot)}
    override var canBecomeKey:Bool {true}

    init(_ link:StationLink, name:String, paint:Paint) {
        self.link=link;self.paint=paint
        super.init(contentRect:CGRect(x:0,y:0,width:782,height:396),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        title=name
        titleVisibility = .hidden
        titlebarAppearsTransparent=true
        appearance=NSAppearance(named:.darkAqua)
        isReleasedWhenClosed=false
        contentView=body
        body.layer?.backgroundColor=NSColor(white:0.035,alpha:1).cgColor
        func label(_ t:String,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ size:CGFloat,_ tone:NSColor) {
            let l=caption(t,size,.medium,tone)
            l.frame=NSRect(x:x,y:y,width:width,height:22)
            body.add(l)
        }
        label(name,24,20,492,16,paint.text)
        modeSwitch.frame = NSRect(x:534,y:15,width:224,height:30)
        modeSwitch.target = self
        modeSwitch.action = #selector(switchMode)
        body.add(modeSwitch)
        let crown=NSImageView(frame:NSRect(x:24,y:55,width:18,height:18))
        crown.image=glyph("crown.fill",size:14)
        crown.contentTintColor=paint.text
        label("Codex",52,54,80,13,paint.text)
        modePicker.frame = NSRect(x:119,y:50,width:483,height:30)
        modePicker.selectedSegment = link.permission == .develop ? 1 : 0
        modePicker.target = self
        modePicker.action = #selector(selectMode)
        modePicker.isEnabled = false
        body.add(modePicker)
        for (name,x,w) in [(L("Агент", "Agent"),34,151),(L("Модель", "Model"),201,305),(L("Рассуждение", "Reasoning"),520,142),(L("Кол-во", "Count"),667,82)] {
            label(name,CGFloat(x),96,CGFloat(w),12,paint.secondary)
        }
        list.frame=NSRect(x:20,y:117,width:744,height:156)
        status.frame=NSRect(x:24,y:286,width:734,height:43)
        status.font=Prism.font(12)
        status.textColor=paint.secondary
        status.stringValue=L("Проверяю состав на сервере…", "Checking the roster on the server…")
        for (button,x,y,action) in [(plus,632,51,#selector(addRow)),(cancel,21,342,#selector(done)),(apply,632,342,#selector(save))] {
            button.target=self
            button.action=action
            button.frame=NSRect(x:x,y:y,width:129,height:31)
            button.bezelStyle = .rounded
        }
        plus.image = glyph("plus", size: 12)
        plus.imagePosition = .imageLeading
        if usesPrismSettings {
            backgroundColor = .black
            body.layer?.backgroundColor = NSColor.black.cgColor
            FlowInk.permissions(modePicker)
            cancel.keyEquivalent = "\u{1b}"
            cancel.frame = CGRect(x:10,y:342,width:88,height:31)
            plus.frame.origin.x = 629
            apply.frame.origin.x = 629
            let divider = Surface()
            divider.layer?.backgroundColor = SettingsInk.line.cgColor
            divider.frame = CGRect(x:24,y:276,width:734,height:1)
            body.add(divider)
        }
        body.add(crown,list,status,plus,apply,cancel)
        plus.isEnabled=false
        apply.isEnabled=false
        Task { @MainActor [weak self] in
            do {
                let snapshot:StationPool=try await Task.detached { try link.read("pool") }.value
                guard let self else {return}
                guard snapshot.slots.count == snapshot.rows.count else {
                    self.status.stringValue=L("Этот состав доступен для редактирования в прежней NEKYIA.", "This roster can be edited in the previous NEKYIA.")
                    return
                }
                self.pool=snapshot
                for slot in snapshot.slots {self.add(slot)}
                self.updateState()
            } catch {self?.status.stringValue=error.localizedDescription}
        }
    }
    private func models(_ kind:AgentKind)->[TeamModel] {
        if let value=catalogs[kind]{return value}
        guard loading.insert(kind).inserted else {return []}
        let link=link
        Task { @MainActor [weak self] in
            let catalog:StationPool.Catalog?=try? await Task.detached {
                try link.read("models",extra:StationPool.harness(kind)) as StationPool.Catalog
            }.value
            guard let self else{return}
            self.loading.remove(kind)
            if catalog?.missing != false {self.missing.insert(kind)}
            let items=(catalog?.models ?? []).map {TeamModel(id:$0.id,levels:$0.levels)}
            self.catalogs[kind]=items
            for row in self.entries where row.slot.kind==kind {
                row.picker.configure(kind,row.slot.options,models:items)
            }
            self.updateState()
        }
        return []
    }
    private func add(_ slot:TeamSlot) {
        let row=TeamWorkerRow(slot,models:models(slot.kind),available:StationPool.kinds,paint:paint)
        row.onHarness={ [weak self] k in self?.models(k) ?? [] }
        row.onChange={ [weak self] in self?.updateState() }
        row.onRemove={ [weak self, weak row] in
            row?.removeFromSuperview()
            self?.entries.removeAll{$0===row}
            self?.updateState()
        }
        entries.append(row)
        list.document.addSubview(row)
    }
    @objc private func addRow() {
        add(TeamSlot(kind:.codex))
        updateState()
        if let view=entries.last {view.scrollToVisible(view.bounds)}
    }
    @objc private func selectMode() { updateState() }
    @objc private func switchMode() {
        guard modeSwitch.selectedSegment == 1 else { return }
        modeSwitch.selectedSegment = 0
        guard !saving, attachedSheet == nil, canSwitchMode?() == true else { return }
        sheetParent?.endSheet(self,returnCode:.continue)
    }
    private func updateState() {
        guard let pool else {return}
        let roster=TeamRoster(slots:slots)
        let changing = selectedMode != link.permission
        modePicker.isEnabled = !saving && pool.occupied == 0 && slots == pool.slots
        let editable = !saving && pool.occupied==0 && !changing
        apply.title = changing ? L("Сменить режим", "Change Mode") : L("Применить", "Apply")
        list.document.frame=CGRect(x:0,y:0,width:733,height:max(150,entries.count*40))
        for (i,row) in entries.enumerated() {
            row.frame.origin=CGPoint(x:0,y:i*40)
            row.enabled=editable
        }
        plus.isEnabled=editable && entries.count<TeamRoster.maximum
        let used=Set(slots.map(\.kind))
        let ready=used.isDisjoint(with:loading) && used.isDisjoint(with:missing)
        apply.isEnabled=editable && ready && slots != pool.slots && (slots.isEmpty || roster.validPool)
        if changing {
            apply.isEnabled = modePicker.isEnabled
            status.stringValue = saving ? L("Жду подтверждения от Server AI…", "Waiting for Server AI to confirm…") :
                (selectedMode == .develop
                    ? L("Codex сможет менять файлы проекта и запускать команды. ", "Codex will be able to edit project files and run commands. ")
                    : L("Правки и выполнение команд снова будут доступны только исполнителям. ", "Only workers will be able to edit files and run commands again. ")) +
                L("Смена режима перезапустит Codex с той же историей. Сохрани черновик.", "Changing the mode will restart Codex with the same history. Save your draft.")
        }
        else if saving {status.stringValue=L("Сохраняю состав…", "Saving the roster…")}
        else if pool.occupied>0 {status.stringValue=L("Мест занято — \(pool.occupied). Изменить состав можно после освобождения исполнителей.", "Occupied slots: \(pool.occupied). You can change the roster after workers free up slots.")}
        else if !used.isDisjoint(with:loading) {status.stringValue=L("Загружаю модели с Server AI…", "Loading models from Server AI…")}
        else if !ready {status.stringValue=L("Сервер не подтвердил доступность одного из выбранных CLI.", "The server didn't confirm that one of the selected CLIs is available.")}
        else if slots.isEmpty {status.stringValue=L("Только оркестратор. Добавь исполнителей, когда они понадобятся.", "Orchestrator only. Add workers when you need them.")}
        else if roster.duplicate {status.stringValue=L("Модель повторяется. Увеличь количество в одной строке.", "The model is duplicated. Increase the count in one row.")}
        else if !roster.validPool {status.stringValue=L("Проверь модели и количество. Всего можно выбрать до 20 исполнителей.", "Check models and counts. You can choose up to 20 workers in total.")}
        else {status.stringValue=L("До \(roster.total) одновременно. Исполнители запустятся по поручению оркестратора на Server AI.", "Up to \(roster.total) at once. Workers start when the orchestrator assigns them a task on Server AI.")}
    }
    @objc private func save() {
        guard !saving, attachedSheet == nil, let pool, apply.isEnabled else {return}
        if selectedMode != link.permission {
            guard slots == pool.slots, pool.occupied == 0 else {return}
            let alert=NSAlert()
            alert.messageText = selectedMode.title + "?"
            alert.informativeText = status.stringValue + L(" Дождись ответа оркестратора перед сменой режима.", " Wait for the orchestrator's reply before changing the mode.")
            alert.addButton(withTitle:L("Сменить режим", "Change Mode"))
            alert.addButton(withTitle:L("Отмена", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else {return}
            let mode=selectedMode, link=link
            saving=true
            cancel.isEnabled=false
            onChanging?(true)
            updateState()
            Task { @MainActor in
                defer { onChanging?(false) }
                do {
                    let after:StationLink = try await Task.detached {
                        try link.read("mode",extra:mode.rawValue)
                    }.value
                    guard after.valid,after.mode == mode.rawValue, after.path == link.path, after.target == link.target,
                          after.project == link.project, after.session != link.session, after.identity != link.identity else { throw SSHIssue() }
                    saving=false
                    onMode?(after)
                    sheetParent?.endSheet(self)
                } catch {
                    saving=false
                    cancel.isEnabled=true
                    modePicker.isEnabled=false
                    apply.isEnabled=false
                    status.stringValue=error.localizedDescription
                }
            }
            return
        }
        guard let extra=try? pool.encode(slots) else {return}
        let link=link, target=slots
        saving=true
        cancel.isEnabled=false
        updateState()
        Task { @MainActor in
            do {
                let after:StationPool=try await Task.detached {try link.read("set-pool",extra:extra)}.value
                guard after.revision>pool.revision, after.slots==target else {throw SSHIssue()}
                saving=false
                sheetParent?.endSheet(self)
            } catch {
                saving=false
                cancel.isEnabled=true
                status.stringValue=L("Сервер не подтвердил новый состав. Открой панель заново, чтобы сверить его.", "The server didn't confirm the new roster. Reopen the panel to verify it.")
            }
        }
    }
    @objc private func done(){ closeTeamEditor() }
    override func cancelOperation(_ sender:Any?){done()}
}

extension Host {
    func openStationPool(_ project:Project){
        guard let link = project.station, let key = project.leaderID, canSwitchTeamMode(project) else {return}
        let panel=StationPoolPanel(link,name:project.title,paint:paint)
        panel.canSwitchMode = { [weak self] in self?.canSwitchTeamMode(project) == true }
        var switched = false
        panel.onChanging = { [weak self] active in
            if active { self?.changingRoles.insert(key) } else { self?.changingRoles.remove(key) }
        }
        panel.onMode = { [weak self] next in
            guard let self, let id=workspace.replaceStation(link,with:next) else {return}
            switched = true
            windows[key]?.disconnect()
            feeds[id]=nil
            save()
        }
        presentTeamSheet(panel,for:project) { [weak self] in
            guard let self else {return}
            changingRoles.remove(key)
            if switched {
                show(location,animate:false)
                if current.displayed.contains(key) { windows[key]?.start() }
            }
        }
    }
}
