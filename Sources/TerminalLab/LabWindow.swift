import AppKit
import LabTerm
import UniformTypeIdentifiers

enum Scene: Equatable {
    case shells
    case history
    case run(Int, slow: Bool)

    var title: String {
        switch self {
        case .shells: return "Terminal Lab"
        case .history: return "100 000 строк"
        case .run(let n, let slow): return slow ? "Вставка 256 КБ" : "Замер · \(n) PTY"
        }
    }
}

final class LabWindow: NSWindow {
    var focusAction: (() -> Void)?
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(responder)
        if ok { focusAction?() }
        return ok
    }
}

final class Workspace: Canvas {
    let desk = Desk()
    private let background = NSVisualEffectView()
    private let badge = label("NEKYIA", 14, .bold)
    private let subtitle = label("", 14, .medium, Ink.muted)
    private let status = label("", 12, .medium, Ink.muted)
    private let glass = NSGlassEffectView()
    let renderer = NSSegmentedControl(labels: ["Metal", "Core Graphics"], trackingMode: .selectOne, target: nil, action: nil)
    let count = NSSegmentedControl(labels: ["1", "5", "10", "20"], trackingMode: .selectOne, target: nil, action: nil)
    let primary = NSButton(title: "Замер", target: nil, action: nil)
    let secondary = NSButton(title: "История", target: nil, action: nil)
    let extra = NSButton(title: "Вставка", target: nil, action: nil)
    let motion = NSPopUpButton(frame: .zero, pullsDown: false)
    let hiddenMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let add: NSButton
    let arrange: NSButton
    let scene: Scene

    init(scene: Scene, host: LabController) {
        self.scene = scene
        add = symbol("plus", tip: "Открыть zsh   ⌘T", target: host, action: #selector(host.addShell))
        arrange = symbol("rectangle.3.group", tip: "Расставить все окна   ⌘0", target: host, action: #selector(host.arrange))
        super.init(frame: .zero)
        wantsLayer = true
        background.material = .underWindowBackground
        background.blendingMode = .behindWindow
        background.state = .active
        addSubview(background)
        subtitle.stringValue = scene.title
        renderer.segmentStyle = .rounded
        renderer.toolTip = "Изменить отрисовку в этом окне"
        renderer.target = host
        renderer.action = #selector(host.changeRenderer)
        renderer.controlSize = .regular
        count.selectedSegment = 1
        count.toolTip = "Количество тестовых терминалов"
        count.segmentStyle = .rounded
        let panel = Canvas()
        glass.cornerRadius = 17
        glass.contentView = panel
        panel.addSubview(renderer)
        primary.target = host
        primary.action = #selector(host.runTest)
        primary.bezelStyle = .rounded
        primary.imagePosition = .imageLeading
        primary.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        primary.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        primary.toolTip = "Запустить замер в отдельном окне"
        extra.target = host
        extra.action = #selector(host.slowPaste)
        extra.toolTip = "Вставить 256 КБ в медленный PTY во время набора в соседнем"
        secondary.title = "100 000 строк"
        secondary.target = host
        secondary.action = #selector(host.history)
        secondary.toolTip = "Открыть буфер для проверки прокрутки и поиска"
        for button in [extra, secondary] {
            button.bezelStyle = .accessoryBarAction
            button.font = .systemFont(ofSize: 12, weight: .medium)
        }
        motion.addItems(withTitles: ["Сразу", "Плавно", "Мягче"])
        motion.setAccessibilityLabel("Движение курсора и прокрутки")
        motion.target = host
        motion.action = #selector(host.changeMotion(_:))
        motion.controlSize = .regular
        hiddenMenu.target = host
        hiddenMenu.action = #selector(host.restore(_:))
        hiddenMenu.controlSize = .small
        hiddenMenu.isHidden = true
        status.lineBreakMode = .byTruncatingTail
        [badge, subtitle, desk, glass, count, primary, secondary, extra, status, add, arrange, motion, hiddenMenu].forEach { addSubview($0) }
        if scene != .shells {
            [count, extra, add, arrange].forEach { $0.isHidden = true }
            secondary.isHidden = true
            primary.isHidden = true
            if case .run = scene {
                motion.isHidden = true
                renderer.isEnabled = false
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }

    func message(_ text: String, error: Bool = false) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = error ? .systemOrange : Ink.muted
    }
    func shellState() {
        hiddenMenu.removeAllItems()
        let hidden = desk.parked
        if !hidden.isEmpty {
            hiddenMenu.addItem(withTitle: "Скрыто · \(hidden.count)")
            for pane in hidden {
                let item = NSMenuItem(title: pane.title, action: nil, keyEquivalent: "")
                item.tag = pane.index
                hiddenMenu.menu?.addItem(item)
            }
        }
        hiddenMenu.isHidden = hidden.isEmpty
        add.isEnabled = desk.all.count < 20
        message("Локально   ·   \(desk.all.count) zsh     /     ⠿  Перетащить     ·     Двойной клик по заголовку — развернуть")
        needsLayout = true
    }
    func showResult(_ report: Report, host: LabController) {
        message(report.summary, error: !report.comparable)
        renderer.isEnabled = true
        primary.title = "Повторить"
        primary.isHidden = false
        secondary.title = "Сохранить JSON"
        secondary.action = #selector(host.save)
        secondary.toolTip = "Сохранить результат измерения"
        secondary.isHidden = false
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        background.frame = bounds
        badge.frame = CGRect(x: 86, y: 17, width: 62, height: 20)
        subtitle.frame = CGRect(x: 152, y: 17, width: 155, height: 20)
        desk.frame = CGRect(x: 10, y: 53, width: w-20, height: h-99)
        let shell = scene == .shells
        let last = w - 15
        primary.frame = CGRect(x: last-115, y: 10, width: 115, height: 33)
        count.frame = CGRect(x: last-287, y: 11, width: 164, height: 32)
        let glassEnd = shell ? last-305 : last - (primary.isHidden ? 0 : 129)
        glass.frame = CGRect(x: glassEnd-200, y: 9, width: 200, height: 35)
        motion.frame = CGRect(x: glassEnd-316, y: 11, width: 108, height: 32)
        renderer.frame = CGRect(x: 3, y: 2, width: 194, height: 31)
        add.frame = CGRect(x: 340, y: 12, width: 32, height: 29)
        arrange.frame = CGRect(x: 302, y: 12, width: 32, height: 29)
        if shell {
            secondary.frame = CGRect(x: last-119, y: h-35, width: 118, height: 24)
            extra.frame = CGRect(x: last-207, y: h-35, width: 80, height: 24)
        } else {
            secondary.frame = CGRect(x: last-138, y: h-35, width: 138, height: 24)
        }
        hiddenMenu.frame = CGRect(x: 12, y: h-36, width: 115, height: 26)
        let x: CGFloat = hiddenMenu.isHidden ? 17 : 137
        status.frame = CGRect(x: x, y: h-32, width: w-x-(shell ? 229 : 168), height: 18)
    }
}
