import AppKit

// MARK: - Wire models and formatting

private struct NotesEntry: Equatable, Decodable {
    let id: String
    let title: String
    let revision: String
    let snippet: String
}

private struct NotesVersion: Equatable, Decodable {
    let revision: String
    let time: TimeInterval
    let actor: String
}

private struct NotesDocument: Equatable, Decodable {
    let id: String
    let title: String
    let revision: String
    let text: String
}

private final class NotesResultButton: NSButton {
    let entry: NotesEntry
    private let paint: Paint
    private let selected: Bool
    private var hovered = false

    init(entry: NotesEntry, index: Int, paint: Paint, selected: Bool) {
        self.entry = entry
        self.paint = paint
        self.selected = selected
        super.init(frame: .zero)
        tag = index
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        setAccessibilityRole(.button)
        let snippet = entry.snippet.isEmpty ? L("Без текста", "No text") : entry.snippet
        setAccessibilityLabel("\(entry.title). \(snippet)")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width
        let height = bounds.height
        let alpha: CGFloat = isEnabled ? 1 : 0.42
        let card = bounds.insetBy(dx: 3, dy: 2)
        if selected || (hovered && isEnabled) {
            let shape = NSBezierPath(roundedRect: card, xRadius: 8, yRadius: 8)
            (selected ? NSColor(white: 0.115, alpha: 1) : NSColor(white: 0.075, alpha: 1)).setFill()
            shape.fill()
            if selected {
                paint.text.withAlphaComponent(0.13).setStroke()
                shape.lineWidth = 1
                shape.stroke()
                let stripe = NSBezierPath(roundedRect: CGRect(x: card.minX + 5, y: card.minY + 15, width: 2, height: max(0, card.height - 30)), xRadius: 1, yRadius: 1)
                paint.accent.withAlphaComponent(alpha).setFill()
                stripe.fill()
            }
        }

        let left: CGFloat = selected ? 15 : 12
        let right: CGFloat = 12
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingTail
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: Prism.font(13, .medium),
            .foregroundColor: paint.text.withAlphaComponent(0.96 * alpha),
            .paragraphStyle: titleStyle
        ]
        let titleRect = CGRect(x: left, y: 8, width: max(0, width - left - right), height: 18)
        (entry.title as NSString).draw(in: titleRect, withAttributes: titleAttributes)

        let snippetStyle = NSMutableParagraphStyle()
        snippetStyle.lineBreakMode = .byTruncatingTail
        snippetStyle.lineSpacing = 1
        let snippetText = entry.snippet.isEmpty ? L("Без текста", "No text") : entry.snippet
        let snippetAttributes: [NSAttributedString.Key: Any] = [
            .font: Prism.font(11.5, .regular),
            .foregroundColor: paint.secondary.withAlphaComponent(0.94 * alpha),
            .paragraphStyle: snippetStyle
        ]
        let snippetRect = CGRect(x: left, y: 28, width: max(0, width - left - right), height: 31)
        (snippetText as NSString).draw(with: snippetRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: snippetAttributes)

        SettingsInk.line.withAlphaComponent(0.55).setFill()
        CGRect(x: 12, y: height - 1, width: max(0, width - 24), height: 1).fill()
    }
}

/// The editable draft stays in its own buffer while the user inspects history.
/// Every mutation carries the revision originally loaded in the editor.
@MainActor
final class ProjectNotesPanel: NSPanel, NSTextViewDelegate, NSTextFieldDelegate {
    private struct Page: Decodable { let notes:[NotesEntry] }
    private struct History: Decodable { let versions:[NotesVersion] }
    private let channel: ProjectChannel
    private let ink: Paint
    private let root = Surface()
    private let search = NSSearchField()
    private let scope = NSSegmentedControl(labels:[L("Заметки","Notes"),L("Архив","Archive")],
                                           trackingMode:.selectOne, target:nil, action:nil)
    private let list = Scroller()
    private let name = NSTextField()
    private let slug = NSTextField()
    private let editor = NSTextView()
    private let notice = caption("",12,.regular,SettingsInk.secondary)
    private let versions = NSPopUpButton()
    private let previous = NSButton(), next = NSButton(), create = NSButton()
    private let save = NSButton(), archive = NSButton(), history = NSButton()
    private let restore = NSButton(), closeButton = NSButton(), reload = NSButton()
    private var head:NotesDocument?
    private var preview:NotesDocument?
    private var draft:(title:String, body:String)?
    private var entries = [NotesEntry]()
    private var offset = 0
    private var browsingArchive = false
    private var working = false
    private var slugChanged = false
    private var query = ""
    private var dirty:Bool {
        let title = draft?.title ?? name.stringValue
        let text = draft?.body ?? editor.string
        return title != (head?.title ?? "") || text != (head?.text ?? "") ||
              (head == nil && !slug.stringValue.isEmpty)
    }
    override var canBecomeKey: Bool {true}
    init(target:ProjectChannel, paint:Paint) {
        channel = target
        ink = paint
        super.init(contentRect:NSRect(x:0,y:0,width:824,height:552),
                   styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        contentView = root
        title = L("Знания проекта","Project Knowledge")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named:.darkAqua)
        backgroundColor = usesPrismSettings ? .black : paint.solid
        let heading = caption(title,19,.semibold,paint.text)
        let project = caption(channel.title,13,.regular,paint.secondary)
        heading.frame = CGRect(x:24,y:17,width:250,height:28)
        project.frame = CGRect(x:284,y:21,width:323,height:23)
        project.toolTip = channel.root
        root.add(heading,project)
        SettingsInk.rule(root,y:60,width:824)
        let divider = Surface()
        divider.frame = CGRect(x:272,y:61,width:1,height:435)
        divider.layer?.backgroundColor = SettingsInk.line.cgColor
        root.add(divider)
        func button(_ view:NSButton, _ label:String, _ action:Selector,
                    _ x:CGFloat, _ y:CGFloat, _ w:CGFloat) {
            view.title = label
            view.target = self
            view.action = action
            SettingsInk.action(view)
            view.frame = CGRect(x:x,y:y,width:w,height:30)
            view.setAccessibilityLabel(label)
            root.add(view)
        }
        button(create,L("+ Новая заметка","+ New Note"),#selector(newNote),623,16,176)
        search.placeholderString = L("Поиск по тексту","Search notes")
        search.setAccessibilityLabel(search.placeholderString)
        search.frame = CGRect(x:19,y:76,width:233,height:26)
        search.target = self
        search.action = #selector(findNotes)
        search.sendsWholeSearchString = true
        scope.selectedSegment = 0
        scope.frame = CGRect(x:19,y:111,width:234,height:28)
        scope.segmentDistribution = .fillEqually
        scope.target = self
        scope.action = #selector(changeScope)
        SettingsInk.segments(scope)
        list.frame = CGRect(x:9,y:149,width:253,height:303)
        root.add(search,scope,list)
        button(previous,L("Назад","Previous"),#selector(pageBack),16,457,70)
        button(next,L("Дальше","Next"),#selector(pageForward),166,457,80)
        button(reload,L("Обновить","Refresh"),#selector(findNotes),88,457,75)
        for (field, label, y, size) in [(name,L("Заголовок","Title"),77,18),(slug,L("Имя файла","File name"),112,12)] {
            field.placeholderString = label
            field.setAccessibilityLabel(label)
            field.frame = CGRect(x:296,y:CGFloat(y),width:501,height:28)
            field.font = Prism.font(CGFloat(size),field === name ? .semibold : .regular)
            field.textColor = field === name ? paint.text : paint.secondary
            field.isBordered = false
            field.drawsBackground = false
            field.usesSingleLineMode = true
            field.delegate = self
            root.add(field)
        }
        slug.toolTip = ".nekyia/knowledge/<id>.md"
        let scroll = NSScrollView(frame:CGRect(x:293,y:149,width:505,height:293))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        editor.frame = NSRect(origin:.zero,size:scroll.contentSize)
        editor.isRichText = false
        editor.font = Prism.font(13,.regular)
        editor.textColor = paint.text
        editor.drawsBackground = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width:0,height:6)
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.setAccessibilityLabel(L("Текст заметки","Note text"))
        editor.delegate = self
        scroll.documentView = editor
        root.add(scroll)
        button(history,L("История","History"),#selector(loadHistory),293,457,83)
        versions.frame = CGRect(x:386,y:457,width:265,height:29)
        versions.target = self
        versions.action = #selector(selectVersion)
        SettingsInk.menu(versions)
        root.add(versions)
        button(archive,L("В архив","Archive"),#selector(archiveNote),665,457,131)
        button(restore,L("Восстановить","Restore"),#selector(restoreNote),658,457,138)
        SettingsInk.rule(root,y:496,width:824)
        notice.frame = CGRect(x:23,y:514,width:547,height:25)
        root.add(notice)
        button(closeButton,L("Закрыть","Close"),#selector(done),575,508,95)
        button(save,L("Сохранить","Save"),#selector(saveNote),675,508,121)
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        initialFirstResponder = search
        show(nil)
        findNotes()
    }

    private func status(_ text:String, warning:Bool = false) {
        notice.stringValue = text
        notice.toolTip = text
        notice.textColor = warning ? .systemOrange : ink.secondary
    }
    private func controls() {
        let idle = !working
        let editable = idle && !browsingArchive && preview == nil
        scope.isEnabled = idle
        search.isEnabled = idle
        reload.isEnabled = idle
        previous.isEnabled = idle && offset > 0
        next.isEnabled = idle && entries.count == 8 && offset < 120
        name.isEditable = editable
        slug.isEditable = editable && head == nil
        editor.isEditable = editable
        editor.isSelectable = true
        save.isEnabled = editable && dirty
        create.isEnabled = idle
        closeButton.isEnabled = idle
        versions.isHidden = versions.numberOfItems == 0
        versions.isEnabled = idle
        history.isEnabled = idle && head != nil
        archive.isHidden = browsingArchive || preview != nil
        archive.isEnabled = idle && head != nil && !dirty
        restore.isHidden = !browsingArchive && preview == nil
        restore.isEnabled = idle && head != nil && !dirty
    }
    private func performRequest(_ job:@escaping @MainActor () async throws -> Void) {
        guard !working else {return}
        working = true
        controls()
        status(L("Загружаю…","Loading…"))
        Task {
            defer { working = false; controls() }
            do {
                try await job()
            } catch {
                let message = error.localizedDescription
                if message.contains("revision conflict") {
                    status(L("Версия изменилась. Проверь историю. Черновик сохранён в окне.",
                             "Version changed. Check history. Your draft is still here."),warning:true)
                } else {status(message,warning:true)}
            }
        }
    }
    private func fetch<T:Decodable>(_ fields:[String:Any]) async throws -> T {
        let response = try await channel.call(fields)
        return try JSONDecoder().decode(T.self, from:JSONSerialization.data(withJSONObject:response))
    }
    private func updateList(to page:Int, query:String) async throws {
        let response:Page = try await fetch(["op":"search","query":query,"offset":page,"archived":browsingArchive])
        self.query = query
        offset = page
        entries = response.notes
        renderList()
        status(entries.isEmpty ? L("Заметок нет","No notes found") :
               L("Заметки доступны агентам по запросу.","Agents can look up these notes on demand."))
    }
    private func renderList() {
        list.document.clear()
        list.document.frame = CGRect(x:0,y:0,width:250,height:max(303,entries.count*65))
        for (i,item) in entries.enumerated() {
            let row = NotesResultButton(entry:item,index:i,paint:ink,selected:item.id == head?.id)
            row.frame = CGRect(x:0,y:i*65,width:249,height:65)
            row.target = self
            row.action = #selector(selectNote(_:))
            row.toolTip = item.title
            list.document.add(row)
        }
        list.document.scroll(.zero)
    }
    private func confirm(_ question:String,_ action:String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.addButton(withTitle:L("Отмена","Cancel"))
        alert.addButton(withTitle:action).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
    private func discardAllowed() -> Bool {
        !dirty || confirm(L("Удалить несохранённые изменения?","Discard unsaved changes?"),L("Удалить","Discard"))
    }
    private func display(title:String, text:String) {
        name.stringValue = title
        editor.string = text
        editor.undoManager?.removeAllActions(withTarget:editor)
        editor.scrollRangeToVisible(NSRange(location:0,length:0))
    }
    private func show(_ note:NotesDocument?) {
        head = note
        preview = nil
        draft = nil
        versions.removeAllItems()
        slugChanged = false
        slug.stringValue = note?.id ?? ""
        display(title:note?.title ?? "",text:note?.text ?? "")
        renderList()
        controls()
    }
    @objc private func findNotes() {
        performRequest { try await self.updateList(to:0,query:self.search.stringValue) }
    }
    @objc private func pageBack() {
        performRequest { try await self.updateList(to:max(0,self.offset-8),query:self.query) }
    }
    @objc private func pageForward() {
        performRequest { try await self.updateList(to:self.offset+8,query:self.query) }
    }
    @objc private func changeScope() {
        guard discardAllowed() else { scope.selectedSegment = browsingArchive ? 1 : 0; return }
        browsingArchive = scope.selectedSegment == 1
        entries = []
        show(nil)
        findNotes()
    }
    @objc private func selectNote(_ sender:NotesResultButton) {
        guard !working, discardAllowed() else {return}
        performRequest {
            let note:NotesDocument = try await self.fetch(["op":"read_note","id":sender.entry.id])
            self.show(note)
            self.status(".nekyia/knowledge/" + note.id + ".md")
        }
    }
    @objc private func newNote() {
        guard discardAllowed() else {return}
        let wasArchived = browsingArchive
        browsingArchive = false
        scope.selectedSegment = 0
        if wasArchived {entries = []}
        show(nil)
        status(L("Не сохраняй ключи и пароли.","Keep keys and passwords out of notes."))
        makeFirstResponder(name)
        if wasArchived {findNotes()}
    }
    func controlTextDidChange(_ obj:Notification) {
        if let field = obj.object as? NSTextField {
            if field === slug {slugChanged = true}
            if field === name && head == nil && !slugChanged {
                let latin = name.stringValue.applyingTransform(.toLatin, reverse:false) ?? name.stringValue
                let plain = latin.folding(options:.diacriticInsensitive, locale:Locale(identifier:"en_US_POSIX"))
                let value = plain.lowercased().replacingOccurrences(of:"[^a-z0-9]+",with:"-",options:.regularExpression)
                slug.stringValue = String(value.prefix(64)).trimmingCharacters(in:CharacterSet(charactersIn:"-"))
            }
        }
        controls()
    }
    func textDidChange(_ notification:Notification) { controls() }
    @objc private func saveNote() {
        makeFirstResponder(nil)
        let id = slug.stringValue
        let title = name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let body = editor.string
        guard id.range(of:"^[a-z0-9][a-z0-9_-]{0,63}$",options:.regularExpression) != nil else {
            status(L("Имя файла · 1–64 символа a–z, 0–9, _ или -","File name · 1–64 characters a–z, 0–9, _ or -"),warning:true)
            return
        }
        guard !title.isEmpty, title.utf8.count <= 128, body.utf8.count <= 16384 else {
            status(L("Нужен заголовок до 128 байт и текст до 16 КБ.","Use a title of 1–128 bytes and a body of up to 16 KiB."),warning:true)
            return
        }
        let request:[String:Any] = ["op":"save_note","id":id,"title":title,"text":body,"expected":head?.revision ?? ""]
        performRequest {
            let note:NotesDocument = try await self.fetch(request)
            self.show(note)
            self.search.stringValue = ""
            try await self.updateList(to:0,query:"")
            self.status(L("Заметка сохранена.","Note saved."))
        }
    }
    @objc private func archiveNote() {
        guard let head, !dirty, confirm(L("Перенести заметку в архив?","Archive this note?"),L("В архив","Archive")) else {return}
        performRequest {
            _ = try await self.channel.call(["op":"archive_note","id":head.id,"expected":head.revision])
            self.show(nil)
            try await self.updateList(to:0,query:self.query)
            self.status(L("Заметка в архиве.","Note archived."))
        }
    }
    private func backToDraft() {
        if let draft { display(title:draft.title,text:draft.body) }
        draft = nil
        preview = nil
        versions.selectItem(at:0)
        controls()
    }
    @objc private func loadHistory() {
        guard let head else {return}
        performRequest {
            let rows:History = try await self.fetch(["op":"history","id":head.id])
            self.backToDraft()
            self.versions.removeAllItems()
            self.versions.addItem(withTitle:L("В редакторе","In the editor"))
            for v in rows.versions {
                let stamp = Date(timeIntervalSince1970:v.time).formatted(date:.abbreviated,time:.shortened)
                let label = "\(stamp) · \(v.actor.prefix(8)) · \(v.revision.prefix(5))"
                let item = NSMenuItem(title:label,action:nil,keyEquivalent:"")
                item.representedObject = v.revision
                item.toolTip = v.actor + " · " + v.revision
                self.versions.menu?.addItem(item)
            }
            self.status(L("Выбери версию для просмотра.","Select a revision to preview."))
        }
    }
    @objc private func selectVersion() {
        guard let head, let revision = versions.selectedItem?.representedObject as? String else {
            backToDraft()
            status("")
            return
        }
        performRequest {
            do {
                let selected:NotesDocument = try await self.fetch(["op":"read_note","id":head.id,"revision":revision])
                if self.draft == nil { self.draft = (self.name.stringValue,self.editor.string) }
                self.preview = selected
                self.display(title:selected.title,text:selected.text)
                self.status(self.dirty ? L("Вернись в редактор, чтобы продолжить работу с черновиком.",
                                           "Return to the editor to continue your draft.") :
                                        L("Просмотр предыдущей версии.","Revision preview."))
            } catch {
                self.backToDraft()
                throw error
            }
        }
    }
    @objc private func restoreNote() {
        guard let head, !dirty, let version = preview ?? (browsingArchive ? head : nil),
              confirm(L("Восстановить эту версию?","Restore this revision?"),L("Восстановить","Restore")) else {return}
        performRequest {
            let note:NotesDocument = try await self.fetch(["op":"restore_note","id":head.id,
                                                          "expected":head.revision,"revision":version.revision])
            self.browsingArchive = false
            self.scope.selectedSegment = 0
            self.search.stringValue = ""
            self.entries.removeAll()
            self.show(note)
            try await self.updateList(to:0,query:"")
            self.status(L("Версия восстановлена.","Revision restored."))
        }
    }
    @objc private func done() {
        guard !working, discardAllowed() else {return}
        sheetParent?.endSheet(self)
    }
    @MainActor
    func allowClosingDraft() -> Bool {
        guard !working else {return false}
        return discardAllowed()
    }
    override func cancelOperation(_ sender:Any?) {done()}
    override func performClose(_ sender:Any?) {done()}
}
