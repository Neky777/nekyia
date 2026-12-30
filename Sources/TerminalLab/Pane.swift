import WorkspaceKit
import AppKit
import LabTerm

enum Ink {
    static let terminal = NSColor(srgbRed: 0.066, green: 0.071, blue: 0.080, alpha: 1)
    static let chrome = NSColor(srgbRed: 0.105, green: 0.112, blue: 0.124, alpha: 1)
    static let label = NSColor(white: 0.94, alpha: 1)
    static let muted = NSColor(white: 0.69, alpha: 1)
    static let mint = NSColor(srgbRed: 0.51, green: 0.86, blue: 0.72, alpha: 1)
}

@MainActor
func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = Ink.label) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.maximumNumberOfLines = 1
    return field
}

@MainActor
func symbol(_ name: String, tip: String, target: AnyObject, action: Selector) -> NSButton {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: tip) ?? NSImage()
    let button = NSButton(image: image, target: target, action: action)
    button.isBordered = false
    button.contentTintColor = Ink.muted
    button.toolTip = tip
    button.imageScaling = .scaleProportionallyDown
    button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
    return button
}

class Canvas: NSView {
    override var isFlipped: Bool { true }
}

final class Grip: NSView {
    var drag: ((CGPoint?) -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        Ink.muted.setFill()
        for i in 0..<6 {
            NSBezierPath(ovalIn: NSRect(x: CGFloat(8 + 5*(i%2)), y: CGFloat(8 + 5*(i/2)), width: 2.4, height: 2.4)).fill()
        }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { NSCursor.closedHand.push() }
    override func mouseDragged(with event: NSEvent) { drag?(event.locationInWindow) }
    override func mouseUp(with event: NSEvent) { NSCursor.pop(); drag?(nil) }
}

final class Pane: Canvas, LocalProcessTerminalViewDelegate {
    let index: Int
    let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
    let grip = Grip()
    private let heading = label("", 13, .medium)
    private let icon = NSImageView()
    private let sizeLabel = label("", 11, .regular, Ink.muted)
    private let header = Canvas()
    private lazy var expand = symbol("arrow.up.left.and.arrow.down.right", tip: "Развернуть или вернуть", target: self, action: #selector(toggle))
    private lazy var hide = symbol("eye.slash", tip: "Скрыть, сохранив процесс", target: self, action: #selector(conceal))
    var onZoom: (() -> Void)?
    var onHide: (() -> Void)?
    var title: String { heading.stringValue }
    var selected = false { didSet { accent() } }
    var target = false { didSet { accent() } }
    var shell = false
    let dense: Bool

    init(index: Int, name: String, dense: Bool, interactive: Bool) {
        self.index = index
        self.dense = dense
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = dense ? 10 : 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = Ink.terminal.cgColor
        header.wantsLayer = true
        header.layer?.backgroundColor = Ink.chrome.cgColor
        heading.stringValue = name
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sizeLabel.alignment = .right
        icon.image = NSImage(systemSymbolName: interactive ? "terminal" : "waveform", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = Ink.muted
        grip.toolTip = "Перетяни на другое окно, чтобы поменять их местами"
        [grip, icon, heading, sizeLabel, expand, hide].forEach { header.addSubview($0) }
        grip.isHidden = !interactive
        hide.isHidden = !interactive
        expand.isHidden = !interactive
        addSubview(header)
        terminal.font = .monospacedSystemFont(ofSize: dense ? 11 : 13, weight: .regular)
        terminal.nativeForegroundColor = Ink.label
        terminal.nativeBackgroundColor = Ink.terminal
        terminal.caretColor = Ink.mint
        terminal.selectedTextBackgroundColor = NSColor(srgbRed: 0.16, green: 0.32, blue: 0.34, alpha: 1)
        terminal.highlightsAllSearchMatches = true
        terminal.processDelegate = self
        addSubview(terminal)
        accent()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func accent() {
        let active = target || selected
        icon.contentTintColor = active ? Ink.mint : Ink.muted
        heading.textColor = active ? Ink.label : NSColor(white: 0.8, alpha: 1)
        layer?.borderWidth = target ? 2 : 1
        layer?.borderColor = active ? Ink.mint.withAlphaComponent(target ? 1 : 0.48).cgColor : NSColor.white.withAlphaComponent(0.085).cgColor
    }
    @objc func toggle() { onZoom?() }
    @objc func conceal() { onHide?() }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(terminal)
        if event.clickCount == 2 { toggle() }
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h: CGFloat = dense ? 27 : 35
        let inset: CGFloat = dense ? 7 : 12
        let x: CGFloat = grip.isHidden ? inset : 30
        header.frame = CGRect(x: 0, y: 0, width: w, height: h)
        grip.frame = CGRect(x: 4, y: (h-28)/2, width: 25, height: 28)
        icon.frame = CGRect(x: x, y: (h-18)/2, width: 17, height: 18)
        hide.frame = CGRect(x: w-34, y: (h-28)/2, width: 28, height: 28)
        expand.frame = hide.frame.offsetBy(dx: -30, dy: 0)
        let end = hide.isHidden ? w - 10 : w - 68
        sizeLabel.isHidden = end < 172
        sizeLabel.frame = CGRect(x: end-70, y: (h-16)/2, width: 68, height: 16)
        heading.frame = CGRect(x: x + 23, y: (h-18)/2, width: max(1, end-x-23-(sizeLabel.isHidden ? 0 : 72)), height: 18)
        var viewport = CGRect(x: inset, y: h+inset-2, width: max(1, w-inset-6), height: max(1, bounds.height-h-inset*2+2))
        // Keep the partial row below the last complete line outside the view.
        let cell = terminal.motionCellHeight
        if cell > 0, viewport.height >= cell {
            let spare = viewport.height.truncatingRemainder(dividingBy: cell)
            viewport.origin.y += floor(spare / 2)
            viewport.size.height -= spare
        }
        if terminal.frame != viewport { terminal.frame = viewport }
        updateSize()
    }
    func updateSize() {
        let dims = terminal.terminalDimensions
        sizeLabel.stringValue = "\(dims.cols) × \(dims.rows)"
    }
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) { updateSize() }
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        if shell { heading.stringValue = "zsh · завершён" }
    }
    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        heading.stringValue = "Ошибка запуска"
        terminal.feed(text: "\(error)\r\n")
    }

    nonisolated static func shellEnvironment(_ inherited: [String: String], home: String) -> [String: String] {
        Shell.environment(inherited, home: home, program: "NekyiaTerminalLab")
    }

    func launchShell(welcome: Bool) {
        shell = true
        if welcome { terminal.feed(text: Self.sample(index)) }
        let env = Self.shellEnvironment(ProcessInfo.processInfo.environment, home: NSHomeDirectory())
        terminal.startProcess(executable: "/bin/zsh", args: ["-f", "-i"],
            environment: env.map { "\($0.key)=\($0.value)" }, currentDirectory: NSHomeDirectory())
    }

    static func sample(_ index: Int) -> String {
        let mint = "130;222;184", gray = "154;164;176", pink = "243;145;153", blue = "145;191;246"
        let c = Workload.color
        let body: [String]
        switch index {
        case 0:
            body = [
                c(mint, "  ╭─╮  ╷") + "   \(Workload.esc)1mNEKYIA\(Workload.reset)",
                c(mint, "  ╵ ╰──╯") + "   " + c(gray, "Terminal Lab   /   01"),
                "",
                "  Три независимых терминала zsh.",
                "  Введи команду или запусти свой CLI.",
                "",
                c(gray, "  ⌘T") + "     Новый терминал",
                c(gray, "  ⌘F") + "     Поиск по истории",
                c(gray, "  ⌘↩") + "     Развернуть окно",
                c(gray, "  ⌘0") + "     Расставить окна"
            ]
        case 1:
            body = [
                c(gray, "  Текст  /  UTF-8"),
                "",
                "  Съешь ещё этих мягких французских булок.",
                "  Zürich · 東京 · Ελληνικά · 🧑‍💻 · 🌊",
                c(blue, "  ├─ src") + c(gray, "  ────────────╮"),
                c(blue, "  └─ tests") + c(gray, "              ╰─ ✓")
            ]
        default:
            body = [
                c(gray, "  Цвет  /  ANSI 24-bit"),
                "",
                c(blue, "  @@ layout.swift @@"),
                c(pink, "  − let active = panes.first"),
                c(mint, "  + let active = panes[focus]"),
                "",
                "  " + [mint,blue,"203;171;248",pink,"242;192;132","224;227;232"].map { c($0, "━━━") }.joined(separator: " ")
            ]
        }
        return "\r\n" + body.joined(separator: "\r\n") + "\r\n\r\n"
    }
}
