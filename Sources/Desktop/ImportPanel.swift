import AppKit

@MainActor
final class ImportPanel:NSPanel {
    private weak var host:Host?
    private let summary = caption("",13,.regular,.secondaryLabelColor)
    private let detail = NSTextField(wrappingLabelWithString:"")
    private let scroll = Scroller()
    private let proceed = NSButton(title:L("Перенести", "Import"),target:nil,action:nil)
    private let select = NSButton(checkboxWithTitle:L("Выбрать все", "Select All"),target:nil,action:nil)
    private var choices = [(ImportRow,NSButton)]()
    private var busy = false
    private let paint:Paint

    init(_ host:Host, catalog:ImportCatalog) {
        self.host = host
        paint = host.paint
        super.init(contentRect:CGRect(x:0,y:0,width:724,height:516),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        title = L("История NEKYIA 1", "NEKYIA 1 History")
        titleVisibility = .hidden
        appearance = NSAppearance(named:.darkAqua)
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        let body = Surface()
        body.layer?.backgroundColor = paint.solid.cgColor
        contentView = body
        let heading = caption(title,21,.semibold,paint.text)
        heading.frame = CGRect(x:24,y:20,width:354,height:29)
        summary.frame = CGRect(x:24,y:55,width:679,height:21)
        let list = scroll.document
        scroll.frame = CGRect(x:18,y:91,width:688,height:287)
        list.frame = CGRect(x:0,y:0,width:666,height:max(282,catalog.rows.count*42))
        let rows = catalog.rows.sorted { ($0.root,$0.title) < ($1.root,$1.title) }
        for (index,item) in rows.enumerated() {
            let row = Surface(7)
            row.frame = CGRect(x:0,y:index*42,width:664,height:40)
            if index%2 == 0 { row.layer?.backgroundColor = paint.text.withAlphaComponent(0.035).cgColor }
            let box = NSButton(checkboxWithTitle:URL(fileURLWithPath:item.root).lastPathComponent,target:self,action:#selector(change))
            box.frame = CGRect(x:8,y:7,width:183,height:26)
            box.lineBreakMode = .byTruncatingTail
            box.toolTip = item.root
            box.state = .on
            let name = caption(item.title,13,.medium,paint.text)
            name.frame = CGRect(x:196,y:11,width:270,height:19)
            name.toolTip = item.title
            let provider = caption(item.kind.title,11,.medium,paint.secondary)
            provider.frame = CGRect(x:474,y:12,width:77,height:18)
            let note = item.active ? L("Открыта в 1", "Open in 1") : item.link.wasLeader ? L("Оркестратор", "Orchestrator") : L("Готова", "Ready")
            let state = caption(note,11,.medium,item.active ? paint.accent : paint.secondary)
            state.frame = CGRect(x:550,y:12,width:105,height:18)
            state.alignment = .right
            row.add(box,name,provider,state)
            list.addSubview(row)
            choices.append((item,box))
        }
        if rows.isEmpty {
            let none = caption(L("Новых бесед с подтверждённым ID нет", "No new conversations with a verified ID"),15,.medium,paint.secondary)
            none.frame = CGRect(x:10,y:121,width:643,height:27)
            none.alignment = .center
            list.addSubview(none)
        }
        select.frame = CGRect(x:550,y:23,width:148,height:25)
        select.target = self
        select.action = #selector(toggle)
        select.isEnabled = !rows.isEmpty
        detail.frame = CGRect(x:24,y:390,width:670,height:54)
        detail.textColor = paint.secondary
        detail.font = .systemFont(ofSize:12)
        detail.stringValue = L("Беседы добавятся на паузе. В существующих проектах они появятся среди скрытых окон. Процессы и файлы старой NEKYIA сохранятся.", "Conversations will be added paused. In existing projects, they will appear among hidden windows. NEKYIA 1 processes and files will be preserved.")
        proceed.frame = CGRect(x:514,y:456,width:189,height:35)
        proceed.target = self
        proceed.action = #selector(apply)
        let close = NSButton(title:L("Закрыть", "Close"),target:self,action:#selector(dismiss))
        close.keyEquivalent = "\u{1b}"
        close.frame = CGRect(x:22,y:456,width:108,height:35)
        summary.stringValue = L("Уже в \(buildName) — \(catalog.existing)    ·    Дочерние — \(catalog.children)    ·    Без подтверждённой истории — \(catalog.unresolved)", "Already in \(buildName) — \(catalog.existing)    ·    Child sessions — \(catalog.children)    ·    Without verified history — \(catalog.unresolved)")
        body.add(heading,summary,select,scroll,detail,close,proceed)
        change()
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func toggle() {
        choices.forEach { $0.1.state = select.state == .off ? .off : .on }
        change()
    }
    @objc private func change() {
        let count = choices.filter { $0.1.state == .on }.count
        proceed.isEnabled = count > 0 && !busy
        proceed.title = count == 0 ? L("Перенести", "Import") : L("Перенести · \(count)", "Import · \(count)")
        select.state = count == 0 ? .off : count == choices.count ? .on : .mixed
    }
    @objc func apply() {
        guard !busy,let host, !host.examples,host.changingRoles.isEmpty else { return }
        let selected = choices.filter { $0.1.state == .on }.map(\.0)
        guard !selected.isEmpty else { return }
        let env = host.runtime.environment, before = host.workspace
        busy = true
        choices.forEach { $0.1.isEnabled = false }
        select.isEnabled = false
        change()
        Task { @MainActor in
            do {
                let fresh = try await Task.detached(priority:.userInitiated) {
                    try ImportCatalog(store:HistoryStore(env),workspace:before)
                }.value
                guard !host.examples,host.changingRoles.isEmpty,host.window.attachedSheet === self,
                      selected.allSatisfy({ old in fresh.rows.contains { $0.link == old.link && $0.kind == old.kind && $0.root == old.root } }) else {
                    throw ProjectCreation.Issue(L("Состояние изменилось. Открой окно переноса заново.", "State changed. Reopen the import window."))
                }
                let ids = Set(selected.map(\.link.source))
                let updated = try fresh.merging(into:host.workspace,selected:ids)
                try host.commitHistory(updated)
                busy = false
                dismiss()
                host.show(.overview)
            } catch {
                busy = false
                detail.stringValue = error.localizedDescription
                choices.forEach { $0.1.isEnabled = true }
                select.isEnabled = true
                change()
            }
        }
    }
    @objc func dismiss() { if !busy { sheetParent?.endSheet(self) } }
    override func cancelOperation(_ sender:Any?) { dismiss() }
}

extension Host {
    func importHistory() {
        guard window.attachedSheet == nil,changingRoles.isEmpty else { return }
        if examples { switchSpace() }
        let env = runtime.environment, before = workspace
        Task { @MainActor in
            do {
                let list = try await Task.detached(priority:.userInitiated) {
                    try ImportCatalog(store:HistoryStore(env),workspace:before)
                }.value
                guard !examples,window.attachedSheet == nil else { return }
                window.beginSheet(ImportPanel(self,catalog:list),completionHandler:nil)
            } catch { info(error.localizedDescription) }
        }
    }
}
