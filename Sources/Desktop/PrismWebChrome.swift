import AppKit

// Flat, monochrome controls for the canvas browser toolbar. Classic browser
// chrome stays in Browser.swift and keeps its existing appearance.
@MainActor
final class PrismWebZoomControl: Surface {
    var onStep: ((Int) -> Void)?
    var onSelect: ((CGFloat) -> Void)?

    private var out: Tool?
    private var inn: Tool?
    private let label = NSButton(title: "", target: nil, action: nil)
    private let ink: NSColor
    private var zoom: PrismWebZoom
    private var enabled: Bool

    init(style: Paint, zoom: PrismWebZoom, enabled: Bool) {
        ink = isPrism ? PrismChrome.text : style.text
        self.zoom = zoom
        self.enabled = enabled
        super.init(0)
        layer?.backgroundColor = NSColor.clear.cgColor
        label.isBordered = false
        label.imagePosition = .noImage
        label.alignment = .center
        label.focusRingType = .none
        label.toolTip = L("Масштаб страницы", "Page zoom")
        label.target = self
        label.action = #selector(showMenu)
        addSubview(label)

        let tint = isPrism ? PrismChrome.secondary : style.text
        let outTool = Tool("plus", L("Уменьшить масштаб", "Zoom out"), tint, size: 16) { [weak self] in
            self?.onStep?(-1)
        }
        let minus = NSImage(size: CGSize(width: 15, height: 15), flipped: false) { _ in
            NSColor.black.setFill()
            NSRect(x: 2, y: 6.75, width: 11, height: 1.5).fill()
            return true
        }
        minus.isTemplate = true
        outTool.image = minus
        let inTool = Tool("plus", L("Увеличить масштаб", "Zoom in"), tint, size: 16) { [weak self] in
            self?.onStep?(1)
        }
        if isPrism {
            outTool.styleToolbar()
            inTool.styleToolbar()
        }
        addSubview(outTool)
        addSubview(inTool)
        out = outTool
        inn = inTool
        update(zoom, enabled: enabled)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: PrismWebLayout.zoomWidth, height: 29) }

    func update(_ zoom: PrismWebZoom, enabled: Bool) {
        self.zoom = zoom
        self.enabled = enabled
        label.attributedTitle = NSAttributedString(string: zoom.label, attributes: [
            .font: Prism.font(12, .medium),
            .foregroundColor: enabled ? ink : PrismChrome.muted
        ])
        label.isEnabled = enabled
        label.setAccessibilityLabel(L("Масштаб страницы, \(zoom.label)", "Page zoom, \(zoom.label)"))
        out?.isEnabled = enabled && zoom.canDecrease
        inn?.isEnabled = enabled && zoom.canIncrease
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let tool: CGFloat = 28
        out?.frame = CGRect(x: 0, y: (h - tool) / 2, width: tool, height: tool)
        label.frame = CGRect(x: tool, y: (h - 22) / 2, width: max(1, w - tool * 2), height: 22)
        inn?.frame = CGRect(x: w - tool, y: (h - tool) / 2, width: tool, height: tool)
    }

    @objc private func showMenu() {
        guard enabled else { return }
        let menu = NSMenu()
        for level in PrismWebZoom.levels {
            let value = PrismWebZoom(level)
            menu.addItem(Item(value.label, selected: value.percent == zoom.percent) { [weak self] in
                self?.onSelect?(value.value)
            })
        }
        menu.addItem(.separator())
        menu.addItem(Item(L("Уменьшить", "Zoom out"), icon: "minus.circle") { [weak self] in self?.onStep?(-1) })
        menu.addItem(Item(L("Увеличить", "Zoom in"), icon: "plus") { [weak self] in self?.onStep?(1) })
        menu.addItem(Item(L("Сбросить до 100%", "Reset to 100%")) { [weak self] in self?.onSelect?(1) })
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: label.frame.maxY + 2), in: self)
    }
}

@MainActor
final class PrismWebFindBar: Surface, NSTextFieldDelegate {
    let field = NSTextField()
    var onQuery: ((String) -> Void)?
    var onSearch: ((String, Bool) -> Void)?
    var onClose: (() -> Void)?

    private let box = Surface(4)
    private let edge = Surface()
    private let status = NSTextField(labelWithString: "")
    private var back: Tool?
    private var forward: Tool?
    private var close: Tool?
    private var buttons: [Tool] = []
    private var ink = NSColor.labelColor
    private var secondary = NSColor.secondaryLabelColor

    override init(_ radius: CGFloat = 0) {
        super.init(radius)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.usesSingleLineMode = true
        field.placeholderString = L("Поиск на странице", "Find on page")
        field.setAccessibilityLabel(L("Поиск на странице", "Find on page"))
        field.font = Prism.font(12)
        field.delegate = self
        field.target = self
        field.action = #selector(submitField)
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 1
        status.setAccessibilityLabel(L("Результат поиска", "Search result"))
        edge.layer?.backgroundColor = PrismChrome.hair.cgColor
        add(box, status, edge)
        box.add(field)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Поиск на странице", "Find on page"))
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyLook(_ style: Paint, canvas: Bool) {
        let studio = isPrism
        ink = studio ? PrismChrome.text : style.text
        secondary = studio ? PrismChrome.secondary : style.secondary
        layer?.backgroundColor = (studio ? PrismChrome.bar : style.solid).cgColor
        edge.isHidden = !studio
        box.layer?.backgroundColor = (studio ? PrismChrome.control : style.panel).cgColor
        box.layer?.cornerRadius = studio ? PrismChrome.radius : (canvas ? 4 : 9)
        box.layer?.borderWidth = studio ? 1 : 0
        box.layer?.borderColor = PrismChrome.hair.cgColor
        field.textColor = studio ? PrismChrome.text : style.text
        field.font = studio ? Prism.font(13, .medium) : (canvas ? Prism.font(12) : .systemFont(ofSize: 12))
        if studio {
            field.placeholderAttributedString = NSAttributedString(
                string: L("Поиск на странице", "Find on page"),
                attributes: [.font: Prism.font(13, .medium), .foregroundColor: PrismChrome.muted])
        }
        status.textColor = secondary
        status.font = studio ? Prism.font(12, .regular) : .systemFont(ofSize: 11.5)
        buttons.forEach { $0.removeFromSuperview() }
        let tint = studio ? PrismChrome.secondary : style.text
        let size: CGFloat = studio ? 16 : 11
        let previous = Tool("chevron.left", L("Предыдущее совпадение   ⇧↩", "Previous match   ⇧↩"), tint, size: size) { [weak self] in
            self?.fire(backwards: true)
        }
        let next = Tool("chevron.right", L("Следующее совпадение   ↩", "Next match   ↩"), tint, size: size) { [weak self] in
            self?.fire(backwards: false)
        }
        let dismiss = Tool("xmark", L("Закрыть поиск   esc", "Close search   esc"), tint, size: size) { [weak self] in
            self?.onClose?()
        }
        back = previous
        forward = next
        close = dismiss
        buttons = [previous, next, dismiss]
        if studio { buttons.forEach { $0.styleToolbar() } }
        buttons.forEach { addSubview($0) }
        needsLayout = true
    }

    func setStatus(_ text: String?, found: Bool = true) {
        status.stringValue = text ?? ""
        status.textColor = text == nil || !found ? secondary : ink
    }

    func focus() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func isEditing(in window: NSWindow?) -> Bool {
        guard let editor = field.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    @objc private func submitField() {
        fire(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
    }

    private func fire(backwards: Bool) {
        onSearch?(field.stringValue, backwards)
    }

    func controlTextDidChange(_ obj: Notification) {
        onQuery?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            fire(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let button: CGFloat = 28
        let gap: CGFloat = 2
        let y = (h - button) / 2
        let closeX = w - 6 - button
        close?.frame = CGRect(x: closeX, y: y, width: button, height: button)
        let forwardX = closeX - gap - button
        forward?.frame = CGRect(x: forwardX, y: y, width: button, height: button)
        let backX = forwardX - gap - button
        back?.frame = CGRect(x: backX, y: y, width: button, height: button)
        let statusWidth: CGFloat = 74
        status.frame = CGRect(x: backX - 8 - statusWidth, y: (h - 16) / 2,
                              width: statusWidth, height: 16)
        box.frame = CGRect(x: 8, y: 4, width: max(1, status.frame.minX - 6 - 8), height: max(1, h - 8))
        field.frame = CGRect(x: 8, y: max(0, (box.bounds.height - 18) / 2),
                             width: max(1, box.bounds.width - 16), height: 18)
        edge.frame = CGRect(x: 0, y: max(0, h - 1), width: w, height: 1)
    }
}
