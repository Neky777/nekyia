import AppKit
import LabTerm

// These controls stay in the key view loop while live changes are applied.
private final class Swatch: NSButton {
    let palette: Palette?
    let hex: Int
    private let choose: () -> Void
    var selected = false {
        didSet {
            setAccessibilityValue(selected ? 1 : 0)
            needsDisplay = true
        }
    }
    var ink = NSColor.labelColor
    init(_ label: String, palette: Palette? = nil, hex: Int = 0, choose: @escaping () -> Void) {
        self.palette = palette
        self.hex = hex
        self.choose = choose
        super.init(frame: .zero)
        title = ""
        isBordered = false
        toolTip = label
        target = self
        action = #selector(pick)
        setAccessibilityLabel(label)
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func pick() { choose() }
    override var isFlipped: Bool { false }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        func box(_ rect: CGRect, _ color: NSColor, _ radius: CGFloat) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        if let palette {
            let colors = palette.colors
            let frame = CGRect(x: 2, y: 25, width: bounds.width-4, height: 60)
            let outline = NSBezierPath(roundedRect: frame, xRadius: 11, yRadius: 11)
            outline.lineWidth = selected ? 2 : 1
            (selected ? ink : NSColor.white.withAlphaComponent(0.16)).setStroke()
            outline.stroke()
            box(frame.insetBy(dx: 3, dy: 3), NSColor(hex: colors.base), 8)
            let rail = CGRect(x: 9, y: 32, width: 17, height: 46)
            box(rail, NSColor(hex: colors.panel), 5)
            for i in 0..<3 {
                box(CGRect(x: 13, y: 67 - CGFloat(i)*8, width: 9, height: 3),
                    i == 0 ? ink : NSColor(hex: colors.secondary, alpha: 0.5), 1.5)
            }
            for (i, length) in [31, 41, 23, 34].enumerated() {
                box(CGRect(x: 32, y: 68 - CGFloat(i)*8, width: CGFloat(length), height: 3),
                    i == 0 ? ink : NSColor(hex: colors.text, alpha: [1,0.67,0.53,0.31][i]), 1.5)
            }
            box(CGRect(x: 32, y: 35, width: 5, height: 5), ink, 1)
            let label = NSAttributedString(string: palette.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular),
                .foregroundColor: selected ? ink : .secondaryLabelColor as NSColor])
            label.draw(at: CGPoint(x: (bounds.width - label.size().width)/2, y: 2))
        } else {
            let color = NSColor(hex: hex)
            let circle = bounds.insetBy(dx: 6, dy: 6)
            color.setFill()
            NSBezierPath(ovalIn: circle).fill()
            if selected {
                color.setStroke()
                let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 2.5, dy: 2.5))
                ring.lineWidth = 1.6
                ring.stroke()
                let tick = NSBezierPath()
                tick.move(to: CGPoint(x: 13, y: 18))
                tick.line(to: CGPoint(x: 17, y: 14))
                tick.line(to: CGPoint(x: 24, y: 22))
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                tick.lineWidth = 2
                NSColor.black.withAlphaComponent(0.8).setStroke()
                tick.stroke()
            }
        }
        if isHighlighted { box(bounds.insetBy(dx: 1, dy: 1), NSColor.white.withAlphaComponent(0.08), 10) }
    }
}

enum SettingsSection: Int, CaseIterable {
    case general, appearance, terminal, agents, browser, keys, extensions, servers, remote, statistics

    var title:String {
        [L("Основные", "General"),
         isPrism ? L("Персонализация", "Personalization") : L("Внешний вид", "Appearance"),
         L("Терминал", "Terminal"),
         L("Агенты", "Agents"),
         L("Браузер", "Browser"),
         usesPrismSettings ? L("Клавиши и жесты", "Keys & Gestures") : L("Сочетания клавиш", "Keyboard Shortcuts"),
         L("Навыки и MCP", "Skills & MCP"),
         L("Серверы", "Servers"),
         "Remote",
         L("Статистика", "Usage")][rawValue]
    }
    var icon:String {
        ["gearshape", "paintpalette", "terminal", "person.2", "safari", "keyboard",
         "puzzlepiece", "server.rack", "arrow.up.right.square", "chart.bar"][rawValue]
    }
}

private final class SettingsLink: NSButton {
    let section:SettingsSection
    private let icon = NSImageView()
    private let label:NSTextField
    private var hovered = false
    private var activeInk:NSColor?
    init(_ section:SettingsSection) {
        self.section = section
        label = caption(section.title,13,.medium,.labelColor)
        super.init(frame:.zero)
        wantsLayer = true
        layer?.cornerRadius = usesPrismSettings ? PrismChrome.radius : 10
        layer?.cornerCurve = .continuous
        isBordered = false
        title = ""
        icon.image = glyph(section.icon,size:usesPrismSettings ? 16 : 15,weight:.medium)
        icon.frame = CGRect(x:10,y:7,width:20,height:20)
        label.frame = usesPrismSettings ? CGRect(x:36,y:8,width:143,height:18) : CGRect(x:40,y:7,width:144,height:19)
        addSubview(icon)
        addSubview(label)
        setAccessibilityLabel(section.title)
        setAccessibilityRole(.radioButton)
        if usesPrismSettings { focusRingType = .exterior }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self))
    }
    required init?(coder:NSCoder) { fatalError() }
    override var acceptsFirstResponder:Bool { usesPrismSettings ? isEnabled : super.acceptsFirstResponder }
    override func drawFocusRingMask() {
        guard usesPrismSettings else { super.drawFocusRingMask(); return }
        NSBezierPath(roundedRect:bounds,xRadius:PrismChrome.radius,yRadius:PrismChrome.radius).fill()
    }
    override func keyDown(with event:NSEvent) {
        guard usesPrismSettings, let panel = window as? SettingsPanel, panel.attachedSheet == nil,
              event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
              event.keyCode == 125 || event.keyCode == 126 else {
            super.keyDown(with:event)
            return
        }
        let offset = event.keyCode == 125 ? 1 : -1
        if let next = SettingsSection(rawValue:section.rawValue + offset) {
            panel.select(next)
        }
    }
    override func mouseEntered(with event:NSEvent) { hovered = true; updateInk() }
    override func mouseExited(with event:NSEvent) { hovered = false; updateInk() }
    override var isHighlighted:Bool { didSet { updateInk() } }
    private func updateInk() {
        if usesPrismSettings {
            let fill = isHighlighted ? PrismChrome.pressed : activeInk ?? (hovered ? PrismChrome.hover : .clear)
            layer?.backgroundColor = fill.cgColor
            return
        }
        let rollover = NSColor.white.withAlphaComponent(isHighlighted ? 0.13 : hovered ? 0.065 : 0)
        layer?.backgroundColor = (activeInk ?? rollover).cgColor
    }
    override func hitTest(_ point:NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    func paint(_ p:Paint, selected:Bool) {
        activeInk = selected ? (usesPrismSettings ? PrismChrome.chosen : p.selection) : nil
        updateInk()
        if usesPrismSettings {
            label.textColor = selected ? PrismChrome.text : PrismChrome.primary
            icon.contentTintColor = selected ? PrismChrome.text : PrismChrome.secondary
        } else {
            label.textColor = selected ? p.text : .secondaryLabelColor
            icon.contentTintColor = selected ? p.accent : .secondaryLabelColor
        }
        setAccessibilityValue(selected ? 1 : 0)
    }
}

private enum AgentInspectionOutcome: Sendable {
    case ready(Set<AgentKind>)
    case failed
}

private enum RemoteAgentState {
    case checking
    case failed
    case ready(Set<AgentKind>)
}

final class SettingsPanel: NSPanel {
    // The panel assigns frames after it selects the page and font. Avoid
    // asking AppKit to fit every label at the default size first.
    private static func segmented(_ labels: [String]) -> NSSegmentedControl {
        let control = NSSegmentedControl(frame: .zero)
        control.trackingMode = .selectOne
        control.segmentCount = labels.count
        for (index, title) in labels.enumerated() {
            control.setLabel(title, forSegment: index)
        }
        return control
    }
    private static func destinationMenu() -> NSPopUpButton {
        let control = NSPopUpButton()
        control.addItems(withTitles:TerminalLinkDestination.allCases.map {
            switch $0 {
            case .nekyia: return L("В NEKYIA", "In NEKYIA")
            case .macBrowser: return L("В браузере Mac", "In Mac Browser")
            }
        })
        return control
    }

    private weak var host:Host?
    private(set) lazy var language = Self.segmented([L("Система","System"),"Русский","English"])
    private lazy var restartNote = caption(L("Применится при следующем запуске NEKYIA",
                                       "Takes effect next time you open NEKYIA"),12,.regular,SettingsInk.secondary)

    @objc private func changeLanguage() {
        guard let host, PrismLanguage.allCases.indices.contains(language.selectedSegment) else {return}
        let selected = PrismLanguage.allCases[language.selectedSegment]
        if !host.testing {
            UserDefaults.standard.set(selected.rawValue,forKey:PrismLanguage.key)
        }
        restartNote.isHidden = selected.resolve(Locale.preferredLanguages) == PrismLanguage.current
        if !restartNote.isHidden { PrismMotion.appear(restartNote) }
    }
    private let body = Surface()
    private let rail = Surface()
    private let about = Surface()
    private lazy var navigation: NSView = isPrism ? rail : glass(rail,radius:19)
    private(set) lazy var titleMode = Self.segmented([L("Удерживать ⌘", "Hold ⌘"),L("Всегда", "Always"),L("В сетке", "Split only")])
    private var skies = [SkyChoice]()
    private lazy var cometRow = Surface()
    private(set) lazy var keyMode = Self.segmented([L("Клавиши", "Shortcuts"),L("Жесты", "Gestures")])
    private lazy var shortcuts = Scroller()
    private lazy var gestures = Surface()
    private let railEdge = Surface()
    private(set) lazy var comets = settingsToggle()
    private(set) lazy var interfaceFont = Self.segmented([L("Моноширинный", "Monospaced"),L("Системный", "System")])
    private let heading = caption("",22,.semibold,.labelColor)
    private var links = [SettingsLink]()
    private var pages = [SettingsSection:Surface]()
    private var groups = [Surface]()
    private lazy var workspaceThemes = Quartet.Theme.allCases.map(ThemeSample.init)
    private lazy var iconColors = settingsToggle()
    private lazy var reduceMotion = settingsToggle()
    private lazy var inactiveDim = NSSlider(value:7,minValue:0,maxValue:55,target:nil,action:nil)
    private lazy var dividerContrast = NSSlider(value:12,minValue:5,maxValue:42,target:nil,action:nil)
    private lazy var dimLabel = caption("",12,.regular,SettingsInk.secondary)
    private lazy var contrastLabel = caption("",12,.regular,SettingsInk.secondary)
    private lazy var inkMode = Self.segmented([L("Моно","Mono"),L("Мягкие","Soft"),L("Как в CLI","Original")])
    func refreshInk() {
        guard usesPrismSettings, section == .appearance else { return }
        inkMode.selectedSegment = 2 - Int(host?.agentInkMode ?? 2)
        updateReset()
    }
    @objc private func changeInk() {
        guard (0...2).contains(inkMode.selectedSegment) else { return }
        host?.setAgentInk(UInt8(2 - inkMode.selectedSegment))
    }
    private var serversPage: ServersPage?
    private var remotePage: RemotePage?
    private var extensions: ExtensionManagerView?
    private(set) var usage: UsageView?
    private(set) var section: SettingsSection
    private let reset = NSButton(title:L("Сбросить раздел", "Reset Section"),target:nil,action:nil)
    private let done = NSButton(title:L("Готово", "Done"),target:nil,action:nil)

    private struct AgentStatusRow {
        let kind: AgentKind
        let title: NSTextField
        let status: NSTextField
        let action: NSButton
    }

    private var themes = [Swatch]()
    private var colors = [Swatch]()
    private lazy var well = NSColorWell()
    private(set) lazy var material = Self.segmented([L("Обычный", "Regular"),L("Прозрачный", "Clear")])
    private(set) lazy var terminalGlass = NSSwitch()
    private(set) lazy var floating = NSButton(title:L("Парящие панели", "Floating Panels"),target:nil,action:nil)
    private lazy var projectColors = NSSwitch()
    private(set) lazy var windowSlider = NSSlider()
    private(set) lazy var sidebarSlider = NSSlider()
    private(set) lazy var terminalSlider = NSSlider()
    private lazy var windowPercent = caption("",12,.medium,.secondaryLabelColor)
    private lazy var sidebarPercent = caption("",12,.medium,.secondaryLabelColor)
    private lazy var terminalPercent = caption("",12,.medium,.secondaryLabelColor)
    private lazy var reducedHint = caption(L("В macOS включено уменьшение прозрачности", "Reduce transparency is enabled in macOS"),12,.regular,.secondaryLabelColor)

    private lazy var type = NSPopUpButton()
    private lazy var stepper = NSStepper()
    private lazy var sizeLabel = caption("",13,.medium,.labelColor)
#if ICHOR
    private lazy var renderer = Self.segmented(["ICHOR", "SwiftTerm"])
    @objc private func changeRenderer() {
        host?.setIchor(renderer.selectedSegment == 0)
        updateReset()
    }
#endif
    private(set) lazy var modes = Self.segmented([L("Сразу", "Instant"),L("Плавно", "Smooth"),L("Мягче", "Soft")])
    private lazy var history = NSPopUpButton()
    private lazy var sample = Surface(12)
    private lazy var prompt = caption("",13,.regular,.labelColor)
    private lazy var sampleText = caption("",13,.regular,.labelColor)

    private lazy var folder = NSButton(title:"",target:nil,action:nil)
    private(set) lazy var github = settingsToggle()
    private(set) lazy var sound = settingsToggle()
    private(set) lazy var agentAlerts = settingsToggle()
    private lazy var examples = NSButton(title:"",target:nil,action:nil)
    private(set) lazy var firstAgent = NSPopUpButton()
    private(set) lazy var agentAccess = NSPopUpButton()
    private lazy var agentDevice = NSPopUpButton()
    private lazy var agentRefresh = NSButton(title:"",target:nil,action:nil)
    private var agentDestinations = [ServerDestination]()
    private var selectedAgentDestination: ServerDestination?
    private var inspectedAgents: Set<AgentKind>?
    private var agentRows = [AgentStatusRow]()
    private var agentInspectionTask: Task<Void,Never>?
    private var agentInspectionGeneration = 0
    private(set) lazy var isolate: SettingsToggle = {
        let button = settingsToggle()
        button.toolTip = L("Для новых команд без публикации на GitHub. С публикацией каждое задание всегда получает свою ветку.",
                           "Default for new teams with GitHub publishing off. GitHub tasks always get separate branches.")
        return button
    }()
    private(set) lazy var automaticWorkers = settingsToggle()
    private(set) lazy var deskBarSwipe = settingsToggle()
    private(set) lazy var deskOptionSwipe = settingsToggle()
    private(set) lazy var deskPinch = settingsToggle()
    private(set) lazy var threeFingerMove = settingsToggle()
    private lazy var skills = NSButton(title:L("Установить навык…", "Install Skill…"),target:nil,action:nil)
    private(set) lazy var widthControl = NSSlider()
    private lazy var widthLabel = caption("",12,.medium,.secondaryLabelColor)
    private(set) lazy var newTab = settingsToggle()
    private lazy var localhostDestinationControl = Self.destinationMenu()
    private lazy var externalDestinationControl = Self.destinationMenu()
    private lazy var preview = Surface(13)
    private lazy var previewCLI = Surface(8)
    private lazy var previewWeb = Surface(8)

    init(host:Host, section:SettingsSection = .appearance) {
        self.host = host
        self.section = section
        super.init(contentRect:CGRect(x:0,y:0,width:790,height:566),
                   styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
        title = L("Настройки", "Settings")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named:.darkAqua)
        isReleasedWhenClosed = false
        contentView = body
        let name = caption(L("Настройки", "Settings"),13,usesPrismSettings ? .medium : .semibold,.secondaryLabelColor)
        name.frame = CGRect(x:88,y:7,width:116,height:22)
        navigation.frame = CGRect(x:10,y:42,width:205,height:514)
        heading.frame = CGRect(x:241,y:21,width:518,height:32)
        body.add(navigation,name,heading)
        if usesPrismSettings {
            navigation.frame = CGRect(x:0,y:0,width:205,height:566)
            rail.layer?.backgroundColor = PrismChrome.rail.cgColor
            railEdge.layer?.backgroundColor = PrismChrome.line.cgColor
            rail.add(railEdge)
            name.frame = CGRect(x:84,y:9,width:116,height:20)
            name.textColor = PrismChrome.secondary
            heading.frame = CGRect(x:236,y:29,width:294,height:24)
            heading.font = Prism.font(17,.semibold)
            heading.textColor = PrismChrome.text
            titlebarSeparatorStyle = .none
        }
        for section in SettingsSection.allCases {
            let link = SettingsLink(section)
            if isCanvasLab { link.isHidden = section != .appearance && section != .terminal }
            link.frame = CGRect(x:9,y:12+section.rawValue*38,width:187,height:34)
            if usesPrismSettings {
                let gap = (section.rawValue >= SettingsSection.terminal.rawValue ? 14 : 0)
                    + (section.rawValue >= SettingsSection.servers.rawValue ? 14 : 0)
                link.frame = CGRect(x:10,y:56+section.rawValue*37+gap,width:185,height:34)
            }
            link.target = self
            link.action = #selector(navigate(_:))
            rail.addSubview(link)
            links.append(link)
            if usesPrismSettings { continue }
            let page = Surface()
            page.frame = CGRect(x:241,y:69,width:520,height:435)
            pages[section] = page
            body.addSubview(page)
            switch section {
            case .general: generalPage(page)
            case .appearance: if isPrism { prismPage(page) } else { appearancePage(page) }
            case .terminal: terminalPage(page)
            case .agents: agentsPage(page)
            case .browser: browserPage(page)
            case .keys: keysPage(page)
            case .extensions: extensionsPage(page, host: host)
            case .servers: serversPage = ServersPage(page,host:host)
            case .remote, .statistics: break // Load only when opened.
            }
        }
        about.frame = CGRect(x:0,y:448,width:205,height:44)
        rail.add(about)
        let mark = NSImageView()
        mark.image = NSImage(named:"Syzygy")
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.frame = CGRect(x:18,y:0,width:40,height:40)
        about.addSubview(mark)
        label(about,productName,61,1,width:141,bold:true)
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? ""
        label(about,isSettingsPreview || isCanvasLab ? L("Тестовое окно", "Preview Window") : "\(releaseName)  ·  \(version)",61,21,width:141,secondary:true)
        control(body,reset,reset.title,238,516,156,31,#selector(restore))
        control(body,done,done.title,652,516,112,31,#selector(finish))
        done.keyEquivalent = "\r"
        if isPrism { done.bezelColor = NSColor(white:0.24,alpha:1) }
        if usesPrismSettings {
            done.isHidden = true
            reset.frame = CGRect(x:590,y:25,width:166,height:30)
            SettingsInk.action(reset)
            reset.title = L("Сбросить", "Reset")
            reset.toolTip = L("Вернуть настройки этого раздела по умолчанию", "Restore this section’s default settings")
            layoutSection()
        }
        refresh()
    }
    required init?(coder:NSCoder) { fatalError() }

    func present() {
        layoutSection()
        refresh()
        if section == .agents { reloadAgentDestinations() }
        if section == .extensions { extensions?.activate() }
        if !isVisible, let window = host?.window {
            let p = NSPoint(x:window.frame.midX-frame.width/2,y:window.frame.midY+frame.height/2)
            setFrameTopLeftPoint(p)
            if let screen = window.screen { setFrame(constrainFrameRect(frame,to:screen),display:false) }
        }
        makeKeyAndOrderFront(nil)
    }
    @objc private func navigate(_ button:SettingsLink) {
        if usesPrismSettings { makeFirstResponder(button) }
        select(button.section)
    }
    func select(_ page:SettingsSection) {
        let changed = section != page
        if changed && section == .agents { cancelAgentInspection() }
        if changed && !isPrism { well.deactivate() }
        section = page
        layoutSection()
        refresh()
        if changed && page == .agents { reloadAgentDestinations() }
        recalculateKeyViewLoop()
        if usesPrismSettings, let link = firstResponder as? SettingsLink, link.section != page {
            makeFirstResponder(links[page.rawValue])
        }
        if page == .extensions { extensions?.activate() }
        if changed && isVisible { PrismMotion.appear(pages[page],from:0.58) }
    }
    private func layoutSection() {
        let showingUsage = section == .statistics
        heading.isHidden = showingUsage
        if usesPrismSettings {
            // Construct only the selected controls. Keep them for later
            // navigation so edits and the scroll position survive a round trip.
            if let host, pages[section] == nil {
                let view = Surface()
                view.frame = CGRect(x:236,y:76,width:520,height:465)
                pages[section] = view
                body.addSubview(view)
                buildPrismPage(section, view, host)
            }
            railEdge.frame = CGRect(x:204,y:0,width:1,height:rail.bounds.height)
            about.frame.origin.y = rail.bounds.height - 64
        }
        guard showingUsage, usage == nil, let host, let page = pages[.statistics] else {return}
        // The report occupies the same column and title strip as every settings page.
        let top:CGFloat = usesPrismSettings ? 24 : 16
        page.frame = CGRect(x:page.frame.minX,y:top,width:page.frame.width,height:page.frame.maxY-top)
        let view = UsageView(host,size:page.bounds.size)
        page.add(view)
        usage = view
    }

    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if usesPrismSettings && event.keyCode == 36 && attachedSheet == nil &&
            event.modifierFlags.intersection([.control,.command,.shift,.option]).isEmpty &&
            !(firstResponder is NSTextView) && !(firstResponder is NSControl) {
            close()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
    @objc private func finish() { close() }
    override func cancelOperation(_ sender:Any?) { close() }
    override func becomeKey() {
        super.becomeKey()
        if section == .remote { remotePage?.refresh() }
    }
    override func orderOut(_ sender:Any?) {
        // Opening a project from Servers can hide Settings without closing it.
        if section == .agents { cancelAgentInspection() }
        remotePage?.panelClosed()
        super.orderOut(sender)
    }
    override func close() {
        let returnFocus = isKeyWindow && NSApp.isActive
        cancelAgentInspection()
        remotePage?.panelClosed()
        extensions?.deactivate()
        if !isPrism { well.deactivate() }
        usage?.cancel()
        usage?.removeFromSuperview()
        usage = nil
        super.close()
        if returnFocus, let window = host?.window, window.isVisible, window.attachedSheet == nil,
           NSApp.keyWindow == nil || NSApp.keyWindow === window {
            window.makeKey()
            window.restoreTerminalIfVacant()
        }
    }
}

private extension SettingsPanel {
    func label(_ parent:NSView, _ title:String,_ x:Int,_ y:Int,width:Int = 340,
               bold:Bool = false,secondary:Bool = false,align:NSTextAlignment = .left) {
        let field = caption(title,secondary ? 12 : 13,bold ? .semibold : .regular,
                            secondary ? .secondaryLabelColor : .labelColor)
        field.frame = CGRect(x:x,y:y,width:width,height:20)
        field.alignment = align
        if usesPrismSettings {field.textColor = secondary ? PrismChrome.secondary : PrismChrome.text}
        parent.addSubview(field)
    }
    func group(_ page:Surface,_ y:Int,_ h:Int,_ lines:[Int] = []) {
        let block = Surface(14)
        block.frame = CGRect(x:0,y:y,width:520,height:h)
        for line in lines {
            let rule = Surface()
            rule.frame = CGRect(x:14,y:line,width:492,height:1)
            rule.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.075).cgColor
            block.addSubview(rule)
        }
        groups.append(block)
        page.addSubview(block)
    }
    func control(_ page:Surface,_ item:NSControl,_ title:String,_ x:Int,_ y:Int,_ w:Int,_ h:Int,_ action:Selector) {
        item.target = self
        item.action = action
        item.setAccessibilityLabel(title)
        item.frame = CGRect(x:x,y:y,width:w,height:h)
        page.addSubview(item)
    }
    func toggle(_ page:Surface,_ item:SettingsToggle,_ title:String,_ y:Int,_ action:Selector) {
        label(page,title,15,y+12,width:428)
        control(page,item,title,461,y+7,45,28,action)
    }
    func slider(_ page:Surface,_ item:NSSlider,_ value:NSTextField,_ title:String,_ y:Int) {
        label(page,title,15,y+12,width:207)
        item.minValue = item === widthControl ? 25 : 0
        item.maxValue = item === widthControl ? 80 : 100
        item.isContinuous = true
        control(page,item,title,221,y+7,226,28,#selector(slide(_:)))
        value.frame = CGRect(x:449,y:y+13,width:55,height:20)
        value.alignment = .right
        value.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        page.addSubview(value)
    }
}

private extension SettingsPanel {
    func prismPage(_ page:Surface) {
        label(page,L("Подписи терминалов", "Terminal Labels"),3,6,bold:true)
        control(page,titleMode,L("Подписи терминалов", "Terminal Labels"),230,0,290,30,#selector(changePrism))
        titleMode.toolTip = L("Корона рядом с именем агента отмечает оркестратора.", "The crown next to an agent’s name marks the orchestrator.")
        label(page,L("Шрифт интерфейса", "Interface Font"),3,53,bold:true)
        control(page,interfaceFont,L("Шрифт интерфейса", "Interface Font"),230,47,290,30,#selector(changePrism))
        group(page,174,42)
        toggle(page,automaticWorkers,L("Добавлять исполнителей на стол оркестратора", "Add workers to the orchestrator’s desk"),173,#selector(changeCanvasWorkers))
        label(page,L("Жесты", "Gestures"),3,229,bold:true)
        group(page,255,174,[43,86,129])
        toggle(page,deskOptionSwipe,L("⌥ и свайп двумя пальцами для смены стола", "⌥ and a two-finger swipe to change desks"),255,#selector(changeGestures))
        toggle(page,deskBarSwipe,L("Свайп двумя пальцами по верхней панели", "Two-finger swipe on the top bar"),298,#selector(changeGestures))
        toggle(page,deskPinch,L("Свести два пальца, чтобы увидеть все столы", "Pinch with two fingers to see all desks"),341,#selector(changeGestures))
        toggle(page,threeFingerMove,L("Перемещать окна тремя пальцами", "Move windows with three fingers"),384,#selector(changeGestures))
        deskBarSwipe.toolTip = L("Четыре пальца остаются за macOS.", "Four-finger gestures stay with macOS.")
        for item in [interfaceFont,titleMode] {
            item.segmentDistribution = .fillEqually
            item.selectedSegmentBezelColor = NSColor(white:0.25,alpha:1)
        }
    }
    @objc private func changeSky(_ sender:NSControl) {
        guard let host else {return}
        if let swatch = sender as? SkyChoice { host.options.artworkBackground = swatch.mode }
        else {host.options.comets = comets.state == .on}
        host.saveOptions()
        host.art.panel?.refreshBackground()
        refresh()
    }
    @objc func changeGestures() {
        host?.options.deskBarSwipe = deskBarSwipe.state == .on
        host?.options.deskOptionSwipe = deskOptionSwipe.state == .on
        host?.options.deskPinch = deskPinch.state == .on
        host?.options.threeFingerMove = threeFingerMove.state == .on
        host?.saveOptions()
    }
    @objc func changeCanvasWorkers() { host?.setAutomaticWorkers(automaticWorkers.state == .on) }
    @objc func changePrism() {
        host?.personalize(titles:titleMode.selectedSegment == 1 ? .always : titleMode.selectedSegment == 2 ? .split : .command,
                          mono:interfaceFont.selectedSegment == 0)
    }
    func appearancePage(_ page:Surface) {
        label(page,L("Тема", "Theme"),3,0,bold:true)
        for (i,palette) in Palette.allCases.enumerated() {
            let item = Swatch(palette.title,palette:palette) { [weak self] in
                self?.host?.style.palette = palette
                self?.host?.applyLook()
            }
            item.frame = CGRect(x:i*107,y:23,width:92,height:88)
            page.addSubview(item)
            themes.append(item)
        }
        label(page,L("Акцент", "Accent"),3,122,bold:true)
        label(page,L("Разные цвета проектов", "Distinct project colors"),230,122,width:230,align:.right)
        control(page,projectColors,L("Разные цвета проектов", "Distinct project colors"),468,117,45,28,#selector(changeTheme))
        for (i,choice) in DesktopStyle.swatches.enumerated() {
            let item = Swatch(choice.name,hex:choice.hex) { [weak self] in
                self?.host?.style.accent = choice.hex
                self?.host?.applyLook()
            }
            item.frame = CGRect(x:i*52-2,y:145,width:36,height:36)
            page.addSubview(item)
            colors.append(item)
        }
        well.colorWellStyle = .expanded
        well.toolTip = L("Выбрать свой цвет", "Choose a custom color")
        control(page,well,L("Свой цвет", "Custom color"),471,149,48,28,#selector(customColor))
        label(page,L("Прозрачность", "Transparency"),3,193,bold:true)
        reducedHint.frame = CGRect(x:139,y:194,width:376,height:18)
        reducedHint.alignment = .right
        page.addSubview(reducedHint)
        floating.controlSize = .small
        floating.image = glyph("square.2.layers.3d",size:12)
        floating.imagePosition = .imageLeading
        floating.toolTip = L("Прозрачный Liquid Glass. Фон окна 97%, боковая панель 67%, терминалы 22%.", "Clear Liquid Glass. Window background 97%, sidebar 67%, terminals 22%.")
        control(page,floating,floating.title,374,188,150,28,#selector(applyPreset))
        group(page,218,114,[38,76])
        slider(page,windowSlider,windowPercent,L("Фон окна", "Window background"),216)
        slider(page,sidebarSlider,sidebarPercent,L("Боковая панель", "Sidebar"),254)
        slider(page,terminalSlider,terminalPercent,L("Терминалы", "Terminals"),292)
        windowSlider.setAccessibilityLabel(L("Прозрачность фона окна", "Window background transparency"))
        sidebarSlider.setAccessibilityLabel(L("Прозрачность боковой панели", "Sidebar transparency"))
        terminalSlider.setAccessibilityLabel(L("Прозрачность терминалов", "Terminal transparency"))
        windowSlider.toolTip = L("Единый фон всего окна, в том числе под панелями. При 100% почти исчезает.", "The unified background for the whole window, including behind panels. At 100%, it almost disappears.")
        sidebarSlider.toolTip = L("При 100% сквозь список проектов виден фон окна. Названия и значки сохраняют яркость.", "At 100%, the window background shows through the project list. Names and icons stay bright.")
        terminalSlider.toolTip = L("При 100% сквозь терминалы и окна воркеров виден фон окна. Текст и курсор сохраняют яркость.", "At 100%, the window background shows through terminals and worker windows. Text and cursor stay bright.")
        group(page,345,82,[41])
        label(page,"Liquid Glass",15,357)
        control(page,material,"Liquid Glass",247,352,260,29,#selector(changeMaterial))
        material.segmentDistribution = .fillEqually
        material.toolTip = L("Материал боковой панели, терминалов и кнопок вверху окна.", "The material for the sidebar, terminals, and buttons at the top of the window.")
        terminalGlass.toolTip = L("Включает Liquid Glass только в терминалах и окнах воркеров.", "Applies Liquid Glass only to terminals and worker windows.")
        toggle(page,terminalGlass,L("Стекло терминалов", "Terminal Glass"),386,#selector(changeMaterial))
    }

    func terminalPage(_ page:Surface) {
        label(page,L("Предпросмотр", "Preview"),3,0,bold:true)
        sample.frame = CGRect(x:0,y:27,width:520,height:108)
        sample.layer?.borderWidth = 1
        page.addSubview(sample)
        sample.add(prompt,sampleText)
        group(page,155,92,[46])
        label(page,L("Шрифт", "Font"),15,169)
        type.addItems(withTitles:TypeChoice.allCases.map(\.rawValue))
        control(page,type,L("Шрифт терминала", "Terminal Font"),242,165,174,27,#selector(changeTheme))
        sizeLabel.frame = CGRect(x:413,y:169,width:64,height:21)
        sizeLabel.alignment = .center
        page.addSubview(sizeLabel)
        stepper.minValue = 10
        stepper.maxValue = 22
        stepper.valueWraps = false
        control(page,stepper,L("Размер шрифта", "Font Size"),477,163,25,29,#selector(changeTheme))
        label(page,L("Прокрутка и курсор", "Scrolling and Cursor"),15,215)
        modes.segmentDistribution = .fillEqually
        control(page,modes,L("Прокрутка и курсор", "Scrolling and Cursor"),210,210,296,28,#selector(changeTheme))
        label(page,L("История прокрутки", "Scrollback"),3,272,bold:true)
        group(page,300,48)
        label(page,L("Строк в новом терминале", "Lines in New Terminals"),15,315)
        history.addItems(withTitles:["5 000","10 000","20 000","50 000","100 000"])
        control(page,history,L("Строк в новом терминале", "Lines in New Terminals"),354,310,155,28,#selector(changeOptions))
        label(page,L("Уже открытые терминалы сохранят свой объём истории.", "Open terminals keep their current scrollback."),4,361,width:515,secondary:true)
    }

    func generalPage(_ page:Surface) {
        label(page,L("Новые проекты", "New Projects"),3,0,bold:true)
        group(page,27,92,[49])
        label(page,L("Папка проектов", "Projects Folder"),15,42)
        folder.image = glyph("folder",size:13)
        folder.imagePosition = .imageLeading
        folder.cell?.lineBreakMode = .byTruncatingMiddle
        control(page,folder,L("Выбрать папку для новых проектов", "Choose a folder for new projects"),197,36,311,31,#selector(pickFolder))
        toggle(page,github,L("Создавать приватный репозиторий GitHub", "Create a private GitHub repository"),76,#selector(changeOptions))
        label(page,L("Этот выбор можно изменить при создании проекта.", "You can change this when creating a project."),4,129,width:516,secondary:true)
        label(page,L("Уведомления", "Notifications"),3,175,bold:true)
        group(page,203,42)
        toggle(page,sound,isPrism ? L("Звук ответа оркестратора", "Orchestrator reply sound") : L("Звук при завершении задания", "Sound when a task finishes"),203,#selector(changeOptions))
        label(page,L("Рабочий стол", "Desktop"),3,273,bold:true)
        group(page,301,100,[50])
        label(page,L("Примеры раскладок", "Layout Examples"),15,317)
        control(page,examples,L("Переключить проекты и примеры", "Switch between projects and examples"),304,311,204,30,#selector(switchSpace))
        label(page,L("История NEKYIA 1", "NEKYIA 1 History"),15,367)
        let button = NSButton(title:L("Выбрать беседы…", "Choose Conversations…"),target:nil,action:nil)
        control(page,button,L("Перенести историю NEKYIA 1", "Import NEKYIA 1 history"),304,361,204,30,#selector(importSessions))
        if isPrism {
            let access = NSButton(title:L("Полный доступ к диску…", "Full Disk Access…"),target:nil,action:nil)
            control(page,access,L("Открыть настройки доступа macOS", "Open macOS access settings"),304,404,204,29,#selector(diskAccess))
            label(page,L("Разрешения macOS", "macOS Permissions"),15,410,width:250,secondary:true)
        }
    }

    @objc private func diskAccess() {
        guard let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else {return}
        let alert = NSAlert()
        alert.messageText = L("Доступ к файлам на этом Mac", "File Access on This Mac")
        alert.informativeText = L("Полный доступ распространяется на приложение и запущенные в нём команды агентов. Для отдельных папок выбери «Файлы и папки» в системных настройках. Finder покажет текущую копию NEKYIA.",
                                  "Full Disk Access applies to the app and the agent commands it launches. For individual folders, choose “Files and Folders” in System Settings. Finder will show the current copy of NEKYIA.")
        alert.addButton(withTitle:L("Открыть настройки", "Open Settings"))
        alert.addButton(withTitle:L("Отмена", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else {return}
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        NSWorkspace.shared.open(url)
    }

    func agentsPage(_ page:Surface) {
        group(page,0,93,[51])
        label(page,L("Первый агент проекта", "First Project Agent"),15,17)
        firstAgent.autoenablesItems = false
        firstAgent.addItem(withTitle:L("Последний выбранный", "Last selected"))
        firstAgent.addItems(withTitles:AgentKind.allCases.map(\.title))
        control(page,firstAgent,L("Агент для новых проектов", "Agent for new projects"),249,12,259,28,#selector(changeOptions))
        toggle(page,isolate,L("Отдельные ветки без GitHub", "Separate worktrees without GitHub"),51,#selector(changeOptions))
        label(page,L("Устройство", "Device"),4,107,width:94,bold:true)
        agentDevice.autoenablesItems = false
        agentDevice.cell?.lineBreakMode = .byTruncatingTail
        control(page,agentDevice,L("Устройство", "Device"),99,101,265,28,#selector(changeAgentDevice))
        agentRefresh.title = L("Обновить", "Refresh")
        agentRefresh.bezelStyle = .rounded
        agentRefresh.image = glyph("arrow.clockwise",size:12,weight:.medium)
        agentRefresh.imagePosition = .imageLeading
        control(page,agentRefresh,L("Проверить установленные CLI", "Check installed CLIs"),372,101,148,29,#selector(refreshAgentStatuses))
        agentRows.removeAll()
        group(page,138,19*AgentKind.allCases.count+6,(1..<AgentKind.allCases.count).map { $0*19 })
        for (index,kind) in AgentKind.allCases.enumerated() {
            let y = 143+index*19
            let icon = NSImageView()
            icon.frame = CGRect(x:14,y:y-1,width:20,height:18)
            icon.image = glyph(kind.symbol,size:13,weight:.medium)
            icon.contentTintColor = .secondaryLabelColor
            page.addSubview(icon)
            let title = caption(kind.title,13,.regular,.labelColor)
            title.lineBreakMode = .byTruncatingTail
            title.frame = CGRect(x:44,y:y,width:300,height:19)
            page.addSubview(title)
            let status = caption("",12,.medium,.secondaryLabelColor)
            status.alignment = .right
            status.frame = CGRect(x:359,y:y,width:145,height:19)
            page.addSubview(status)
            addAgentRow(page,kind:kind,title:title,status:status)
        }
        label(page,L("Наличие CLI проверяется только для выбранного устройства. Вход в аккаунт выполняет сам агент.",
                     "CLI availability applies only to the selected device. The agent handles sign-in itself."),3,341,width:516,secondary:true)
        control(page,skills,L("Установить навык из GitHub", "Install Skill from GitHub"),0,370,245,29,#selector(openSkills))
    }

    func browserPage(_ page:Surface) {
        label(page,L("Встроенный браузер", "Built-in Browser"),3,0,bold:true)
        preview.frame = CGRect(x:0,y:28,width:520,height:134)
        preview.add(previewCLI,previewWeb)
        page.addSubview(preview)
        label(previewCLI,"›_",12,10,width:55,bold:true)
        for (i,width) in [66,42,52].enumerated() {
            let line = Surface(2)
            line.frame = CGRect(x:13,y:43+i*12,width:width,height:4)
            line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.20).cgColor
            previewCLI.addSubview(line)
        }
        label(previewWeb,"localhost",0,47,width:98,bold:true,align:.center)
        group(page,183,84,[42])
        slider(page,widthControl,widthLabel,L("Ширина браузера", "Browser width"),183)
        toggle(page,newTab,L("Открывать новые адреса в отдельных вкладках", "Open new addresses in separate tabs"),225,#selector(changeOptions))
        label(page,L("Ссылки из терминала", "Links from Terminal"),3,292,bold:true)
        group(page,320,84,[42])
        label(page,L("Localhost на Mac и Linux", "Localhost on Mac and Linux"),15,332)
        control(page,localhostDestinationControl,L("Куда открывать localhost из терминала", "Where to open localhost links from Terminal"),305,326,199,28,#selector(changeOptions))
        label(page,L("Внешние сайты", "External Sites"),15,374)
        control(page,externalDestinationControl,L("Куда открывать внешние сайты из терминала", "Where to open external links from Terminal"),305,368,199,28,#selector(changeOptions))
    }

    func extensionsPage(_ page:Surface, host:Host) {
        let manager = ExtensionManagerView(host:host)
        manager.frame = CGRect(x:0,y:0,width:520,height:435)
        extensions = manager
        page.addSubview(manager)
    }

    func keysPage(_ page:Surface) {
        var entries = [(L("Новый проект", "New Project"),"⌘ N"),(L("Открыть папку", "Open Folder"),"⌘ O"),(L("Новый агент", "New Agent"),"⇧ ⌘ T"),
                       (L("Терминал или вкладка браузера", "Terminal or Browser Tab"),"⌘ T"),(L("Прикрепить файлы", "Attach Files"),"⇧ ⌘ O"),
                       (L("Обзор", "Overview"),"⌘ 1"),(L("Мой стол", "My Desk"),"⌘ 2"),(L("Боковая панель", "Sidebar"),"⌘ B"),
                       (L("Закрепить или открепить окно", "Pin or Unpin Window"),"⌘ D"),(L("Развернуть или вернуть окно", "Maximize or Restore Window"),"⌘ ↩"),
                       (L("Расставить окна", "Arrange Windows"),"⌘ 0"),(L("Браузер", "Browser"),"⌥ ⌘ B"),(L("Настройки", "Settings"),"⌘ ,")]
        if isPrism {
            entries.insert((L("Поиск по проектам и терминалам", "Search Projects and Terminals"),"⌘ K"), at:8)
            entries.append((L("Показать подписи терминалов", "Show Terminal Labels"),L("Удерживать ⌘", "Hold ⌘")))
            entries.append((L("Перенести терминал", "Move Terminal"),L("⇧ + мышь", "⇧ + mouse")))
        }
        let spacing = isPrism ? 26 : 32
        group(page,0,spacing*entries.count,(1..<entries.count).map { $0*spacing })
        for (i,item) in entries.enumerated() {
            label(page,item.0,15,i*spacing+(spacing-16)/2)
            label(page,item.1,364,i*spacing+(spacing-16)/2,width:139,bold:true,align:.right)
        }
    }
}

extension SettingsPanel {
    func refresh() {
        guard let host else { return }
        let s = host.style, p = host.paint
        heading.stringValue = section.title
        heading.setAccessibilityLabel(section.title)
        for (key,page) in pages { page.isHidden = key != section }
        for link in links { link.paint(p,selected:link.section == section) }
        backgroundColor = usesPrismSettings ? Quartet.current.theme.screen : p.solid
        body.layer?.backgroundColor = backgroundColor.cgColor
        if usesPrismSettings { rail.layer?.backgroundColor = Quartet.current.theme.chrome.cgColor }
        for group in groups { group.layer?.backgroundColor = p.panel.cgColor }
        if !isPrism {
            for item in themes { item.ink = p.accent; item.selected = s.palette == item.palette }
            for item in colors { item.selected = s.accent == item.hex }
            if !well.isActive { well.color = p.accent }
            projectColors.state = s.multicolor ? .on : .off
            material.selectedSegmentBezelColor = p.accent.blended(withFraction:0.47,of:.black)
            for slider in [windowSlider,sidebarSlider,terminalSlider] { slider.trackFillColor = p.accent }
        }
        if !usesPrismSettings || section == .appearance { refreshTransparency() }
        if !usesPrismSettings || section == .terminal { refreshTerminal(host) }
        if !usesPrismSettings || section == .browser { refreshBrowser(p) }
        if usesPrismSettings {
            if pages[.keys] != nil { keyMode.isHidden = section != .keys }
            switch section {
            case .general: SettingsInk.segments(language)
            case .appearance:
                SettingsInk.segments(titleMode)
                SettingsInk.segments(interfaceFont)
                SettingsInk.segments(inkMode)
                refreshInk()
            case .agents: SettingsInk.menu(firstAgent)
            case .keys: SettingsInk.segments(keyMode)
            default: break
            }
        } else {
            reset.isHidden = section != .terminal && section != .appearance
        }
        if section == .extensions { extensions?.refreshStyle(p) }
        if section == .servers { serversPage?.refresh() }
        if section == .remote, let page = pages[.remote] {
            if remotePage == nil { remotePage = RemotePage(page,host:host) }
            remotePage?.refresh()
        }
        refreshOptions()
    }

    private func refreshTerminal(_ host:Host) {
        let s = host.style, p = host.paint
#if ICHOR
        renderer.selectedSegment = host.usesIchor ? 0 : 1
        renderer.isEnabled = !host.rendererRecovery
#endif
        stepper.integerValue = s.fontSize
        sizeLabel.stringValue = L("\(s.fontSize) пт", "\(s.fontSize) pt")
        stepper.setAccessibilityValueDescription(sizeLabel.stringValue)
        type.selectItem(withTitle:s.font.rawValue)
        modes.selectedSegment = TerminalMotion.allCases.firstIndex(of:s.motion) ?? 2
        let line = NSMutableAttributedString(string:"❯ ",attributes:[.foregroundColor:p.accent,.font:s.terminalFont])
        line.append(NSAttributedString(string:L("NEKYIA  ~/Проекты ", "NEKYIA  ~/Projects "),attributes:[.foregroundColor:p.text,.font:s.terminalFont]))
        line.append(NSAttributedString(string:"▍",attributes:[.foregroundColor:p.accent,.font:s.terminalFont]))
        prompt.attributedStringValue = line
        sample.layer?.backgroundColor = p.solid.cgColor
        sample.layer?.borderColor = p.line.cgColor
        sampleText.stringValue = L("Aa Бб Яя   0123456789   {} [] =>", "Aa Bb Zz   0123456789   {} [] =>")
        sampleText.font = s.terminalFont
        sampleText.textColor = p.secondary
        prompt.frame = CGRect(x:19,y:50-prompt.intrinsicContentSize.height,width:485,height:prompt.intrinsicContentSize.height)
        sampleText.frame = CGRect(x:19,y:58,width:485,height:sampleText.intrinsicContentSize.height)
        if usesPrismSettings {
            SettingsInk.menu(type)
            SettingsInk.menu(history)
            SettingsInk.segments(modes)
            sample.layer?.backgroundColor = PrismChrome.rail.cgColor
            sample.layer?.borderColor = SettingsInk.line.cgColor
        } else {
            modes.selectedSegmentBezelColor = p.accent.blended(withFraction:0.47,of:.black)
        }
    }

    private func refreshBrowser(_ p:Paint) {
        preview.layer?.backgroundColor = p.panel.cgColor
        previewCLI.layer?.backgroundColor = p.solid.cgColor
        previewWeb.layer?.backgroundColor = p.selection.cgColor
        previewWeb.layer?.borderWidth = 1
        previewWeb.layer?.borderColor = p.accent.withAlphaComponent(0.55).cgColor
        widthControl.trackFillColor = usesPrismSettings ? PrismChrome.primary : p.accent
        if usesPrismSettings { preview.layer?.backgroundColor = PrismChrome.line.cgColor }
    }

    func previewAgentDevice(_ destination: ServerDestination?, installed: Set<AgentKind>? = nil) {
        guard isSettingsPreview else { return }
        selectedAgentDestination = destination
        if destination != nil {
            renderRemoteAgentStatuses(installed.map(RemoteAgentState.ready) ?? .checking)
        } else {
            renderLocalAgentStatuses()
        }
    }

    func refreshOptions() {
        guard let host else { return }
        let options = host.options
        if !usesPrismSettings || section == .general {
            github.state = options.autoRepository ? .on : .off
            sound.state = options.completionSound ? .on : .off
            if usesPrismSettings { agentAlerts.state = options.agentBanners ? .on : .off }
        }
        if !usesPrismSettings || section == .agents {
            automaticWorkers.state = options.automaticWorkers ? .on : .off
            isolate.state = options.isolatedWorkers ? .on : .off
        }
        if !usesPrismSettings || section == .keys {
            deskBarSwipe.state = options.deskBarSwipe ? .on : .off
            deskOptionSwipe.state = options.deskOptionSwipe ? .on : .off
            deskPinch.state = options.deskPinch ? .on : .off
            threeFingerMove.state = options.threeFingerMove ? .on : .off
        }
        if !usesPrismSettings || section == .browser {
            newTab.state = options.newLocalTab ? .on : .off
            localhostDestinationControl.selectItem(at:TerminalLinkDestination.allCases.firstIndex(of:options.localhostLinkDestination) ?? 0)
            externalDestinationControl.selectItem(at:TerminalLinkDestination.allCases.firstIndex(of:options.externalLinkDestination) ?? 0)
            refreshWidth()
        }
        if section == .general {
            let path = host.projectParent.path
            folder.title = isSettingsPreview ? L("Примеры", "Examples") : (path as NSString).abbreviatingWithTildeInPath
            folder.toolTip = path
            examples.title = host.examples ? L("К своим проектам", "Back to your projects") : L("Открыть примеры", "Open examples")
        }
        if section == .agents {
            refreshFirstAgentChoices(host)
            if usesPrismSettings { agentAccess.selectItem(withTitle:AgentAccess.current.title) }
            firstAgent.selectItem(at:options.firstAgent.flatMap { AgentKind.allCases.firstIndex(of:$0) }.map { $0+1 } ?? 0)
        }
        if !usesPrismSettings || section == .extensions {
            if usesPrismSettings { skills.isHidden = host.examples || isSettingsPreview }
            skills.isEnabled = !host.examples && !host.workspace.projects.isEmpty && !isSettingsPreview
        }
        if !usesPrismSettings || section == .terminal {
            history.selectItem(at:WorkspacePreferences.historySizes.firstIndex(of:options.scrollback) ?? 2)
        }
        updateReset()
    }

    func refreshWidth() {
        guard let host, !usesPrismSettings || section == .browser else { return }
        let fraction = host.options.browserWidth
        let activeWidth = host.browser?.fraction ?? fraction
        widthControl.doubleValue = Double(activeWidth*100)
        widthLabel.stringValue = "\(Int((activeWidth*100).rounded()))%"
        widthControl.setAccessibilityValueDescription(widthLabel.stringValue)
        if usesPrismSettings {
            let w = round(preview.bounds.width*activeWidth)
            previewCLI.frame = CGRect(x:0,y:0,width:preview.bounds.width-w-1,height:preview.bounds.height)
            previewWeb.frame = CGRect(x:preview.bounds.width-w,y:0,width:w,height:preview.bounds.height)
            previewWeb.layer?.backgroundColor = PrismChrome.hover.cgColor
            previewWeb.layer?.borderWidth = 0
            previewWeb.subviews.first?.frame = CGRect(x:0,y:54,width:w,height:22)
            return
        }
        let w = round(492*activeWidth)
        previewCLI.frame = CGRect(x:10,y:10,width:492-w,height:114)
        previewWeb.frame = CGRect(x:510-w,y:10,width:w,height:114)
        previewWeb.subviews.first?.frame = CGRect(x:0,y:49,width:w,height:21)
    }

    func refreshWorkspaceAppearance() {
        guard usesPrismSettings, section == .appearance else {return}
        let value = Quartet.current
        for sample in workspaceThemes {
            sample.state = sample.theme == value.theme ? .on : .off
            sample.needsDisplay = true
        }
        iconColors.state = value.colors ? .on : .off
        reduceMotion.state = value.reduceMotion ? .on : .off
        inactiveDim.integerValue = value.dim
        dividerContrast.integerValue = value.contrast
        dimLabel.stringValue = "\(value.dim)%"
        contrastLabel.stringValue = "\(value.contrast)%"
        updateReset()
    }

    func refreshTransparency() {
        guard let host else { return }
        if isPrism {
            guard !usesPrismSettings || section == .appearance else { return }
            refreshWorkspaceAppearance()
            titleMode.selectedSegment = host.options.paneTitles == .always ? 1 : host.options.paneTitles == .split ? 2 : 0
            interfaceFont.selectedSegment = host.options.monospacedUI ? 0 : 1
            for sky in skies {
                sky.selected = sky.mode == host.options.artworkBackground
                sky.comets = host.options.comets
            }
            cometRow.isHidden = host.options.artworkBackground != .stars
            comets.state = host.options.comets ? .on : .off
            comets.isEnabled = host.options.artworkBackground == .stars
            updateReset()
            return
        }
        let s = host.style
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        terminalGlass.state = s.glass ? .on : .off
        terminalGlass.isEnabled = !reduced
        material.selectedSegment = s.material == .clear ? 1 : 0
        material.isEnabled = !reduced
        let native: NSGlassEffectView.Style = reduced ? .regular : s.material.native
        if let glass = navigation as? NSGlassEffectView, glass.style != native { glass.style = native }
        floating.isHidden = reduced
        floating.isEnabled = s != s.floatingPanels
        reducedHint.isHidden = !reduced
        for (slider,percent,value) in [(windowSlider,windowPercent,s.windowTransparency),
                                      (sidebarSlider,sidebarPercent,s.sidebarTransparency),
                                      (terminalSlider,terminalPercent,s.terminalTransparency)] {
            slider.isEnabled = !reduced
            if slider.integerValue != value { slider.integerValue = value }
            percent.stringValue = "\(value)%"
            slider.setAccessibilityValueDescription(percent.stringValue)
        }
        updateReset()
    }
    private func updateReset() {
        guard let host else { return }
        defer {
            if usesPrismSettings {reset.isHidden = !(section == .appearance || section == .terminal) || !reset.isEnabled}
        }
        if isPrism && section == .appearance {
            reset.isEnabled = (usesPrismSettings && Quartet.current != Quartet()) || host.agentInkMode != 2 || host.options.paneTitles != .command || host.options.monospacedUI != WorkspacePreferences().monospacedUI || host.options.artworkBackground != .stars || !host.options.comets
            return
        }
        let s = host.style, initial = DesktopStyle()
        if section == .terminal {
            reset.isEnabled = s.font != initial.font || s.fontSize != initial.fontSize ||
                s.motion != initial.motion || host.options.scrollback != WorkspacePreferences().scrollback
#if ICHOR
            if !host.usesIchor && !host.rendererRecovery { reset.isEnabled = true }
#endif
        } else {
            reset.isEnabled = s.palette != initial.palette || s.accent != initial.accent ||
                s.multicolor != initial.multicolor || s.glass != initial.glass || s.material != initial.material ||
                BackgroundRegion.allCases.contains { s[$0] != initial[$0] }
        }
    }
    @objc private func slide(_ sender:NSSlider) {
        let value = Int(sender.doubleValue.rounded())
        if sender === widthControl { host?.setBrowserWidth(CGFloat(value)/100,apply:true) }
        else if sender === terminalSlider { host?.setTransparency(.terminal,to:value) }
        else if sender === sidebarSlider { host?.setTransparency(.sidebar,to:value) }
        else if sender === windowSlider { host?.setTransparency(.window,to:value) }
    }
    @objc private func changeMaterial() {
        guard let host else { return }
        host.updateGlass(material:material.selectedSegment == 1 ? .clear : .regular,
                         terminals:terminalGlass.state == .on)
    }
    @objc private func applyPreset() { host?.applyFloatingPanels() }
    @objc private func changeAgentBanners() {
        if let host { setAgentBanners(agentAlerts.state == .on,host:host) }
    }
    @objc private func changeOptions() {
        guard let host else { return }
        // Unopened tabs have no controls, and hidden tabs can be stale after
        // a menu command. Write back only the page the user is editing.
        switch section {
        case .general:
            host.options.autoRepository = github.state == .on
            host.options.completionSound = sound.state == .on
        case .agents:
            host.options.isolatedWorkers = isolate.state == .on
            let i = firstAgent.indexOfSelectedItem-1
            host.options.firstAgent = AgentKind.allCases.indices.contains(i) ? AgentKind.allCases[i] : nil
        case .browser:
            host.options.newLocalTab = newTab.state == .on
            let localIndex = localhostDestinationControl.indexOfSelectedItem
            if TerminalLinkDestination.allCases.indices.contains(localIndex) {
                host.options.localhostLinkDestination = TerminalLinkDestination.allCases[localIndex]
            }
            let externalIndex = externalDestinationControl.indexOfSelectedItem
            if TerminalLinkDestination.allCases.indices.contains(externalIndex) {
                host.options.externalLinkDestination = TerminalLinkDestination.allCases[externalIndex]
            }
        case .terminal:
            let i = history.indexOfSelectedItem
            guard WorkspacePreferences.historySizes.indices.contains(i) else { return }
            host.options.scrollback = WorkspacePreferences.historySizes[i]
        default: return
        }
        host.saveOptions()
    }
    @objc private func changeTheme() {
        guard let host, TerminalMotion.allCases.indices.contains(modes.selectedSegment),
              TypeChoice.allCases.indices.contains(type.indexOfSelectedItem) else { return }
        if !isPrism { host.style.multicolor = projectColors.state == .on }
        host.style.motion = TerminalMotion.allCases[modes.selectedSegment]
        host.style.fontSize = stepper.integerValue
        host.style.font = TypeChoice.allCases[type.indexOfSelectedItem]
        host.applyLook()
    }
    @objc private func customColor() {
        guard let c = well.color.usingColorSpace(.sRGB),let host else { return }
        func byte(_ n:CGFloat) -> Int { Int((min(max(n,0),1)*255).rounded()) }
        host.style.accent = byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
        host.applyLook()
    }
    @objc private func pickFolder() {
        guard let host else { return }
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true
        chooser.canChooseFiles = false
        chooser.directoryURL = host.projectParent
        chooser.prompt = L("Выбрать", "Choose")
        chooser.beginSheetModal(for:self) { [weak self] response in
            guard let self,response == .OK,let url = chooser.url else { return }
            guard FileManager.default.isWritableFile(atPath:url.path) else {
                host.info(L("Для создания проектов нужен доступ на запись в эту папку.", "Write access to this folder is required to create projects."))
                return
            }
            host.rememberParent(url)
            self.refreshOptions()
        }
    }
    @objc private func switchSpace() { close(); host?.switchSpace() }
    @objc private func importSessions() { close(); host?.importHistory() }
    @objc private func openSkills() { close(); host?.skillPanel(multipleProjects:true) }
    @objc private func openGuide() {
        guard let host, attachedSheet == nil else { return }
        beginSheet(AgentGuidePanel(paint:host.paint))
    }

    @objc func restore() {
        guard let host else { return }
        let saved = host.style
        if section == .terminal {
            let initial = DesktopStyle()
            host.style.font = initial.font
            host.style.fontSize = initial.fontSize
            host.style.motion = initial.motion
#if ICHOR
            if !host.rendererRecovery {
                host.setIchor(true)
                renderer.selectedSegment = 0
            }
#endif
            host.options.scrollback = WorkspacePreferences().scrollback
            host.saveOptions()
        } else if section == .appearance {
            if isPrism {
                host.options.artworkBackground = .stars
                host.options.comets = true
                if usesPrismSettings {host.root.applyAppearance(Quartet())}
                host.setAgentInk(2)
                host.personalize(titles:.command,mono:WorkspacePreferences().monospacedUI)
                host.art.panel?.refreshBackground()
                return
            }
            host.style = DesktopStyle()
            host.style.font = saved.font
            host.style.fontSize = saved.fontSize
            host.style.motion = saved.motion
        }
        host.applyLook()
    }
}

// The studio retains the same controls and action handlers as the application.
// Absolute coordinates are in the fixed 520 pt column, never in screen pixels.
private extension SettingsPanel {
    func buildPrismPage(_ section:SettingsSection,_ page:Surface,_ host:Host) {
        switch section {
        case .general: studioGeneral(page)
        case .appearance: studioAppearance(page)
        case .agents: studioAgents(page)
        case .terminal: studioTerminal(page)
        case .browser: studioBrowser(page)
        case .keys: studioKeys(page)
        case .extensions:
            extensionsPage(page,host:host)
            let guide = NSButton(title:"NEKYIA Skill",target:nil,action:nil)
            control(page,guide,"NEKYIA Skill",0,435,180,30,#selector(openGuide))
            SettingsInk.action(guide,icon:"chevron.right")
            guide.alignment = .left
            guide.toolTip = L("Читать и редактировать общие инструкции агентов","Read and edit shared agent instructions")
            control(page,skills,L("Установить навык из GitHub в проекты", "Install Skill from GitHub into Projects"),240,435,280,30,#selector(openSkills))
            skills.title = L("В несколько проектов", "Choose Multiple Projects")
            skills.toolTip = L("Выбрать проекты для установки из GitHub", "Choose projects to install from GitHub")
            SettingsInk.action(skills,icon:"chevron.right")
        case .servers: serversPage = ServersPage(page,host:host)
        case .remote, .statistics: break
        }
    }

    func line(_ view:Surface, _ title:String,_ y:Int, width:Int = 420, x:Int = 0, hint:Bool = false) {
        let field = caption(title,hint ? 12 : 13,hint ? .regular : .medium,
                            hint ? SettingsInk.secondary : SettingsInk.foreground)
        field.frame = CGRect(x:x,y:y,width:width,height:20)
        view.add(field)
    }
    func topic(_ view:Surface, _ title:String, _ y:Int) {
        let field = caption(title,12,.medium,SettingsInk.secondary)
        field.frame = CGRect(x:0,y:y,width:520,height:19)
        view.add(field)
    }
    func setting(_ view:Surface, _ item:SettingsToggle, _ title:String,_ y:Int,_ action:Selector) {
        line(view,title,y+7,width:468)
        control(view,item,title,480,y,40,30,action)
    }
    func studioGeneral(_ page:Surface) {
        topic(page,L("Новые проекты", "New Projects"),4)
        line(page,L("Папка проектов", "Projects Folder"),41,width:185)
        control(page,folder,L("Выбрать папку проектов", "Choose projects folder"),190,34,330,30,#selector(pickFolder))
        SettingsInk.action(folder,icon:"chevron.right")
        folder.isEnabled = !isSettingsPreview
        setting(page,github,L("Создавать приватный репозиторий GitHub", "Create a private GitHub repository"),78,#selector(changeOptions))
        github.toolTip = L("Этот выбор можно изменить при создании проекта.", "You can change this when creating a project.")
        SettingsInk.rule(page,y:116)
        topic(page,L("Уведомления", "Notifications"),127)
        setting(page,sound,L("Звук при ответе оркестратора", "Orchestrator reply sound"),149,#selector(changeOptions))
        setting(page,agentAlerts,L("Уведомления macOS в фоне","macOS notifications in the background"),184,#selector(changeAgentBanners))
        agentAlerts.toolTip = L("Когда агент ждёт ввода или оркестратор ответил.", "When an agent needs input or the orchestrator replies.")
        agentAlerts.isEnabled = host?.testing == false
        SettingsInk.rule(page,y:224)
        topic(page,L("Рабочее пространство", "Workspace"),239)
        let languageTitle = L("Язык интерфейса", "Language")
        line(page,languageTitle,276,width:195)
        control(page,language,languageTitle,205,269,315,30,#selector(changeLanguage))
        SettingsInk.segments(language)
        let saved = host?.testing == true ? PrismLanguage.initial : PrismLanguage.selection(in:.standard)
        language.selectedSegment = PrismLanguage.allCases.firstIndex(of:saved) ?? 0
        restartNote.frame = CGRect(x:0,y:438,width:520,height:20)
        restartNote.alignment = .right
        restartNote.isHidden = saved.resolve(Locale.preferredLanguages) == PrismLanguage.current
        page.addSubview(restartNote)
        line(page,L("Примеры раскладок", "Layout Examples"),317,width:240)
        control(page,examples,L("Переключить проекты и примеры", "Switch between projects and examples"),252,310,268,30,#selector(switchSpace))
        SettingsInk.action(examples,icon:"chevron.right")
        line(page,L("История NEKYIA 1", "NEKYIA 1 History"),358,width:240)
        let sessions = NSButton(title:L("Выбрать беседы", "Choose Conversations"),target:nil,action:nil)
        control(page,sessions,L("Перенести беседы NEKYIA 1", "Import NEKYIA 1 conversations"),252,351,268,30,#selector(importSessions))
        SettingsInk.action(sessions,icon:"chevron.right")
        line(page,L("Разрешения macOS", "macOS Permissions"),399,width:240)
        let permissions = NSButton(title:L("Полный доступ к диску", "Full Disk Access"),target:nil,action:nil)
        control(page,permissions,L("Доступ к файлам в настройках macOS", "File access in macOS settings"),252,392,268,30,#selector(diskAccess))
        SettingsInk.action(permissions,icon:"arrow.up.right")
        if isSettingsPreview {
            for button in [sessions,examples,permissions] {
                button.isEnabled = false
                button.toolTip = L("Доступно в рабочей версии NEKYIA", "Available in the full version of NEKYIA")
            }
        }
    }
    @objc private func changeWorkspaceAppearance(_ sender:NSControl) {
        var value = Quartet.current
        if let sample = sender as? ThemeSample {value.theme = sample.theme}
        else if sender === iconColors {value.colors = iconColors.state == .on}
        else if sender === reduceMotion {value.reduceMotion = reduceMotion.state == .on}
        else if sender === inactiveDim {value.dim = Int(inactiveDim.doubleValue.rounded())}
        else if sender === dividerContrast {value.contrast = Int(dividerContrast.doubleValue.rounded())}
        host?.root.applyAppearance(value)
    }
    func studioAppearance(_ container:Surface) {
        let scroll = Scroller()
        scroll.frame = container.bounds
        container.add(scroll)
        let page = scroll.document
        page.frame.size = CGSize(width:520,height:668)
        let action = #selector(changeWorkspaceAppearance(_:))
        topic(page,L("Тема","Theme"),0)
        for (i,sample) in workspaceThemes.enumerated() {
            control(page,sample,sample.title,i*178,24,164,70,action)
        }
        line(page,L("Шрифт интерфейса","Interface font"),112,width:198)
        control(page,interfaceFont,L("Шрифт интерфейса","Interface Font"),214,105,306,30,#selector(changePrism))
        setting(page,iconColors,L("Цветные значки агентов","Agent icon colors"),144,action)
        setting(page,reduceMotion,L("Меньше движения","Reduce motion"),182,action)
        SettingsInk.rule(page,y:223)
        topic(page,L("Панели терминала","Terminal panes"),236)
        line(page,L("Подписи терминалов","Pane titles"),270,width:198)
        control(page,titleMode,L("Подписи терминалов","Terminal Labels"),214,263,306,30,#selector(changePrism))
        titleMode.toolTip = L("Корона рядом с именем агента отмечает оркестратора.", "The crown next to an agent’s name marks the orchestrator.")
        line(page,L("Цвета вывода агентов","Agent output colors"),309,width:198)
        control(page,inkMode,L("Цвета агентов","Agent Colors"),214,302,306,30,#selector(changeInk))
        [titleMode,interfaceFont,inkMode].forEach(SettingsInk.segments)
        inkMode.toolTip = L("Меняет отображение открытых терминалов агентов. На zsh не влияет.", "Changes how agent output is displayed. Shells keep their own colors.")
        func percentage(_ slider:NSSlider,_ label:NSTextField,_ title:String,_ y:Int) {
            line(page,title,y,width:209)
            control(page,slider,title,214,y-1,251,20,action)
            slider.isContinuous = true
            slider.controlSize = .small
            slider.trackFillColor = PrismChrome.primary
            label.frame = CGRect(x:468,y:y,width:49,height:19)
            label.alignment = .right
            page.add(label)
        }
        percentage(inactiveDim,dimLabel,L("Затемнение фона","Dim inactive panes"),349)
        percentage(dividerContrast,contrastLabel,L("Контраст разделителей","Divider contrast"),387)
        SettingsInk.rule(page,y:428)
        topic(page,L("Фон холста","Canvas background"),443)
        for (i,mode) in ArtworkBackground.allCases.enumerated() {
            let sky=SkyChoice(mode)
            sky.frame=CGRect(x:i*178,y:475,width:164,height:128)
            sky.target=self
            sky.action = #selector(changeSky(_:))
            skies.append(sky)
            page.add(sky)
        }
        page.add(cometRow)
        cometRow.frame = CGRect(x:0,y:612,width:520,height:48)
        setting(cometRow,comets,L("Редкие кометы", "Occasional Comets"),0,#selector(changeSky(_:)))
        comets.toolTip = L("На звёздном фоне иногда пролетает комета.", "A comet occasionally crosses the starry background.")
    }
    func studioTerminal(_ page:Surface) {
        sample.frame = CGRect(x:0,y:3,width:520,height:110)
        sample.layer?.cornerRadius = PrismChrome.radius
        sample.layer?.borderWidth = 1
        page.add(sample)
        sample.add(prompt,sampleText)
        line(page,L("Шрифт терминала", "Terminal Font"),149,width:225)
        type.addItems(withTitles:TypeChoice.allCases.map(\.rawValue))
        control(page,type,L("Шрифт терминала", "Terminal Font"),245,142,275,30,#selector(changeTheme))
        SettingsInk.menu(type)
        line(page,L("Размер", "Size"),196,width:225)
        sizeLabel.frame = CGRect(x:379,y:196,width:103,height:20)
        sizeLabel.textColor = PrismChrome.primary
        sizeLabel.alignment = .right
        page.add(sizeLabel)
        stepper.minValue = 10
        stepper.maxValue = 22
        stepper.valueWraps = false
        control(page,stepper,L("Размер шрифта", "Font Size"),488,189,32,30,#selector(changeTheme))
        line(page,L("Прокрутка и курсор", "Scrolling and Cursor"),245,width:205)
        SettingsInk.segments(modes)
        control(page,modes,L("Прокрутка и курсор", "Scrolling and Cursor"),214,238,306,30,#selector(changeTheme))
#if ICHOR
        let title = L("Движок терминала", "Terminal Engine")
        line(page, title, 294, width: 205)
        SettingsInk.segments(renderer)
        control(page, renderer, title, 214, 287, 306, 30, #selector(changeRenderer))
        renderer.toolTip = L("Смена движка переносит экран и до 1 200 строк истории. Выбор действует и для сервера, и для исполнителей.",
                             "Switching engines copies the screen and up to 1,200 history rows. Applies to remote sessions and workers too.")
        SettingsInk.rule(page,y:331)
#else
        SettingsInk.rule(page,y:304)
#endif
        topic(page,L("История прокрутки", "Scrollback"),346)
        line(page,L("Строк в новом терминале", "Lines in New Terminals"),387,width:302)
        history.addItems(withTitles:["5 000","10 000","20 000","50 000","100 000"])
        control(page,history,L("Строк в новом терминале", "Lines in New Terminals"),321,380,199,30,#selector(changeOptions))
        SettingsInk.menu(history)
        line(page,L("Открытые терминалы сохранят прежний объём истории.", "Open terminals keep their existing scrollback."),416,width:520,hint:true)
    }
    @objc func openAgentFeedback() {
        guard let host, attachedSheet == nil else {return}
        beginSheet(AgentInboxPanel(host:host))
    }
    func studioAgents(_ page:Surface) {
        let feedback = NSButton(title:L("Отзывы агентов","Agent Feedback"),target:nil,action:nil)
        control(page,feedback,feedback.title,0,434,205,30,#selector(openAgentFeedback))
        SettingsInk.action(feedback,icon:"chevron.right")
        feedback.alignment = .left
        line(page,L("Первый агент проекта", "First Project Agent"),11,width:234)
        firstAgent.autoenablesItems = false
        firstAgent.addItem(withTitle:L("Последний выбранный", "Last selected"))
        firstAgent.addItems(withTitles:AgentKind.allCases.map(\.title))
        control(page,firstAgent,L("Агент для новых проектов", "Agent for new projects"),238,4,282,30,#selector(changeOptions))
        SettingsInk.menu(firstAgent)
        setting(page,isolate,L("Отдельные ветки без GitHub", "Separate worktrees without GitHub"),38,#selector(changeOptions))
        setting(page,automaticWorkers,L("Добавлять исполнителей на стол оркестратора", "Add workers to the orchestrator’s desk"),68,#selector(changeCanvasWorkers))
        automaticWorkers.toolTip = L("Если выключить, исполнители появятся только в проекте.", "When off, workers appear only in the project.")
        line(page,L("Доступ агентов", "Agent Access"),110,width:230)
        agentAccess.addItems(withTitles:AgentAccess.allCases.map(\.title))
        control(page,agentAccess,L("Доступ агентов", "Agent access"),238,103,282,30,#selector(changeAgentAccess))
        SettingsInk.menu(agentAccess)
        agentAccess.isEnabled = host?.testing == false
        line(page,L("Для новых запусков на Mac и по SSH. Папка ограничивает Codex и Agentastic.",
                    "New Mac and SSH launches only. Workspace limits Codex and Agentastic."),134,width:520,hint:true)
        line(page,L("В первых двух режимах DAIMON только читает, Pi спрашивает.",
                    "In Ask and Workspace, DAIMON is read-only and Pi asks first."),155,width:520,hint:true)
        SettingsInk.rule(page,y:181)
        line(page,L("Устройство", "Device"),193,width:110)
        agentDevice.autoenablesItems = false
        agentDevice.cell?.lineBreakMode = .byTruncatingTail
        control(page,agentDevice,L("Устройство", "Device"),116,186,294,30,#selector(changeAgentDevice))
        SettingsInk.menu(agentDevice)
        agentRefresh.title = L("Обновить", "Refresh")
        SettingsInk.action(agentRefresh,icon:"arrow.clockwise")
        agentRefresh.alignment = .center
        control(page,agentRefresh,L("Проверить установленные CLI", "Check installed CLIs"),418,186,102,30,#selector(refreshAgentStatuses))
        agentRows.removeAll()
        for (index,kind) in AgentKind.allCases.enumerated() {
            let y = 226+index*20
            let icon = NSImageView()
            icon.frame = CGRect(x:0,y:y-1,width:18,height:18)
            icon.image = glyph(kind.symbol,size:15)
            icon.contentTintColor = PrismChrome.primary
            let title = caption(kind.title,13,.medium,SettingsInk.foreground)
            title.lineBreakMode = .byTruncatingTail
            title.frame = CGRect(x:33,y:y,width:292,height:18)
            let status = caption("",12,.regular,SettingsInk.secondary)
            status.alignment = .right
            status.frame = CGRect(x:340,y:y+1,width:176,height:18)
            page.add(icon,title,status)
            addAgentRow(page,kind:kind,title:title,status:status)
        }
    }
    private func cancelAgentInspection() {
        agentInspectionTask?.cancel()
        agentInspectionTask = nil
        agentRefresh.isEnabled = true
        agentInspectionGeneration &+= 1
    }

    @objc private func changeAgentDevice() {
        let index = agentDevice.indexOfSelectedItem
        if index > 0, agentDestinations.indices.contains(index-1) {
            let destination = agentDestinations[index-1]
            selectedAgentDestination = destination
            startAgentInspection(destination)
        } else {
            selectedAgentDestination = nil
            cancelAgentInspection()
            renderLocalAgentStatuses()
        }
    }

    @objc private func refreshAgentStatuses() {
        if let destination = selectedAgentDestination {
            startAgentInspection(destination)
        } else {
            cancelAgentInspection()
            renderLocalAgentStatuses()
        }
    }

    private func reloadAgentDestinations() {
        guard let host else { return }
        let previous = selectedAgentDestination?.host
        cancelAgentInspection()
        let choices = ServerDestination.choices(host)
        agentDestinations = choices
        agentDevice.removeAllItems()
        agentDevice.addItem(withTitle:L("Этот Mac", "This Mac"))
        for destination in choices {
            agentDevice.addItem(withTitle:destination.name)
            agentDevice.item(at:agentDevice.numberOfItems-1)?.toolTip = destination.host
        }
        if let previous, let index = choices.firstIndex(where: { $0.host == previous }) {
            selectedAgentDestination = choices[index]
            agentDevice.selectItem(at:index+1)
            startAgentInspection(choices[index])
        } else {
            selectedAgentDestination = nil
            agentDevice.selectItem(at:0)
            renderLocalAgentStatuses()
        }
    }

    private func startAgentInspection(_ destination:ServerDestination) {
        cancelAgentInspection()
        let generation = agentInspectionGeneration
        agentRefresh.isEnabled = false
        renderRemoteAgentStatuses(.checking)
        agentInspectionTask = Task { [weak self] in
            let outcome = await Task.detached(priority:.userInitiated) {
                do {
                    let inspected = try destination.inspect()
                    return AgentInspectionOutcome.ready(Set(inspected.0.agents))
                } catch {
                    return AgentInspectionOutcome.failed
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.finishAgentInspection(outcome,destination:destination,generation:generation)
        }
    }

    private func finishAgentInspection(_ outcome:AgentInspectionOutcome,destination:ServerDestination,generation:Int) {
        guard generation == agentInspectionGeneration,
              selectedAgentDestination?.host == destination.host else { return }
        agentInspectionTask = nil
        agentRefresh.isEnabled = true
        switch outcome {
        case .ready(let agents): renderRemoteAgentStatuses(.ready(agents))
        case .failed: renderRemoteAgentStatuses(.failed)
        }
    }

    private func refreshFirstAgentChoices(_ host:Host) {
        // The preference is shared. Availability belongs to the selected device.
        // Do not let an unavailable host replace the saved choice.
        let remote = selectedAgentDestination != nil
        firstAgent.isEnabled = !remote || inspectedAgents != nil
        for (i,kind) in AgentKind.allCases.enumerated() {
            guard let item = firstAgent.item(at:i+1) else { continue }
            item.title = remote && kind == .zsh ? L("Оболочка сервера","Server Shell") : kind.title
            item.isEnabled = remote ? kind.supportsRemote && inspectedAgents?.contains(kind) == true
                                    : host.runtime.binary(kind) != nil
        }
    }

    private func renderLocalAgentStatuses() {
        guard let host else { return }
        inspectedAgents = nil
        refreshFirstAgentChoices(host)
        for row in agentRows {
            let path = host.runtime.binary(row.kind)
            row.title.stringValue = row.kind.title
            row.status.stringValue = path == nil ? L("Не найден", "Not found") : L("Установлен", "Installed")
            row.status.textColor = usesPrismSettings
                ? (path == nil ? PrismChrome.muted : PrismChrome.primary)
                : (path == nil ? .secondaryLabelColor : host.paint.accent)
            row.status.setAccessibilityLabel(row.status.stringValue)
            updateSetup(row,installed:path != nil)
            row.status.toolTip = path
        }
    }

    private func renderRemoteAgentStatuses(_ state:RemoteAgentState) {
        var ready: Set<AgentKind>?
        var waiting: String?
        switch state {
        case .checking: waiting = L("Проверяю…", "Checking…")
        case .failed: waiting = L("Недоступно", "Unavailable")
        case .ready(let agents): ready = agents
        }
        inspectedAgents = ready
        if let host { refreshFirstAgentChoices(host) }
        for row in agentRows {
            row.title.stringValue = row.kind == .zsh ? L("Оболочка сервера", "Server Shell") : row.kind.title
            let localOnly = !row.kind.supportsRemote
            let installed = ready?.contains(row.kind) == true
            if localOnly {
                row.status.stringValue = L("Только на Mac", "This Mac only")
            } else if let waiting {
                row.status.stringValue = waiting
            } else {
                row.status.stringValue = installed ? L("Установлен", "Installed") : L("Не найден", "Not found")
            }
            row.status.textColor = usesPrismSettings
                ? (installed && !localOnly ? PrismChrome.primary : PrismChrome.muted)
                : (installed && !localOnly ? (host?.paint.accent ?? .secondaryLabelColor) : .secondaryLabelColor)
            row.status.setAccessibilityLabel(row.status.stringValue)
            updateSetup(row,installed:localOnly || ready == nil ? nil : installed)
            row.status.toolTip = selectedAgentDestination?.host
        }
    }

    private func addAgentRow(_ page:Surface, kind:AgentKind, title:NSTextField, status:NSTextField) {
        let button = NSButton(title:"",target:self,action:#selector(setupAgent(_:)))
        button.isBordered = false
        button.isHidden = true
        button.alignment = .right
        button.font = .systemFont(ofSize:12,weight:.medium)
        button.contentTintColor = .controlAccentColor
        let right = status.frame.maxX
        title.frame.size.width = 206
        status.frame = CGRect(x:right-248,y:status.frame.minY,width:146,height:18)
        button.frame = CGRect(x:right-95,y:status.frame.minY-1,width:95,height:19)
        page.addSubview(button)
        agentRows.append(AgentStatusRow(kind:kind,title:title,status:status,action:button))
    }

    private func updateSetup(_ row:AgentStatusRow, installed:Bool?) {
        let button = row.action
        button.isHidden = true
        guard let installed, row.kind != .zsh,
              installed || AgentInstaller.installer(row.kind) != nil else { return }
        button.tag = installed ? 1 : 0
        button.title = installed ? L("Настроить","Set Up") : L("Установить","Install")
        let target = selectedAgentDestination?.name ?? L("Этот Mac","This Mac")
        button.toolTip = button.title + " · " + row.kind.title + " · " + target
        button.setAccessibilityLabel(button.toolTip)
        button.isHidden = false
    }

    @objc private func setupAgent(_ sender:NSButton) {
        guard !sender.isHidden, let row = agentRows.first(where:{ $0.action === sender }) else { return }
        presentAgentAction(sender.tag == 1 ? .login : .install, kind:row.kind, destination:selectedAgentDestination)
    }

    private func presentAgentAction(_ action:AgentInstaller, kind:AgentKind, destination:ServerDestination?) {
        guard let host, !host.testing, attachedSheet == nil, selectedAgentDestination == destination else { return }
        let target = destination.map { $0.name + " (" + $0.host + ")" } ?? L("Этот Mac","This Mac")
        let launch:Launch
        do {
            try destination?.verify()
            launch = try action.launch(kind,runtime:host.runtime,server:destination?.host)
        }
        catch { NSAlert(error:error).beginSheetModal(for:self); return }
        let label = action == .install ? L("Установить","Install") : L("Настроить","Set Up")
        let title = label + " · " + kind.title + " · " + target
        if action == .install, let recipe = AgentInstaller.installer(kind) {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = L("Установщик поставщика выполнится на выбранном устройстве.",
                                       "The vendor installer will run on the selected device.") + "\n\n" + recipe
            alert.addButton(withTitle:label)
            alert.addButton(withTitle:L("Отмена","Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard selectedAgentDestination == destination else { return }
        let hint:String
        if action == .install {
            hint = L("Дождись проверки установки. Для входа нажми «Настроить».",
                     "Wait for the installation check, then choose Set Up to sign in.")
        } else if kind == .pi {
            hint = L("Введи /login и выбери провайдера. Для выхода введи /exit.",
                     "Type /login and choose a provider. Type /exit when done.")
        } else {
            hint = L("Следуй подсказкам CLI. Для открытия ссылки нажми ⌘ и кликни по ней.",
                     "Follow the CLI prompts. Use ⌘-click to open a link.")
        }
        let sheet = AgentInstallerPanel(title:title,hint:hint)
        if action == .install {
            sheet.verifyInstallation = { [runtime = host.runtime] in
                guard let destination else { return runtime.binary(kind) != nil }
                return try await Task.detached(priority:.userInitiated) {
                    try destination.inspect().0.agents.contains(kind)
                }.value
            }
        }
        beginSheet(sheet) { [weak self] response in
            guard let self, self.selectedAgentDestination == destination else { return }
            self.refreshAgentStatuses()
            guard response == .OK, action == .install else { return }
            // Revalidate the original destination after AppKit dismisses the installer.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible, self.section == .agents else { return }
                self.presentAgentAction(.login,kind:kind,destination:destination)
            }
        }
        sheet.run(launch,runtime:host.runtime)
    }

    @objc func changeAgentAccess() {
        let index = agentAccess.indexOfSelectedItem
        guard let host, !host.testing, AgentAccess.allCases.indices.contains(index) else { return }
        let choice = AgentAccess.allCases[index]
        if choice == .full && AgentAccess.current != .full &&
            !host.confirm(L("Разрешить полный доступ?", "Allow Full Access?"),
                          L("Агенты смогут выполнять команды и менять доступные файлы вне проекта без подтверждения. Действующие сеансы сохранят свои права.",
                            "Agents can run commands and modify accessible files outside the project without asking. Running sessions keep their permissions."),
                          L("Разрешить", "Allow")) {
            agentAccess.selectItem(withTitle:AgentAccess.current.title)
            return
        }
        UserDefaults.standard.set(choice.rawValue, forKey:AgentAccess.key)
    }
    func studioBrowser(_ page:Surface) {
        preview.frame = CGRect(x:0,y:3,width:520,height:128)
        preview.layer?.masksToBounds = true
        preview.layer?.cornerRadius = PrismChrome.radius
        preview.layer?.borderWidth = 1
        preview.layer?.borderColor = SettingsInk.line.cgColor
        previewCLI.layer?.cornerRadius = 0
        previewCLI.layer?.masksToBounds = true
        previewWeb.layer?.cornerRadius = 0
        preview.add(previewCLI,previewWeb)
        page.add(preview)
        let symbol = NSImageView()
        symbol.frame = CGRect(x:16,y:20,width:20,height:20)
        symbol.image = glyph("terminal",size:16)
        symbol.contentTintColor = PrismChrome.primary
        previewCLI.add(symbol)
        for (index,width) in [49,68,33,57].enumerated() {
            let line=Surface(1)
            line.frame=CGRect(x:18,y:49+index*11,width:width,height:3)
            line.layer?.backgroundColor = NSColor(white:0.29,alpha:1).cgColor
            previewCLI.add(line)
        }
        let site=caption("localhost",12,.regular,PrismChrome.primary)
        site.alignment = .center
        previewWeb.add(site)
        line(page,L("Ширина браузера", "Browser width"),168,width:188)
        widthControl.minValue = 25
        widthControl.maxValue = 80
        widthControl.isContinuous = true
        control(page,widthControl,L("Ширина браузера", "Browser width"),194,161,258,30,#selector(slide(_:)))
        widthLabel.frame = CGRect(x:453,y:168,width:63,height:20)
        widthLabel.textColor = PrismChrome.primary
        widthLabel.alignment = .right
        widthLabel.font = .monospacedDigitSystemFont(ofSize:13,weight:.medium)
        page.add(widthLabel)
        setting(page,newTab,L("Открывать новые адреса в отдельных вкладках", "Open new addresses in separate tabs"),212,#selector(changeOptions))
        SettingsInk.rule(page,y:275)
        topic(page,L("Ссылки из терминала", "Links from Terminal"),306)
        line(page,L("Localhost на Mac и Linux", "Localhost on Mac and Linux"),348,width:285)
        control(page,localhostDestinationControl,L("Куда открывать localhost из терминала", "Where to open localhost links from Terminal"),291,342,225,30,#selector(changeOptions))
        SettingsInk.menu(localhostDestinationControl)
        line(page,L("Внешние сайты", "External Sites"),393,width:285)
        control(page,externalDestinationControl,L("Куда открывать внешние сайты из терминала", "Where to open external links from Terminal"),291,387,225,30,#selector(changeOptions))
        SettingsInk.menu(externalDestinationControl)
    }
    func studioKeys(_ page:Surface) {
        keyMode.selectedSegment=0
        SettingsInk.segments(keyMode)
        control(body,keyMode,L("Способ управления", "Control Method"),541,25,215,30,#selector(changeKeyMode))
        page.add(shortcuts,gestures)
        shortcuts.frame = page.bounds
        gestures.frame = page.bounds
        changeKeyMode()
        let groups:[(String,[(String,String)])] = [
            (L("Навигация", "Navigation"),[(L("Поиск по проектам и терминалам", "Search Projects and Terminals"),"⌘ K"),(L("Обзор", "Overview"),"⌘ 1"),(L("Мой стол", "My Desk"),"⌘ 2"),
                (L("Граф проекта", "Project Graph"),"⌥ ⌘ G"),
                (L("Боковая панель", "Sidebar"),"⌘ B"),(L("Настройки", "Settings"),"⌘ ,")]),
            (L("Проекты и терминалы", "Projects and Terminals"),[(L("Новый проект", "New Project"),"⌘ N"),(L("Открыть папку", "Open Folder"),"⌘ O"),(L("Новый агент", "New Agent"),"⇧ ⌘ T"),
                (L("Терминал или вкладка браузера", "Terminal or Browser Tab"),"⌘ T"),(L("Прикрепить файлы", "Attach Files"),"⇧ ⌘ O"),(L("Браузер", "Browser"),"⌥ ⌘ B")]),
            (L("Окна", "Windows"),[(L("Закрепить или открепить окно", "Pin or Unpin Window"),"⌘ D"),(L("Развернуть или вернуть окно", "Maximize or Restore Window"),"⌘ ↩"),
                (L("Все столы или расстановка окон", "All Desks or Arrange Windows"),"⌘ 0"),(L("Показать подписи терминалов", "Show Terminal Labels"),L("Удерживать ⌘", "Hold ⌘")),
                (L("Перенести терминал", "Move Terminal"),L("⇧ + мышь", "⇧ + mouse"))])]
        var y=4
        let doc = shortcuts.document
        for (name,entries) in groups {
            if y > 4 { SettingsInk.rule(doc,y:CGFloat(y+6),width:506); y += 29 }
            topic(doc,name,y)
            y += 33
            for (title,key) in entries {
                line(doc,title,y,width:342)
                let value=caption(key,13,.medium,PrismChrome.primary)
                value.frame=CGRect(x:347,y:y,width:157,height:20)
                value.alignment = .right
                doc.add(value)
                y += 33
            }
        }
        doc.frame=CGRect(x:0,y:0,width:520,height:y)
        topic(gestures,L("Смена стола", "Desk Switching"),4)
        setting(gestures,deskOptionSwipe,L("⌥ и свайп двумя пальцами", "⌥ and two-finger swipe"),37,#selector(changeGestures))
        setting(gestures,deskBarSwipe,L("Свайп двумя пальцами по верхней панели", "Two-finger swipe on the top bar"),89,#selector(changeGestures))
        SettingsInk.rule(gestures,y:147)
        topic(gestures,L("Все столы", "All Desks"),176)
        setting(gestures,deskPinch,L("Свести два пальца на трекпаде", "Pinch two fingers on the trackpad"),209,#selector(changeGestures))
        SettingsInk.rule(gestures,y:267)
        topic(gestures,L("Окна", "Windows"),296)
        setting(gestures,threeFingerMove,L("Перемещать окна тремя пальцами", "Move windows with three fingers"),329,#selector(changeGestures))
        line(gestures,L("Свайп четырьмя пальцами остаётся за macOS.", "Four-finger swipes stay with macOS."),405,width:520,hint:true)
    }
    @objc private func changeKeyMode() {
        shortcuts.isHidden = keyMode.selectedSegment != 0
        gestures.isHidden = !shortcuts.isHidden
        recalculateKeyViewLoop()
    }
}
