import AppKit

/// Keep native button tracking, keyboard equivalents and accessibility in sheets.
final class FlowButton: NSButton {
    enum Role { case primary, secondary, quiet }
    private let role: Role
    init(_ title: String = "", _ role: Role = .quiet) {
        self.role = role
        super.init(frame: .zero)
        self.title = title
        if usesPrismSettings {
            isBordered = false
            font = Prism.font(13,.medium)
            addTrackingArea(NSTrackingArea(rect:.zero, options:[.inVisibleRect,.mouseEnteredAndExited,.activeInKeyWindow], owner:self))
        } else { bezelStyle = .rounded }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func mouseEntered(with event:NSEvent) { needsDisplay = true }
    override func mouseExited(with event:NSEvent) { needsDisplay = true }
    override func draw(_ dirtyRect:NSRect) {
        guard usesPrismSettings else { super.draw(dirtyRect); return }
        let hover = isEnabled && (window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream,from:nil)) } ?? false)
        let pressed = isHighlighted && isEnabled
        let solid = role == .primary && isEnabled
        let fill:NSColor
        if solid { fill = pressed ? PrismChrome.primary : hover ? .white : PrismChrome.text }
        else if pressed { fill = PrismChrome.pressed }
        else if hover { fill = role == .quiet ? PrismChrome.hover : PrismChrome.chosen }
        else { fill = role == .quiet ? .clear : PrismChrome.control }
        if role != .quiet || hover || pressed {
            fill.setFill()
            NSBezierPath(roundedRect:bounds,xRadius:PrismChrome.radius,yRadius:PrismChrome.radius).fill()
        }
        let ink:NSColor = !isEnabled ? PrismChrome.muted : solid ? PrismChrome.bar :
            (hover || role != .quiet ? PrismChrome.text : PrismChrome.primary)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = .center
        let attrs:[NSAttributedString.Key:Any] = [.font:font ?? Prism.font(13),.foregroundColor:ink,.paragraphStyle:style]
        let text = (imagePosition == .imageOnly ? "" : title) as NSString
        let size = text.size(withAttributes:attrs)
        let icon = imagePosition != .noImage ? image : nil
        let space:CGFloat = icon == nil ? 0 : (text.length == 0 ? 16 : 22)
        let width = max(0,bounds.width - space - 8)
        let left = bounds.midX - (min(width,size.width) + space)/2
        if let icon {
            let x = imagePosition == .imageTrailing ? bounds.width-left-16 : left
            let area = CGRect(x:round(x),y:bounds.midY-8,width:16,height:16)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo:nil)
            icon.draw(in:area)
            ink.setFill()
            area.fill(using:.sourceIn)
            NSGraphicsContext.current?.cgContext.endTransparencyLayer()
            NSGraphicsContext.restoreGraphicsState()
        }
        guard text.length > 0 else {return}
        let offset = imagePosition == .imageTrailing ? 0 : space
        text.draw(in:CGRect(x:4+offset,y:floor(bounds.midY-size.height/2),width:width,height:size.height+1),withAttributes:attrs)
    }
}

@MainActor enum FlowInk {
    static func menu(_ menu:NSPopUpButton) {
        guard usesPrismSettings else {return}
        SettingsInk.menu(menu)
        menu.alignment = .left
        menu.cell?.lineBreakMode = .byTruncatingTail
    }
    static func field(_ input:NSTextField) {
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.usesSingleLineMode = true
        input.font = Prism.font(16,.medium)
        input.textColor = PrismChrome.text
    }
    static func permissions(_ picker:NSSegmentedControl) {
        SettingsInk.segments(picker)
        picker.setLabel(L("Только управление", "Coordinate Only"),forSegment:0)
        picker.setLabel(L("Может писать код", "Can Edit Code"),forSegment:1)
        for (index,mode) in LeaderMode.allCases.enumerated() {picker.setToolTip(mode.detail,forSegment:index)}
        picker.setAccessibilityLabel(L("Права оркестратора", "Orchestrator Permissions"))
    }
    static func empty(_ view:Surface, host:Host, overview:Bool, mark:NSImage?) {
        let image = NSImageView(frame:CGRect(x:189,y:1,width:42,height:39))
        image.image = overview ? mark : glyph("pin",size:24)
        image.contentTintColor = PrismChrome.primary
        let title = caption(overview ? L("Первый проект", "First Project") : L("На столе пока нет окон", "No windows on the Desk yet"),17,.semibold,PrismChrome.text)
        let detail = caption(overview ? L("Создай проект или открой папку с кодом.", "Create a project or open a code folder.") : L("Закрепи нужные терминалы из разных проектов.", "Pin the terminals you need from different projects."),12,.regular,SettingsInk.secondary)
        for (i,label) in [title,detail].enumerated() {
            label.frame = CGRect(x:0,y:53+i*28,width:420,height:24)
            label.alignment = .center
        }
        let add = FlowButton(overview ? L("Новый проект", "New Project") : L("Перейти в обзор", "Go to Overview"),.secondary)
        add.frame = CGRect(x:55,y:122,width:150,height:32)
        add.toolTip = overview ? L("Новый проект   ⌘N", "New project   ⌘N") : L("Обзор   ⌘1", "Overview   ⌘1")
        add.target = host
        add.action = overview ? #selector(Host.newProject) : #selector(Host.showOverview)
        view.add(image,title,detail,add)
        if !overview {
            let choose = FlowButton(L("Выбрать терминалы…", "Choose terminals…"),.primary)
            choose.frame = CGRect(x:215,y:122,width:182,height:32)
            choose.target = host
            choose.action = #selector(Host.chooseDeskTerminals(_:))
            view.add(choose)
        } else {
            let open = FlowButton(L("Открыть папку…", "Open Folder…"))
            open.frame = CGRect(x:215,y:122,width:150,height:32)
            open.target = host
            open.action = #selector(Host.openFolder)
            view.add(open)
        }
    }
}

/// A short edit can live inside a team sheet. Invalid input stays editable.
final class FlowPrompt: NSPanel, NSTextFieldDelegate {
    let input = NSTextField()
    let submit = FlowButton("",.primary)
    private let hint = caption("",12,.regular,SettingsInk.secondary)
    private let instruction:String
    private let validate:(String)->String?
    private var value:String { input.stringValue.trimmingCharacters(in:.whitespacesAndNewlines) }

    init(_ heading:String, value:String, action:String, placeholder:String, instruction:String = "",
         validate:@escaping (String)->String? = { $0.isEmpty ? L("Введи название", "Enter a name") : nil }) {
        self.instruction = instruction
        self.validate = validate
        super.init(contentRect:CGRect(x:0,y:0,width:464,height:206),
                   styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        title = heading
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named:.darkAqua)
        isReleasedWhenClosed = false
        backgroundColor = PrismChrome.bar
        let body = Surface()
        contentView = body
        let title = caption(heading,17,.semibold,PrismChrome.text)
        title.frame = CGRect(x:24,y:21,width:416,height:25)
        FlowInk.field(input)
        input.frame = CGRect(x:24,y:63,width:416,height:28)
        input.placeholderString = placeholder
        input.setAccessibilityLabel(placeholder)
        input.stringValue = value
        input.delegate = self
        initialFirstResponder = input
        let line = Surface()
        line.frame = CGRect(x:24,y:93,width:416,height:1)
        line.layer?.backgroundColor = PrismChrome.hair.cgColor
        hint.frame = CGRect(x:24,y:104,width:416,height:34)
        hint.usesSingleLineMode = false
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping
        let cancel = FlowButton(L("Отмена", "Cancel"))
        cancel.target = self
        cancel.action = #selector(cancelOperation(_:))
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = CGRect(x:229,y:150,width:90,height:32)
        submit.title = action
        submit.target = self
        submit.action = #selector(accept)
        submit.frame = CGRect(x:328,y:150,width:112,height:32)
        submit.keyEquivalent = "\r"
        body.add(title,input,line,hint,cancel,submit)
        refresh()
    }
    private func refresh() {
        let invalid = validate(value)
        submit.isEnabled = invalid == nil
        let issue = input.stringValue.isEmpty ? nil : invalid
        hint.stringValue = issue ?? instruction
        hint.setAccessibilityLabel(hint.stringValue)
        hint.textColor = issue != nil ? PrismChrome.text : SettingsInk.secondary
    }
    func controlTextDidChange(_ obj:Notification) {refresh()}
    override func cancelOperation(_ sender:Any?) {sheetParent?.endSheet(self,returnCode:.cancel)}
    @objc private func accept() {
        refresh()
        if submit.isEnabled {sheetParent?.endSheet(self,returnCode:.OK)}
    }
    func present(in parent:NSWindow, apply:@escaping(String)->Void) {
        guard parent.attachedSheet == nil else {return}
        parent.beginSheet(self) { response in
            if response == .OK {apply(self.value)}
        }
    }
}
