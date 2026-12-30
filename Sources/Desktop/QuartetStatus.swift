import AppKit

struct QuartetGit: Sendable {
    let branch: String
    let files: Int
    let paths: [String]
    var totals: (added:Int, removed:Int)?

    // With -z and --no-renames, paths may contain tabs or newlines but never a NUL.
    static func numstat(_ bytes:Data) -> (Int,Int)? {
        guard bytes.last == 0 else {return nil}
        var added = 0, removed = 0
        for record in bytes.split(separator:0) {
            let fields = record.split(separator:9,maxSplits:2,omittingEmptySubsequences:false)
            guard fields.count == 3, !fields[2].isEmpty else {return nil}
            if fields[0].elementsEqual([45]), fields[1].elementsEqual([45]) {continue}
            guard let a = Int(String(decoding:fields[0],as:UTF8.self)), a >= 0, a <= Int.max - added,
                  let b = Int(String(decoding:fields[1],as:UTF8.self)), b >= 0, b <= Int.max - removed else {return nil}
            added += a
            removed += b
        }
        return added > 0 || removed > 0 ? (added,removed) : nil
    }

    static func read(_ url:URL) throws -> QuartetGit {
        let repo = PrismGitRepository(projectURL:url)
        let snapshot = try repo.loadSnapshot(includeHistory:false)
        var summary = QuartetGit(branch:snapshot.branch.displayName,files:snapshot.changes.count,paths:snapshot.watchPaths)
        guard let runner = repo.runner, !snapshot.changes.isEmpty, let oid = snapshot.branch.oid,
              PrismGitRepository.isValidOID(oid) else {return summary}
        let args = PrismGitRunner.baseArguments(filterDrivers:snapshot.filterDrivers) +
            ["diff","--no-color","--no-ext-diff","--no-textconv","--numstat","--no-renames","-z",oid,"--"]
        if let result = try? runner.run(args,at:snapshot.repositoryRoot,timeout:2,outputLimit:512*1024),
           result.status == 0, !result.timedOut, !result.truncated {
            summary.totals = numstat(result.stdout)
        }
        return summary
    }
}

private final class ReviewSheet: NSPanel {
    init(_ project:Project,host:Host) {
        let size = host.window.contentLayoutRect.size
        let rect = CGRect(x:0,y:0,width:min(1080,max(610,size.width-56)),height:min(740,max(400,size.height-96)))
        super.init(contentRect:rect,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        title = L("Изменения в ","Review · ") + project.title
        minSize = NSSize(width:610,height:400)
        appearance = NSAppearance(named:.darkAqua)
        let root = Surface()
        root.frame = rect
        root.layer?.backgroundColor = PrismChrome.bar.cgColor
        let panel = PrismGitPanel(project:project)
        panel.frame = CGRect(x:0,y:0,width:rect.width,height:rect.height-46)
        panel.autoresizingMask = [.width,.height]
        panel.onOpen = { [weak host,weak self] path in
            guard let host, let self else {return}
            host.window.endSheet(self)
            host.window.canvas?.openObject(.editor,project:project.id,path:path)
        }
        let done = NSButton(title:L("Готово","Done"),target:self,action:#selector(cancelOperation(_:)))
        done.frame = CGRect(x:rect.width-98,y:rect.height-38,width:86,height:30)
        done.autoresizingMask = [.minXMargin,.minYMargin]
        root.add(panel,done)
        contentView = root
        panel.refresh()
    }
    override func cancelOperation(_ sender:Any?) { sheetParent?.endSheet(self) }
}

// One status strip follows the focused project between its window and My Desk.
// No polling or remote reads. Paired stations load their diff only on an explicit Review.
final class QuartetStatus: Surface {
    private let state = caption("",12,.regular,PrismChrome.primary)
    private let dot = Surface(3)
    private let divider = Surface()
    private let branch = caption("",12,.regular,PrismChrome.secondary)
    private let icon = NSImageView()
    private let review = NSButton()
    private weak var host:Host?
    private var projectID:UUID?
    private var localURL:URL?
    private var git:QuartetGit?
    private var focused:UUID?
    private var generation = 0
    private var reading = false
    private var pending = false
    private lazy var watcher = PrismGitWatcher(latency:0.85) { [weak self] in
        Task { @MainActor in self?.reload() }
    }
    init() {
        super.init()
        icon.image = glyph("prism.git",size:12)
        icon.contentTintColor = PrismChrome.secondary
        divider.layer?.backgroundColor = PrismChrome.line.cgColor
        review.isBordered = false
        review.wantsLayer = true
        review.layer?.backgroundColor = PrismChrome.chosen.cgColor
        review.layer?.borderColor = NSColor(white:1,alpha:0.07).cgColor
        review.layer?.borderWidth = 1
        review.layer?.cornerRadius = 6
        review.target = self
        review.action = #selector(openReview)
        add(dot,state,divider,icon,branch,review)
    }
    required init?(coder:NSCoder) {fatalError()}

    func follow(_ host:Host, id:UUID?, project:Project?) {
        self.host = host
        focused = id
        updateActivity()
        let owner = project.flatMap { $0.hasProjectTools && !host.examples ? $0 : nil }
        let url = owner.flatMap { $0.station == nil && $0.remote == nil ? $0.url : nil }
        guard projectID != owner?.id || localURL != url else {return}
        generation += 1
        watcher.stop()
        projectID = owner?.id
        localURL = url
        reading = false
        pending = false
        git = nil
        updateReview()
        reload()
    }
    func updateActivity() {
        let pane = focused.flatMap {host?.root.stage.terminal($0)}
        let status:AgentActivity = pane?.failed == true ? .failed :
            pane?.started == true && pane?.available == false && pane?.opening == false ? .offline : pane?.activity ?? .idle
        let label = pane == nil ? "" : status == .idle ? L("Готов","Ready") : status.label
        guard label != state.stringValue else {return}
        state.stringValue = label
        state.setAccessibilityLabel(label)
        let ink = switch status {
        case .failed: 0xe58981
        case .offline: 0x96969c
        case .waiting: 0xdeb576
        case .working: 0x91bff2
        case .idle, .reply: 0x86c6a5
        }
        dot.layer?.backgroundColor = NSColor(hex:ink).cgColor
        superview?.needsLayout = true
    }
    private func reload() {
        guard let url = localURL else {return}
        if reading {pending = true; return}
        reading = true
        let token = generation
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority:.utility) {try? QuartetGit.read(url)}.value
            guard let self, self.generation == token else {return}
            self.reading = false
            self.git = result
            if let result {self.watcher.update(paths:result.paths)}
            self.updateReview()
            if self.pending { self.pending = false; self.reload() }
        }
    }
    var canReview:Bool {projectID != nil && (git != nil || localURL == nil)}
    @objc func openReview() {
        guard let host, let projectID, let project = host.workspace.project(projectID), host.window.attachedSheet == nil else {return}
        host.window.beginSheet(ReviewSheet(project,host:host)) { [weak self] _ in self?.reload() }
    }
    private func updateReview() {
        branch.stringValue = git?.branch ?? ""
        branch.toolTip = git?.branch
        let label = NSMutableAttributedString()
        func append(_ value:String,_ color:NSColor,mono:Bool = false) {
            let font = mono ? NSFont.monospacedDigitSystemFont(ofSize:12,weight:.regular) : Prism.font(12)
            label.append(NSAttributedString(string:value,attributes:[.foregroundColor:color,.font:font]))
        }
        if let totals = git?.totals {
            append("+\(totals.added)  ",NSColor(hex:0x86c6a5),mono:true)
            append("−\(totals.removed)",NSColor(hex:0xe58981),mono:true)
            append("    |    ",PrismChrome.muted)
        } else if let count = git?.files, count > 0 {
            append("\(count)    |    ",PrismChrome.primary)
        }
        append(L("Обзор","Review"),PrismChrome.text)
        review.attributedTitle = label
        review.setAccessibilityLabel(label.string)
        review.toolTip = L("Изменения Git · строки отслеживаемых файлов относительно HEAD","Git changes · tracked lines compared with HEAD")
        superview?.needsLayout = true
    }

    // Drop branch, then activity, before sacrificing the title or overflowing into controls.
    func place(end:CGFloat, available:CGFloat) -> CGFloat {
        let reviewWidth = canReview ? ceil(review.attributedTitle.size().width)+22 : 0
        let statusWidth = state.stringValue.isEmpty ? 0 : ceil(state.intrinsicContentSize.width)+18
        let branchWidth = min(154,ceil(branch.intrinsicContentSize.width)+24)
        let showReview = canReview && available >= reviewWidth
        let showState = statusWidth > 0 && available >= statusWidth + reviewWidth + 25
        let showBranch = showReview && !branch.stringValue.isEmpty && available >= reviewWidth + branchWidth + statusWidth + 44
        var x:CGFloat = 0
        state.isHidden = !showState
        dot.isHidden = !showState
        divider.isHidden = !showState || !showReview
        if showState {
            dot.frame = CGRect(x:0,y:11,width:6,height:6)
            state.frame = CGRect(x:10,y:5,width:statusWidth-10,height:18)
            x = statusWidth
            if showReview {
                divider.frame = CGRect(x:x+7,y:6,width:1,height:16)
                x += 21
            }
        }
        branch.isHidden = !showBranch
        icon.isHidden = !showBranch
        if showBranch {
            icon.frame = CGRect(x:x,y:7,width:14,height:14)
            branch.frame = CGRect(x:x+18,y:5,width:branchWidth-18,height:18)
            x += branchWidth+9
        }
        review.isHidden = !showReview
        if showReview {
            review.frame = CGRect(x:x,y:0,width:reviewWidth,height:28)
            x += reviewWidth
        }
        isHidden = x == 0
        frame = CGRect(x:end-x,y:12,width:x,height:28)
        return end-x
    }
}
