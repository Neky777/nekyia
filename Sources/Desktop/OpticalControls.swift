#if PRISM_OPTICS
import AppKit

extension Host {
    func showOptics(_ mode:OpticalControls.Mode) {
        if quickOpen == nil {openSearch()}
        quickOpen?.optics?.switchTo(mode)
    }
}

@MainActor
final class OpticalControls: NSObject {
    enum Mode: Int, CaseIterable {
        case search, desks, tools
        var title:String { ["Поиск","Столы","Добавить"][rawValue] }
    }
    private unowned let panel: QuickOpenPanel
    private unowned let host: Host
    private unowned let base: Surface
    private let entries: [QuickResult]
    private let rail = Surface()
    private let line = Surface()
    private let grip = Grip()
    private var actions = [NSMenuItem]()
    private var menus = [NSMenu]()
    private var buttons = [NSButton]()
    private let toggle = NSButton()
    private var offset: CGPoint?
    private var drag: CGPoint?
    private(set) var lens: OpticalLens?
    private(set) var items: [QuickResult]
    private(set) var mode = Mode.search
    private static var preferred = true
    private static var permitted:Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency &&
            !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
    static var enabled: Bool {preferred && permitted}
    static func toggle(in host:Host) {
        guard isOpticsLab,permitted else {return}
        preferred.toggle()
        if isBarLab {
            host.root.needsLayout=true
            host.root.layoutSubtreeIfNeeded()
        } else {host.root.sidebar.syncLens()}
        host.quickOpen?.optics?.update()
    }
    var glass: Bool { Self.preferred && available }
    private var available:Bool {lens != nil && Self.permitted}
    var placeholder:String {
        switch mode {
        case .search: return "Проект, терминал или действие"
        case .desks: return "Найти стол"
        case .tools: return menus.count>1 ? "Другой проект" : "Добавить на стол"
        }
    }
    init(_ panel:QuickOpenPanel,host:Host,base:Surface,entries:[QuickResult]) {
        self.panel=panel;self.host=host;self.base=base;self.entries=entries;items=entries
        super.init()
        lens = OpticalLens(host:host)
        if let lens {base.addSubview(lens,positioned:.below,relativeTo:nil)}
        line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        base.add(rail)
        rail.add(line,grip)
        grip.ink = PrismChrome.muted
        grip.toolTip = "Перетащить над терминалом"
        grip.drag = { [weak self] point in
            guard let self else {return}
            guard let point else {drag=nil;return}
            let m=self.panel.convertPoint(toScreen:point)
            if drag == nil {drag=CGPoint(x:m.x-self.panel.frame.minX,y:m.y-self.panel.frame.maxY)}
            guard let drag else {return}
            offset=CGPoint(x:m.x-drag.x,y:m.y-drag.y)
            self.panel.setFrame(position(self.panel.frame,actual:true),display:true)
            update()
        }
        for mode in Mode.allCases {
            let button=NSButton(title:mode.title,target:self,action:#selector(change(_:)))
            button.tag=mode.rawValue
            button.toolTip="⌘\(mode.rawValue+1)"
            configure(button)
            buttons.append(button)
        }
        toggle.target=self;toggle.action = #selector(compare);toggle.title="Стекло"
        configure(toggle)
        toggle.toolTip="Сравнить со сплошным фоном   ⌘G"
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(update),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(update),name:NSWindow.didResizeNotification,object:host.window)
        NotificationCenter.default.addObserver(self,selector:#selector(update),name:NSWindow.didMoveNotification,object:panel)
        style()
    }
    private func configure(_ b:NSButton) {
        b.isBordered=false;b.focusRingType = .none;b.refusesFirstResponder=true
        b.font=Prism.font(12,.medium); b.setButtonType(.momentaryChange)
        rail.add(b)
    }
    private func style(){
        base.layer?.cornerCurve = .circular
        base.layer?.cornerRadius=21
        base.layer?.masksToBounds=true
        base.layer?.borderWidth=glass ? 0:1
        base.layer?.backgroundColor=NSColor(white:0.044,alpha:1).cgColor
        lens?.isHidden = !glass
        if !glass {lens?.stop()}
        for b in buttons {b.contentTintColor = b.tag==mode.rawValue ? .white:PrismChrome.muted}
        toggle.isEnabled=available
        toggle.contentTintColor=glass ? .white:PrismChrome.muted
        toggle.title=glass ? "Стекло" : "Без стекла"
        toggle.image = glyph(glass ? "eye" : "eye.slash",size:12)
        toggle.imagePosition = .imageLeading
    }
    @objc func compare() {
        guard available else {return}
        Self.toggle(in:host)
    }
    @objc private func change(_ sender:NSButton) { if let m=Mode(rawValue:sender.tag){switchTo(m)} }
    func switchTo(_ next:Mode) {
        if next != mode {offset=nil}
        mode=next
        switch mode {
        case .search: menus=[]
        case .desks: menus=[host.deskMenu()]
        case .tools: menus=[host.window.canvas?.addMenu() ?? host.addWindowMenu()]
        }
        populate()
    }
    private func populate() {
        items=[];actions=[]
        if let menu=menus.last {
            if menus.count>1 {items.append(QuickResult(.optical(-1),"Назад","","chevron.left"))}
            for item in menu.items where !item.isSeparatorItem && !item.isHidden && item.isEnabled && (item.action != nil || item.submenu != nil) {
                let tag=actions.count
                actions.append(item)
                let label=item.title.components(separatedBy:"   ")
                let symbol = mode == .desks ? "rectangle.3.group" : "chevron.right"
                let detail = item.submenu == nil ? label.dropFirst().joined(separator:" ") : "›"
                let suffix = detail.hasPrefix("·") ? String(detail.dropFirst()).trimmingCharacters(in:.whitespaces) : detail
                items.append(QuickResult(.optical(tag),label[0],item.state == .on ? "Текущий" : suffix,symbol))
            }
        } else {items=entries}
        panel.resetOpticalInput()
    }
    func mark(for target: QuickResult.Target) -> NSImage? {
        if case .optical(let i)=target, actions.indices.contains(i) { return actions[i].image }
        return nil
    }
    func invoke(_ index:Int) {
        if index == -1,menus.count>1 {menus.removeLast(); populate(); return}
        guard actions.indices.contains(index) else {return}
        let item=actions[index]
        if let sub=item.submenu {menus.append(sub);populate();return}
        guard let action=item.action else {return}
        panel.close()
        NSApp.sendAction(action,to:item.target,from:item)
    }
    func handle(_ event:NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command,.option,.shift,.control]) == [.command] else {return false}
        switch event.keyCode {
        case 5: compare()
        case 18: switchTo(.search)
        case 19: switchTo(.desks)
        case 20: switchTo(.tools)
        default: return false
        }
        return true
    }
    func position(_ candidate:CGRect,actual:Bool=false) -> CGRect {
        let bounds = host.window.frame
        let w:CGFloat = mode == .search ? 576:400
        let h=candidate.height+(actual ? 0:43)
        let left = bounds.minX+(host.root.navigation.isHidden ? 40:PrismChrome.railWidth(bounds.width)+36)
        let x=offset?.x ?? (mode == .search ? bounds.midX-w/2 : mode == .desks ? left : bounds.maxX-w-19)
        let top=offset?.y ?? (mode == .search ? candidate.maxY : bounds.maxY-57)
        return CGRect(x:floor(max(bounds.minX+8,min(x,bounds.maxX-w-8))),
                      y:floor(max(bounds.minY+6,min(top-h,bounds.maxY-h-48))),width:w,height:h)
    }
    @objc func update() {
        let w=panel.frame.width,h=panel.frame.height
        guard w > 0 && h > 0 else {return}
        rail.frame=CGRect(x:0,y:h-50,width:w,height:48)
        line.frame=CGRect(x:16,y:0,width:w-32,height:1)
        grip.frame=CGRect(x:12,y:5,width:28,height:36)
        var x:CGFloat=43
        for (i,b) in buttons.enumerated() {
            let bw:CGFloat=[56,58,79][i]
            b.frame=CGRect(x:x,y:7,width:bw,height:32);x+=bw+1
        }
        toggle.frame=CGRect(x:w-126,y:7,width:110,height:32)
        style()
        if glass {lens?.updateSources()}
    }
    func stop(){
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        lens?.stop()
    }
}
#endif
