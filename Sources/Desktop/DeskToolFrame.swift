import AppKit

/// The header has its own hit area. It never covers a tab, text or a file action.
final class DeskToolFrame: Surface {
    private weak var lab: CanvasLab?
    private let id: UUID
    private let body: NSView
    private let label = caption("",12,.medium,PrismChrome.secondary)
    private let close: Tool
    private let more: Tool
    private let editorTools:[Tool]
    private var headerHeight: CGFloat { min(PrismChrome.labelHeight, bounds.height) }

    init(lab: CanvasLab, id: UUID, view: NSView, object: CanvasObject) {
        self.lab = lab
        self.id = id
        body = view
        editorTools = (view as? PrismEditorPanel)?.deskTools ?? []
        let title = object.kind.title
        let help = L("Закрыть панель «\(title)»", "Close \(title) pane")
        close = Tool("xmark", help + (object.kind == .web ? "" : "   ⌘W"), PrismChrome.secondary, size: 12) { [weak lab] in
            lab?.closeObject(id)
        }
        more = Tool("ellipsis", L("Действия с панелью", "Pane actions"), PrismChrome.secondary, size: 14) { [weak lab] in
            guard let lab else { return }
            lab.terminalMenu(id).popUp(positioning:nil, at:lab.host.window.mouseLocationOutsideOfEventStream, in:nil)
        }
        super.init()
        layer?.masksToBounds = true
        layer?.backgroundColor = PrismChrome.labelFill.cgColor
        label.lineBreakMode = .byTruncatingMiddle
        close.styleToolbar()
        more.styleToolbar()
        add(body,label)
        editorTools.forEach {addSubview($0)}
        add(more,close)
        setAccessibilityRole(.group)
        describe()
    }
    required init?(coder:NSCoder) { fatalError() }
    func describe() {
        guard let lab else {return}
        let title = lab.title(id)
        if label.stringValue != title {
            label.stringValue = title
            label.toolTip = (body as? PrismEditorPanel)?.path ?? title
            setAccessibilityLabel(title)
        }
        label.textColor = lab.editingTool == id ? PrismChrome.text : PrismChrome.secondary
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = headerHeight
        var end = w-3
        func place(_ tool:Tool, shown:Bool) {
            tool.isHidden = !shown
            guard shown else {return}
            end -= 28
            tool.frame = CGRect(x:max(0,end),y:0,width:28,height:h)
            end -= 2
        }
        place(close,shown:true)
        place(more,shown:w >= (editorTools.isEmpty ? 108 : 192))
        for tool in editorTools.reversed() { place(tool,shown:end >= 108) }
        label.frame = CGRect(x:12,y:floor((h-18)/2),width:max(0,end-16),height:18)
        let rect = CGRect(x:0,y:h,width:w,height:max(0,bounds.height-h))
        if body.frame != rect { body.frame = rect }
    }
    override func menu(for event:NSEvent) -> NSMenu? {
        guard convert(event.locationInWindow, from:nil).y < headerHeight else {return nil}
        return lab?.terminalMenu(id)
    }
    override func mouseDown(with event:NSEvent) {
        if event.clickCount == 2 && convert(event.locationInWindow,from:nil).y < headerHeight { lab?.togglePane(id) }
    }
}

extension CanvasLab {
    func toolFrame(_ id:UUID) -> NSView? {
        guard let object = objects[id], let content = panel(id) else {return nil}
        guard deskMode else {return content}
        if let frame = toolFrames[id] { frame.describe(); return frame }
        let frame = DeskToolFrame(lab:self,id:id,view:content,object:object)
        toolFrames[id] = frame
        return frame
    }
}
