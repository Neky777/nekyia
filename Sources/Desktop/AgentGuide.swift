import AppKit

enum AgentGuide {
    static let key = "NEKYIA.agentGuide.v1"
    static let limit = 4096
    static let original: String = {
        let file = Bundle.main.url(forResource:"NEKYIA-SKILL",withExtension:"md") ??
            URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/NEKYIA-SKILL.md")
        return ((try? String(contentsOf:file, encoding:.utf8)) ?? "")
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }()
    static func valid(_ text:String) -> Bool {
        !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            text.utf8.count <= limit && !text.contains("\0")
    }
    static func read(_ defaults: UserDefaults = .standard) -> String {
        guard let text = defaults.string(forKey:key), valid(text) else {return original}
        return text
    }
    @discardableResult static func save(_ text:String, defaults:UserDefaults = .standard) -> Bool {
        guard valid(text) else {return false}
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if value == original { defaults.removeObject(forKey:key) }
        else { defaults.set(value,forKey:key) }
        return true
    }
}

@MainActor
final class AgentGuidePanel: NSPanel, NSTextViewDelegate {
    private let editor = NSTextView()
    private let counter = NSTextField(labelWithString:"")
    private let save = NSButton(title:L("Сохранить","Save"),target:nil,action:nil)
    private var saved = ""
    private var dirty: Bool { editor.string != saved }

    init(paint:Paint) {
        super.init(contentRect:CGRect(x:0,y:0,width:630,height:516),
            styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        title = "NEKYIA Skill"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named:.darkAqua)
        let root = Surface()
        contentView = root
        root.layer?.backgroundColor = paint.solid.cgColor
        let heading = caption(title,20,.semibold,paint.text)
        heading.frame = CGRect(x:24,y:20,width:400,height:28)
        let hint = NSTextField(wrappingLabelWithString:
            L("Общие инструкции для новых запусков агентов. Текст доступен агентам, в том числе через SSH. Не добавляй секреты.",
              "Shared instructions for new agent sessions, including SSH. Keep passwords and keys out of this text."))
        hint.font = Prism.font(12,.regular)
        hint.textColor = paint.secondary
        hint.frame = CGRect(x:24,y:54,width:582,height:45)
        let scroll = NSScrollView(frame:CGRect(x:24,y:101,width:582,height:337))
        scroll.hasVerticalScroller = true
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 10
        scroll.layer?.masksToBounds = true
        scroll.drawsBackground = false
        editor.frame = CGRect(origin:.zero,size:scroll.contentSize)
        editor.textContainer?.containerSize = CGSize(width:scroll.contentSize.width,height:CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.backgroundColor = NSColor(white:0.055,alpha:1)
        editor.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        editor.insertionPointColor = paint.text
        editor.textColor = paint.text
        editor.textContainerInset = NSSize(width:10,height:12)
        editor.string = isSettingsPreview ? AgentGuide.original : AgentGuide.read()
        saved = editor.string
        editor.delegate = self
        editor.setAccessibilityLabel(title)
        scroll.documentView = editor
        initialFirstResponder = editor
        let reset = NSButton(title:L("Вернуть исходный","Restore default"),target:self,action:#selector(restore))
        let cancel = NSButton(title:L("Отмена","Cancel"),target:self,action:#selector(dismiss))
        save.target = self
        save.action = #selector(writeGuide)
        for button in [save,cancel,reset] { SettingsInk.action(button) }
        reset.alignment = .left
        reset.frame = CGRect(x:16,y:458,width:188,height:34)
        cancel.frame = CGRect(x:350,y:458,width:100,height:34)
        save.frame = CGRect(x:468,y:458,width:140,height:34)
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        counter.font = Prism.font(11,.regular)
        counter.alignment = .right
        counter.frame = CGRect(x:395,y:26,width:208,height:20)
        root.add(heading,hint,scroll,reset,cancel,save,counter)
        refresh()
    }
    func textDidChange(_ notification:Notification) { refresh() }
    private func refresh() {
        let text = editor.string
        counter.stringValue = "\(text.utf8.count) / \(AgentGuide.limit) " + L("байт","bytes")
        let ok = AgentGuide.valid(text)
        counter.textColor = ok ? .secondaryLabelColor : .systemOrange
        save.isEnabled = ok && !isSettingsPreview
    }
    private func confirmDiscard() -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Удалить несохранённые изменения?","Discard unsaved changes?")
        alert.informativeText = L("Изменения инструкции агента не сохранены.","Your changes to the agent guide are not saved.")
        alert.addButton(withTitle:L("Отмена","Cancel"))
        let discard = alert.addButton(withTitle:L("Удалить","Discard"))
        discard.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
    @MainActor
    func allowClosingDraft() -> Bool {
        !dirty || confirmDiscard()
    }
    @objc private func restore() {
        guard !dirty || confirmDiscard() else {return}
        editor.string = AgentGuide.original
        editor.scrollToBeginningOfDocument(nil)
        refresh()
    }
    @objc private func writeGuide() {
        guard !isSettingsPreview, AgentGuide.save(editor.string) else { return }
        saved = editor.string
        closePanel()
    }
    @objc private func dismiss() {
        guard allowClosingDraft() else {return}
        closePanel()
    }
    private func closePanel() { sheetParent?.endSheet(self) }
    override func cancelOperation(_ sender:Any?) { dismiss() }
    override func performClose(_ sender:Any?) { dismiss() }
}
