import AppKit

/// Read-only inspector. Opening it does not post to the project channel.
final class GraphInspector:Surface {
    private let title = caption("",15,.semibold,PrismChrome.text)
    private let subtitle = caption("",11.5,.regular,PrismChrome.secondary)
    private lazy var close = Tool("xmark",L("Закрыть","Close"),PrismChrome.secondary) { [weak self] in self?.dismiss?() }
    private let tabs = NSSegmentedControl(labels:[L("Обзор","Overview"),L("Код","Code"),L("История","History")],
                                          trackingMode:.selectOne, target:nil, action:nil)
    private let scroll = NSScrollView()
    private let textView = NSTextView(frame:.zero)
    private let first = NSButton()
    private let second = NSButton()
    private var action:(()->Void)?
    private var alternate:(()->Void)?
    private var loading:Task<Void,Never>?
    private var summary = "", source = "", history = ""
    private var currentPath:String?
    var dismiss:(()->Void)?

    override init(_ radius:CGFloat = 0) {
        super.init(radius)
        layer?.backgroundColor = NSColor(hex:0x080809).cgColor
        add(title,subtitle,close,tabs,scroll,first,second)
        tabs.target = self
        tabs.action = #selector(switchTab)
        tabs.selectedSegment = 0
        tabs.segmentStyle = .rounded
        tabs.segmentDistribution = .fillEqually
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.minSize = .zero
        textView.maxSize = NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        for (i,button) in [first,second].enumerated() {
            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.backgroundColor = (i == 0 ? PrismChrome.chosen : PrismChrome.control).cgColor
            button.layer?.cornerRadius = 7
            button.font = Prism.font(13,.medium)
            button.contentTintColor = PrismChrome.text
            button.target = self
            button.action = #selector(runAction(_:))
        }
    }
    required init?(coder:NSCoder) {fatalError()}
    @objc private func runAction(_ sender:NSButton) { if sender === first {action?()} else {alternate?()} }
    func stop() { loading?.cancel(); loading = nil; currentPath = nil }
    func present(name:String,caption:String,body:String,root:URL? = nil,file:String? = nil,
                 primary:String? = nil,perform:(()->Void)? = nil,
                 secondary:String? = nil,other:(()->Void)? = nil) {
        let same = file != nil && currentPath == file
        stop()
        title.stringValue = name
        title.toolTip = name
        subtitle.stringValue = caption
        subtitle.toolTip = caption
        summary = body
        first.title = primary ?? ""
        second.title = secondary ?? ""
        first.isHidden = primary == nil
        second.isHidden = secondary == nil
        action = perform; alternate = other
        tabs.isHidden = file == nil
        if !same { tabs.selectedSegment = 0 }
        source = L("Читаю файл…","Reading file…")
        history = L("Читаю историю…","Reading history…")
        switchTab()
        needsLayout = true
        guard let file, let root else {return}
        currentPath = file
        loading = Task { [weak self] in
            let result = await Task.detached(priority:.userInitiated) {
                try? GraphSource.read(root:root,path:file)
            }.value
            guard let self, !Task.isCancelled, currentPath == file else {return}
            source = result.map { $0.code + ($0.truncated ? L("\n\n… Показано начало файла","\n\n… Preview truncated") : "") }
                ?? L("Файл недоступен для просмотра.","Preview unavailable.")
            history = result?.history.isEmpty == false ? result!.history.joined(separator:"\n\n") :
                L("Нет доступной истории Git для этого файла.","No Git history available for this file.")
            if tabs.selectedSegment != 0 {switchTab()}
        }
    }

    @objc private func switchTab() {
        let code = tabs.selectedSegment == 1
        let style = NSMutableParagraphStyle()
        style.lineSpacing = code ? 2 : 3
        style.lineBreakMode = .byWordWrapping
        let string = code ? source : tabs.selectedSegment == 2 ? history : summary
        let body = NSMutableAttributedString(string:string,attributes:[
            .foregroundColor:PrismChrome.primary, .paragraphStyle:style,
            .font:code ? NSFont.monospacedSystemFont(ofSize:11.5,weight:.regular) : Prism.font(13,.regular)])
        if !code {
            for paragraph in string.components(separatedBy:"\n\n") {
                guard let line = paragraph.firstIndex(of:"\n") else {continue}
                let name = String(paragraph[..<line])
                if !name.isEmpty && name.count <= 48 {
                    body.addAttributes([.font:Prism.font(12,.semibold),.foregroundColor:PrismChrome.text],
                                       range:(string as NSString).range(of:name))
                }
            }
        }
        textView.textStorage?.setAttributedString(body)
        textView.setSelectedRange(NSRange(location:0,length:0))
        scroll.contentView.scroll(to:.zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    override func layout() {
        super.layout()
        let w = bounds.width-36
        title.frame = CGRect(x:18,y:17,width:w-32,height:21)
        subtitle.frame = CGRect(x:18,y:42,width:w,height:17)
        close.frame = CGRect(x:bounds.width-42,y:12,width:29,height:29)
        tabs.frame = CGRect(x:16,y:71,width:w+4,height:27)
        let top:CGFloat = tabs.isHidden ? 78 : 116
        var bottom = bounds.height-16
        for button in [second,first] where !button.isHidden {
            button.frame = CGRect(x:18,y:bottom-34,width:w,height:34)
            bottom -= 42
        }
        scroll.frame = CGRect(x:18,y:top,width:w,height:max(1,bottom-top-8))
        textView.setFrameSize(NSSize(width:scroll.contentSize.width,height:max(scroll.contentSize.height,textView.frame.height)))
        textView.sizeToFit()
    }
    override func draw(_ dirtyRect:NSRect) {
        PrismChrome.line.setFill()
        CGRect(x:0,y:0,width:1,height:bounds.height).fill()
    }
}
