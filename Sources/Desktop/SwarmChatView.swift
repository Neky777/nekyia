import AppKit

// Names and roster numbers are display aliases. Only the member ID routes a message.
private struct ChatPeer: Equatable {
    let id: String
    let profile: String
    let number: Int
    let firstName: String?

    static var all: Self { Self(id: "all", profile: "", number: 0, firstName: nil) }
    private var base: String { String(profile.prefix { $0 != ":" && $0 != "#" }) }
    private var agent: AgentKind? { AgentKind(rawValue: base.lowercased()) }
    var symbol: String { number == 0 ? "person.3" : agent?.symbol ?? "terminal" }
    var agentTitle: String { agent?.title.split(separator: " ").first.map(String.init) ?? base }
    var name: String {
        if number == 0 { return L("Всем", "Everyone") }
        let title = agentTitle
        if let firstName { return firstName + " · " + title }
        return (title.isEmpty ? L("Участник", "Peer") : title) + " #\(number)"
    }

    func matches(_ query: String, exact: Bool = false) -> Bool {
        if query.isEmpty { return !exact }
        let aliases = number == 0 ? ["all", "всем", "everyone"] :
            [base, firstName ?? "\(number)", "\(base)#\(number)", "\(number)", "#\(number)"]
        return aliases.contains { exact ? $0.lowercased() == query : $0.lowercased().hasPrefix(query) }
    }
}

private func chatExcerpt(_ text: String) -> String {
    let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return line.count > 120 ? String(line.prefix(119)) + "…" : line
}

private extension SwarmEvent {
    func sender(in peers: [ChatPeer]) -> (name: String, symbol: String) {
        switch kind {
        case .user: return (L("Вы", "You"), "person")
        case .system: return (L("Рой", "Swarm"), "person.3")
        case .peer:
            if let peer = peers.first(where: { $0.id == member }) { return (peer.name, peer.symbol) }
            // Old feeds identify a peer by "n · profile" and have no member ID.
            let parts = author.components(separatedBy: " · ")
            if parts.count == 2, let n = Int(parts[0]), n > 0 {
                let peer = ChatPeer(id: "", profile: parts[1], number: n, firstName: nil)
                return (peer.name, peer.symbol)
            }
            let agent = AgentKind(rawValue: String(author.prefix { $0 != ":" }))
            return (agent?.title ?? author, agent?.symbol ?? "terminal")
        }
    }

    func destination(in peers: [ChatPeer]) -> String {
        if kind == .system { return "" }
        switch to {
        case "user": return L("→ Вам", "→ You")
        case "all": return ""
        case nil: return ""
        default: return "→ " + (peers.first { $0.id == to }.map { $0.firstName ?? $0.name } ?? L("Участнику", "Peer"))
        }
    }
}

// Truncating AppKit labels may report a compressed intrinsic size.
@MainActor
private func chatLabelWidth(_ field: NSTextField) -> CGFloat {
    guard !field.stringValue.isEmpty else { return 0 }
    let font = field.font ?? NSFont.systemFont(ofSize: 12)
    return ceil((field.stringValue as NSString).size(withAttributes: [.font: font]).width) + 9
}

@MainActor
private final class ChatMessageRow: Surface {
    let event: SwarmEvent
    private let round = caption("", 11, .medium, PrismChrome.muted)
    private let rule = Surface()
    private let icon = NSImageView()
    private let author = caption("", 12.5, .semibold, PrismChrome.text)
    private let terminal = NSButton()
    private var agentName = ""
    private var toolCount: Int?
    private let agentLabel = caption("", 11.5, .regular, PrismChrome.secondary)
    private let destination = caption("", 11.5, .regular, PrismChrome.secondary)
    private let reply = FlowButton(L("Ответить", "Reply"))
    private let quote = caption("", 12, .regular, PrismChrome.secondary)
    private let bar = Surface(1)
    private let message = NSTextView()
    private let respond: (SwarmEvent) -> Void
    private let reveal: (SwarmEvent) -> Void

    init(_ event: SwarmEvent, peers: [ChatPeer], respond: @escaping (SwarmEvent) -> Void,
         reveal: @escaping (SwarmEvent) -> Void) {
        self.event = event
        self.respond = respond
        self.reveal = reveal
        super.init()
        let sender = event.sender(in: peers)
        icon.image = glyph(sender.symbol, size: 15)
        icon.contentTintColor = event.kind == .user ? .white : PrismChrome.primary
        icon.setAccessibilityElement(false)
        if event.kind == .peer, let peer = peers.first(where: { $0.id == event.member }), let first = peer.firstName {
            author.stringValue = first
            agentName = peer.agentTitle
            agentLabel.stringValue = agentName
        } else {
            author.stringValue = sender.name
        }
        destination.stringValue = event.destination(in: peers)
        for field in [author, agentLabel, destination] {
            field.lineBreakMode = .byTruncatingMiddle
            field.toolTip = field.stringValue
            field.setAccessibilityLabel(field.stringValue)
        }
        author.toolTip = sender.name
        terminal.isBordered = false
        terminal.alignment = .left
        terminal.attributedTitle = NSAttributedString(string: author.stringValue, attributes: [
            .font: Prism.font(12.5, .semibold), .foregroundColor: PrismChrome.text,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        terminal.toolTip = L("Показать терминал · \(sender.name)", "Show terminal · \(sender.name)")
        terminal.setAccessibilityLabel(terminal.toolTip)
        terminal.target = self
        terminal.action = #selector(showTerminal)
        terminal.isHidden = true
        reply.font = Prism.font(11.5, .medium)
        reply.target = self
        reply.action = #selector(answer)
        reply.setAccessibilityLabel(event.kind == .user ? L("Ответить на своё сообщение", "Reply to yourself") :
            L("Ответить на сообщение от \(sender.name)", "Reply to \(sender.name)"))
        round.stringValue = L("Раунд \(event.round)", "Round \(event.round)")
        round.setAccessibilityLabel(round.stringValue)
        rule.layer?.backgroundColor = PrismChrome.hair.cgColor
        bar.layer?.backgroundColor = PrismChrome.muted.cgColor
        if let text = event.quote, !text.isEmpty {
            quote.stringValue = chatExcerpt(text)
        } else if let seq = event.replyTo {
            quote.stringValue = L("Ответ на сообщение #\(seq)", "Reply to message #\(seq)")
        }
        quote.isHidden = quote.stringValue.isEmpty
        bar.isHidden = quote.isHidden
        quote.toolTip = quote.stringValue
        quote.setAccessibilityLabel(quote.stringValue)

        message.isEditable = false
        message.isSelectable = true
        message.drawsBackground = false
        message.isHorizontallyResizable = false
        message.isVerticallyResizable = false
        message.textContainerInset = .zero
        message.textContainer?.lineFragmentPadding = 0
        message.textContainer?.widthTracksTextView = false
        message.textContainer?.heightTracksTextView = false
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        let color = event.kind == .system ? PrismChrome.secondary : PrismChrome.text
        message.textStorage?.setAttributedString(NSAttributedString(string: event.text, attributes: [
            .font: Prism.font(13.5), .foregroundColor: color, .paragraphStyle: style
        ]))
        add(round, rule, icon, author, terminal, agentLabel, destination, reply, bar, quote, message)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func answer() { respond(event) }
    @objc private func showTerminal() { reveal(event) }

    func setWorkerLink(_ ids: Set<String>) {
        let linked = event.kind == .peer && event.member.map(ids.contains) == true
        guard author.isHidden != linked else { return }
        author.isHidden = linked
        terminal.isHidden = !linked
    }

    var headingY: CGFloat { frame.minY + icon.frame.minY }

    func place(x: CGFloat, y: CGFloat, width: CGFloat, startsRound: Bool, active: Bool, sending: Bool, count: Int?) {
        let changed = count != toolCount
        if changed {
            toolCount = count
            agentLabel.stringValue = agentName + (count.map { L(" · Вызовов: \($0)", " · \($0) tool calls") } ?? "")
            agentLabel.toolTip = agentLabel.stringValue
            agentLabel.setAccessibilityLabel(agentLabel.stringValue)
        }
        let hideReply = !active || event.kind == .system || event.seq <= 0
        if reply.isEnabled == sending { reply.isEnabled = !sending }
        let showRound = startsRound && event.round > 0
        if !changed, frame.width == width, frame.height > 0, round.isHidden == !showRound, reply.isHidden == hideReply {
            if frame.minY != y || frame.minX != x { setFrameOrigin(CGPoint(x: x, y: y)) }
            return
        }
        round.isHidden = !showRound
        rule.isHidden = !showRound
        if showRound {
            round.frame = CGRect(x: 0, y: 1, width: chatLabelWidth(round), height: 17)
            let edge = round.frame.maxX + 8
            rule.frame = CGRect(x: edge, y: 8, width: max(0, width - edge), height: 1)
        }
        var top: CGFloat = showRound ? 26 : 0
        icon.frame = CGRect(x: 0, y: top + 2, width: 20, height: 20)
        reply.isHidden = hideReply
        let font = reply.font ?? Prism.font(11.5, .medium)
        let replyWidth = hideReply ? 0 : ceil((reply.title as NSString).size(withAttributes: [.font: font]).width) + 14
        reply.frame = CGRect(x: width - replyWidth + 4, y: top, width: replyWidth, height: 24)
        let indent: CGFloat = 27
        let available = max(0, width - indent - replyWidth - 5)
        let authorWidth = min(chatLabelWidth(author), available)
        author.frame = CGRect(x: indent, y: top + 4, width: authorWidth, height: 18)
        terminal.frame = author.frame.insetBy(dx: 0, dy: -3)
        let agentWidth = chatLabelWidth(agentLabel)
        agentLabel.isHidden = agentWidth == 0 || authorWidth + agentWidth + chatLabelWidth(destination) > available
        agentLabel.frame = CGRect(x: author.frame.maxX, y: top + 5, width: agentWidth, height: 17)
        let next = agentLabel.isHidden ? author.frame.maxX : agentLabel.frame.maxX
        destination.frame = CGRect(x: next, y: top + 5, width: max(0, indent + available - next), height: 17)
        top += 26
        let bodyWidth = max(1, width - indent)
        if !quote.isHidden {
            bar.frame = CGRect(x: indent, y: top + 1, width: 2, height: 16)
            quote.frame = CGRect(x: indent + 8, y: top, width: max(1, bodyWidth - 8), height: 18)
            top += 23
        }
        if let manager = message.layoutManager, let container = message.textContainer {
            container.containerSize = CGSize(width: bodyWidth, height: CGFloat.greatestFiniteMagnitude)
            manager.ensureLayout(for: container)
            let height = ceil(manager.usedRect(for: container).maxY) + 2
            message.frame = CGRect(x: indent, y: top, width: bodyWidth, height: height)
            top += height
        }
        frame = CGRect(x: x, y: y, width: width, height: top + 13)
    }
}

private final class ChatEditor: NSTextView {
    var handleKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if isEditable, !hasMarkedText(), handleKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            let hint = L("Сообщение или @имя…", "Message or @name…")
            (hint as NSString).draw(at: textContainerOrigin, withAttributes: [
                .font: font ?? Prism.font(13.5), .foregroundColor: PrismChrome.muted
            ])
        }
    }
}

@MainActor
final class SwarmChatView: Surface, NSTextViewDelegate {
    var onClose: (() -> Void)?
    var onDetails: (() -> Void)?
    var onSend: ((String, String, Int?) -> Void)?
    var onRead: ((Int) -> Void)?
    var onWorker: ((String, SwarmEvent) -> Void)?

    private let title = caption(L("Чат роя", "Swarm chat"), 14, .semibold, PrismChrome.text)
    private let projectName = caption("", 13, .medium, PrismChrome.secondary)
    private let light = Surface(3)
    private let state = caption("", 11.5, .regular, PrismChrome.secondary)
    private let divider = Surface()
    private lazy var details = Tool("list.bullet", L("Открыть панель роя", "Open swarm details"),
                                    PrismChrome.primary) { [weak self] in self?.onDetails?() }
    private lazy var close = Tool("sidebar.right", L("Свернуть чат", "Collapse chat"),
                                  PrismChrome.primary) { [weak self] in self?.onClose?() }
    private let feed = Scroller()
    private let emptyIcon = NSImageView()
    private let emptyTitle = caption("", 14, .semibold, PrismChrome.primary)
    private let emptyHint = caption("", 12, .regular, PrismChrome.secondary)
    private let issue = NSTextField(wrappingLabelWithString: "")

    private let composer = Surface(12)
    private let picker = NSPopUpButton()
    private let send = FlowButton("", .primary)
    private let inputScroll = NSScrollView()
    private let input = ChatEditor()
    private let draftUndo = UndoManager()
    private let hint = caption("", 11.5, .regular, PrismChrome.secondary)
    private let count = caption("", 11.5, .regular, PrismChrome.muted)
    private let preview = Surface(7)
    private let replying = caption("", 11.5, .medium, PrismChrome.primary)
    private let excerpt = caption("", 12, .regular, PrismChrome.secondary)
    private lazy var cancel = Tool("xmark", L("Отменить ответ", "Cancel reply"),
                                   PrismChrome.secondary, size: 12) { [weak self] in self?.cancelReply() }
    private let unavailable = NSTextField(wrappingLabelWithString: "")
    private let openPanel = FlowButton(L("Открыть панель роя", "Open swarm details"), .secondary)
    private let suggestions = Scroller()

    private static let limit = 2_000
    private var runID = ""
    private var peers = [ChatPeer]()
    private var events = [SwarmEvent]()
    private var rows = [ChatMessageRow]()
    private var workerLinks = Set<String>()
    private var toolCounts = [String:Int]()
    private var feedChanged = false
    private var resetPosition = true
    private var arranging = false
    private var lastRead = 0
    private var active = false
    private var sending = false
    private var recipient = "all"
    private var reply: SwarmEvent?
    private var matches = [ChatPeer]()
    private var mentionRange: NSRange?
    private var ignoredAddress: String?
    private var highlighted = 0
    private var editing: Bool { active && !sending }

    init() {
        super.init()
        appearance = NSAppearance(named: .darkAqua)
        layer?.backgroundColor = PrismChrome.rail.cgColor
        layer?.masksToBounds = true
        divider.layer?.backgroundColor = PrismChrome.line.cgColor
        details.styleToolbar()
        close.styleToolbar()
        projectName.lineBreakMode = .byTruncatingMiddle
        emptyIcon.image = glyph("person.3", size: 23)
        emptyIcon.contentTintColor = PrismChrome.muted
        emptyTitle.alignment = .center
        emptyHint.alignment = .center
        feed.setAccessibilityLabel(L("Сообщения роя", "Swarm messages"))
        feed.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: feed.contentView)
        for field in [unavailable, issue] {
            field.font = Prism.font(12)
            field.maximumNumberOfLines = 2
            field.lineBreakMode = .byTruncatingTail
            field.alignment = .center
        }
        unavailable.textColor = PrismChrome.secondary
        issue.textColor = .systemOrange
        issue.isSelectable = true
        openPanel.target = self
        openPanel.action = #selector(showDetails)

        composer.layer?.backgroundColor = PrismChrome.labelFill.cgColor
        composer.layer?.borderWidth = 1
        preview.layer?.backgroundColor = PrismChrome.chosen.cgColor
        preview.add(replying, excerpt, cancel)
        count.alignment = .right
        picker.autoenablesItems = false
        FlowInk.menu(picker)
        picker.font = Prism.font(12.5, .medium)
        picker.cell?.lineBreakMode = .byTruncatingMiddle
        picker.target = self
        picker.action = #selector(pickRecipient)
        picker.setAccessibilityLabel(L("Получатель", "Recipient"))
        send.target = self
        send.action = #selector(submit)
        send.font = Prism.font(12.5, .semibold)
        send.toolTip = L("↩ Отправить    ⇧↩ Новая строка", "↩ Send    ⇧↩ New line")
        configureInput()
        composer.add(preview, inputScroll, picker, send)
        suggestions.wantsLayer = true
        suggestions.layer?.cornerRadius = 10
        suggestions.layer?.masksToBounds = true
        suggestions.layer?.borderColor = PrismChrome.pressed.cgColor
        suggestions.layer?.borderWidth = 1
        suggestions.drawsBackground = true
        suggestions.backgroundColor = PrismChrome.control
        suggestions.isHidden = true
        suggestions.setAccessibilityLabel(L("Упоминания", "Mentions"))
        add(title, projectName, light, state, details, close, divider, feed, emptyIcon, emptyTitle, emptyHint,
            issue, composer, hint, count, unavailable, openPanel, suggestions)
        render(project: "", snapshot: nil, sending: false, error: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func configureInput() {
        inputScroll.drawsBackground = false
        inputScroll.borderType = .noBorder
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.scrollerStyle = .overlay
        inputScroll.automaticallyAdjustsContentInsets = false
        input.isRichText = false
        input.drawsBackground = false
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.containerSize = CGSize(width: 200, height: CGFloat.greatestFiniteMagnitude)
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.lineFragmentPadding = 0
        input.textContainerInset = NSSize(width: 3, height: 3)
        input.font = Prism.font(13.5)
        input.textColor = PrismChrome.text
        input.insertionPointColor = PrismChrome.text
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.allowsUndo = true
        input.setAccessibilityLabel(L("Сообщение в чат роя", "Swarm chat message"))
        input.setAccessibilityHelp(send.toolTip)
        input.delegate = self
        input.handleKey = { [weak self] event in self?.handle(event) ?? false }
        inputScroll.documentView = input
    }

    // MARK: - Controller

    func setWorkerLinks(_ ids: Set<String>, counts: [String:Int] = [:]) {
        if counts != toolCounts {
            toolCounts = counts
            feedChanged = true
            needsLayout = true
        }
        guard ids != workerLinks else { return }
        workerLinks = ids
        for row in rows { row.setWorkerLink(ids) }
    }

    func render(project: String, snapshot: SwarmSnapshot?, sending: Bool, error: String?) {
        let value = snapshot ?? .empty
        let nextPeers = value.members.enumerated().map {
            ChatPeer(id: $0.element.id, profile: $0.element.profile, number: $0.offset + 1, firstName: $0.element.name)
        }
        let nextActive = value.status == .running && !value.id.isEmpty && value.live && value.chat && !nextPeers.isEmpty
        let newRun = runID != value.id
        let newRoster = newRun || peers != nextPeers
        let newEvents = events != value.events
        let newIssue = error ?? value.error ?? ""
        let loading = snapshot == nil && newIssue.isEmpty
        let status = statusText(value, loading: loading)
        guard newRoster || newEvents || active != nextActive || self.sending != sending ||
                projectName.toolTip != project || state.stringValue != status || issue.stringValue != newIssue else { return }

        if newRun {
            runID = value.id
            setWorkerLinks([])
            resetPosition = true
            lastRead = 0
            clearDraft()
            recipient = "all"
        }
        feedChanged = feedChanged || newRoster || newEvents || nextActive != active || self.sending != sending
        active = nextActive
        self.sending = sending
        details.isEnabled = !sending
        openPanel.isEnabled = !sending
        events = value.events
        peers = nextPeers
        if newRoster { rebuildPicker() }
        projectName.stringValue = project.isEmpty ? "" : " /  " + project
        projectName.toolTip = project
        projectName.setAccessibilityLabel(project)
        state.stringValue = status
        state.setAccessibilityLabel(status)
        light.layer?.backgroundColor = (value.status == .running ? NSColor.systemGreen :
            value.status == .failed || value.status == .timeout ? .systemOrange : PrismChrome.muted).cgColor
        issue.stringValue = newIssue
        issue.isHidden = newIssue.isEmpty
        issue.toolTip = newIssue
        configureEmpty(value, loading: loading)
        if !editing { dismissSuggestions() }
        else if newRoster { updateSuggestions() }
        updateComposer()
        needsLayout = true
    }

    func didSend() {
        clearDraft()
        updateComposer()
    }

    private func clearDraft() {
        dismissSuggestions()
        ignoredAddress = nil
        reply = nil
        input.string = ""
        draftUndo.removeAllActions()
        input.setSelectedRange(NSRange(location: 0, length: 0))
        input.needsDisplay = true
    }

    func focusComposer() {
        guard editing else { return }
        window?.makeFirstResponder(input)
    }

    func markVisibleRead() {
        guard !arranging, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        layoutSubtreeIfNeeded()
        reportRead()
    }

    @objc private func showDetails() { onDetails?() }

    private func statusText(_ snapshot: SwarmSnapshot, loading: Bool) -> String {
        if loading { return L("Загрузка…", "Loading…") }
        let label: String
        switch snapshot.status {
        case .none: return L("Нет запуска", "No run")
        case .running: label = L("В работе", "Running")
        case .done: label = L("Завершён", "Complete")
        case .cancelled: label = L("Отменён", "Cancelled")
        case .timeout: label = L("Время истекло", "Timed out")
        case .failed: label = L("Ошибка", "Failed")
        }
        let n = snapshot.round
        guard n > 0 else { return label }
        let total = snapshot.rounds > 0 ? "/\(snapshot.rounds)" : ""
        return label + "   ·   " + L("Раунд \(n)", "Round \(n)") + total
    }

    private func configureEmpty(_ value: SwarmSnapshot, loading: Bool) {
        let hasRun = value.status != .none
        emptyTitle.stringValue = loading ? L("Загрузка чата…", "Loading chat…") :
            hasRun ? L("Сообщений пока нет", "No messages yet") : L("Рой не запущен", "No active swarm")
        emptyHint.stringValue = active ? L("Начни разговор с участниками.", "Start a conversation with the swarm.") : ""
        for field in [emptyTitle, emptyHint] {
            field.setAccessibilityLabel(field.stringValue)
            field.isHidden = !events.isEmpty || field.stringValue.isEmpty
        }
        emptyIcon.isHidden = !events.isEmpty
        unavailable.isHidden = active || loading
        openPanel.isHidden = active || loading
        if !hasRun {
            unavailable.stringValue = L("Запусти рой в панели, чтобы начать чат.", "Start a run in swarm details to chat.")
        } else if value.status != .running {
            unavailable.stringValue = L("Запуск окончен. История доступна для чтения.", "This run has ended. Chat is read-only.")
        } else if value.live && !value.chat {
            unavailable.stringValue = L("В этой версии можно написать только всем через панель роя.",
                                        "This version supports broadcasts only. Open swarm details to send one.")
        } else if !value.live {
            unavailable.stringValue = L("Этот запуск не поддерживает чат. Открой панель роя.",
                                        "Chat is unavailable for this run. Open swarm details.")
        } else {
            unavailable.stringValue = L("Ждём подключения участников…", "Waiting for peers to join…")
        }
    }

    // MARK: - Draft and addressing

    private var text: String {
        input.string.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var fixedRecipient: Bool {
        guard let reply, reply.kind == .user else { return false }
        return reply.to != nil && reply.to != "all"
    }

    private func rebuildPicker() {
        picker.removeAllItems()
        for peer in [ChatPeer.all] + peers {
            picker.addItem(withTitle: peer.name)
            picker.lastItem?.representedObject = peer.id
            picker.lastItem?.image = glyph(peer.symbol, size: 13)
            if peer.number > 0 { picker.lastItem?.toolTip = peer.profile }
        }
        selectRecipient(recipient)
    }

    private func selectRecipient(_ id: String) {
        recipient = id
        if let item = picker.itemArray.first(where: { ($0.representedObject as? String) == id }) {
            picker.select(item)
        } else {
            picker.select(nil)
        }
    }

    @objc private func pickRecipient() {
        guard editing, !fixedRecipient, let id = picker.selectedItem?.representedObject as? String else {
            selectRecipient(recipient)
            return
        }
        selectRecipient(id)
        ignoredAddress = leadingAddress
        dismissSuggestions()
        updateComposer()
        focusComposer()
    }

    private func respond(to event: SwarmEvent) {
        guard editing, event.seq > 0, events.contains(event) else { return }
        dismissSuggestions()
        reply = event
        selectRecipient(event.kind == .peer ? event.member ?? "" : event.to ?? "all")
        let author = event.sender(in: peers).name
        replying.stringValue = event.kind == .user ? L("Ответ на своё сообщение", "Replying to yourself") :
            L("Ответ на сообщение от \(author)", "Replying to \(author)")
        excerpt.stringValue = chatExcerpt(event.text)
        replying.setAccessibilityLabel(replying.stringValue)
        excerpt.setAccessibilityLabel(excerpt.stringValue)
        updateComposer()
        focusComposer()
    }

    private func cancelReply() {
        guard editing else { return }
        reply = nil
        updateComposer()
        focusComposer()
    }

    private func updateComposer() {
        composer.isHidden = !active
        hint.isHidden = !active
        count.isHidden = !active
        if input.isEditable != editing { input.isEditable = editing }
        picker.isEnabled = editing && !fixedRecipient
        picker.toolTip = fixedRecipient
            ? L("Ответ получит тот же участник. Чтобы сменить адресата, отмени ответ.",
                "This reply goes to the original recipient. Cancel the reply to choose someone else.")
            : L("Выбери получателя или введи @имя.", "Choose a recipient or type @name.")
        preview.isHidden = reply == nil
        cancel.isEnabled = editing
        send.title = sending ? L("Отправка…", "Sending…") : L("Отправить", "Send")
        send.setAccessibilityLabel(send.title)
        let body = text
        let bytes = body.utf8.count
        let oversized = bytes > Self.limit
        count.stringValue = L("\(bytes) / \(Self.limit) Б", "\(bytes) / \(Self.limit) B")
        count.textColor = oversized ? .systemOrange : PrismChrome.muted
        count.setAccessibilityLabel(count.stringValue)
        let warning: String?
        if let reply, !events.contains(reply) {
            warning = L("Цитата устарела. Отмени ответ.", "Quote expired. Cancel the reply.")
        } else if recipient != "all" && !peers.contains(where: { $0.id == recipient }) {
            warning = L("Выбери получателя.", "Choose a recipient.")
        } else if matches.isEmpty, let address = leadingAddress, address != ignoredAddress,
                  !fixedRecipient, !([ChatPeer.all] + peers).contains(where: {
                      $0.matches(address.dropFirst().lowercased(), exact: true)
                  }) {
            // A misspelled name should never go silently to the previous recipient.
            warning = L("Уточни имя или нажми Esc", "Check name or press Esc")
        } else if oversized {
            warning = L("Лимит 2 000 байт UTF-8", "Limit of 2,000 UTF-8 bytes")
        } else if body.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" }) {
            warning = L("Удали управляющие символы.", "Remove control characters.")
        } else {
            warning = nil
        }
        let guidance = recipient == "all" ? L("⇧↩ Новая строка", "⇧↩ New line") :
            L("Видно в общем чате", "Visible in shared chat")
        hint.stringValue = warning ?? guidance
        hint.textColor = warning == nil ? PrismChrome.secondary : .systemOrange
        hint.setAccessibilityLabel(hint.stringValue)
        hint.toolTip = hint.stringValue
        send.isEnabled = editing && warning == nil && bytes > 0 && matches.isEmpty
        composer.layer?.borderColor = (warning != nil ? NSColor.systemOrange :
            input.window?.firstResponder === input ? PrismChrome.muted : PrismChrome.pressed).cgColor
        needsLayout = true
    }

    @objc private func submit() {
        guard editing, !input.hasMarkedText(), send.isEnabled else { return }
        // A click outside the editor can dismiss the list without resolving a leading address.
        if !fixedRecipient, let address = leadingAddress, address != ignoredAddress {
            updateSuggestions()
            if !matches.isEmpty { updateComposer(); focusComposer(); return }
        }
        onSend?(text, recipient, reply?.seq)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { draftUndo }

    func textDidChange(_ notification: Notification) {
        input.needsDisplay = true
        updateSuggestions()
        updateComposer()
    }

    func textDidBeginEditing(_ notification: Notification) { updateComposer() }

    func textDidEndEditing(_ notification: Notification) {
        dismissSuggestions()
        updateComposer()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if !matches.isEmpty { updateSuggestions(); updateComposer() }
    }

    // MARK: - @ completion

    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 36, 76:
            if event.modifierFlags.contains(.shift) { input.insertNewline(nil) }
            else if !matches.isEmpty { accept(highlighted) }
            else { submit() }
        case 48 where !matches.isEmpty: accept(highlighted)
        case 53 where !matches.isEmpty || (leadingAddress != nil && leadingAddress != ignoredAddress):
            ignoredAddress = leadingAddress
            dismissSuggestions()
            updateComposer()
        case 125 where !matches.isEmpty, 126 where !matches.isEmpty:
            highlighted = (highlighted + (event.keyCode == 125 ? 1 : matches.count - 1)) % matches.count
            showHighlight()
        default: return false
        }
        return true
    }

    private var leadingAddress: String? {
        let string = input.string
        guard string.first == "@" else { return nil }
        return String(string.prefix(42).prefix { !$0.isWhitespace && $0 != "," && $0 != ":" })
    }

    private func updateSuggestions() {
        guard editing, !fixedRecipient, !input.hasMarkedText() else { return dismissSuggestions() }
        let string = input.string
        let address = leadingAddress
        if address != ignoredAddress { ignoredAddress = nil }
        // Keep "@Codex check this" pending when several peers use the same agent.
        // A space or a paste must not silently turn that address into a broadcast.
        if let address, address != ignoredAddress, address.count > 1 {
            let query = address.dropFirst().lowercased()
            let exact = ([ChatPeer.all] + peers).filter { $0.matches(query, exact: true) }
            if !exact.isEmpty {
                let length = address.utf16.count
                showSuggestions(exact, range: NSRange(location: 0, length: length))
                return
            }
        }
        let selection = input.selectedRange()
        guard selection.length == 0,
              let caret = Range(selection, in: string)?.lowerBound,
              let start = string[..<caret].lastIndex(of: "@"),
              start == string.startIndex || string[string.index(before: start)].isWhitespace,
              caret == string.endIndex || string[caret].isWhitespace else { return dismissSuggestions() }
        let range = start..<caret
        let query = string[range].dropFirst().lowercased()
        guard query.count < 40, !query.contains(where: { $0.isWhitespace }) else { return dismissSuggestions() }
        let next = ([ChatPeer.all] + peers).filter { $0.matches(query) }
        guard !next.isEmpty else { return dismissSuggestions() }
        showSuggestions(next, range: NSRange(range, in: string))
    }

    private func showSuggestions(_ next: [ChatPeer], range: NSRange) {
        mentionRange = range
        guard next != matches else { return }
        matches = next
        highlighted = 0
        suggestions.document.clear()
        for (i, peer) in matches.enumerated() {
            let button = NSButton(title: "  " + peer.name, target: self, action: #selector(chooseSuggestion(_:)))
            button.tag = i
            button.isBordered = false
            button.alignment = .left
            button.font = Prism.font(13, .medium)
            button.image = glyph(peer.symbol, size: 14)
            button.imagePosition = .imageLeading
            button.contentTintColor = PrismChrome.text
            button.wantsLayer = true
            button.layer?.cornerRadius = PrismChrome.radius
            button.toolTip = peer.number == 0 ? peer.name : peer.profile
            suggestions.document.addSubview(button)
        }
        suggestions.isHidden = false
        needsLayout = true
    }

    private func showHighlight() {
        for (i, button) in suggestions.document.subviews.enumerated() {
            button.layer?.backgroundColor = (i == highlighted ? PrismChrome.pressed : NSColor.clear).cgColor
            if i == highlighted { button.scrollToVisible(button.bounds) }
        }
    }

    private func dismissSuggestions() {
        mentionRange = nil
        matches.removeAll()
        suggestions.isHidden = true
    }

    @objc private func chooseSuggestion(_ sender: NSButton) { accept(sender.tag) }

    private func accept(_ index: Int) {
        guard editing, !fixedRecipient, matches.indices.contains(index), var range = mentionRange,
              let token = Range(range, in: input.string) else { return }
        let id = matches[index].id
        let caret = input.selectedRange().location
        if range.location == 0 {
            let separator = input.string[token.upperBound...].prefix { $0 == " " || $0 == "," || $0 == ":" }
            range.length += separator.utf16.count
        }
        guard let storage = input.textStorage, input.shouldChangeText(in: range, replacementString: "") else { return }
        dismissSuggestions()
        selectRecipient(id)
        // The selected address lives in the picker, outside the user's message and byte quota.
        storage.replaceCharacters(in: range, with: "")
        let end = caret == NSNotFound ? range.location : max(range.location, caret - range.length)
        input.setSelectedRange(NSRange(location: end, length: 0))
        input.didChangeText()
        updateComposer()
        focusComposer()
    }

    // MARK: - Layout and reading position

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 90, h > 120 else { return }
        arranging = true
        let inset = PrismChrome.inset(for: w)
        let width = w - 2 * inset
        let head: CGFloat = h < 440 ? 56 : 62
        close.frame = CGRect(x: w - inset - 24, y: (head - 30) / 2, width: 30, height: 30)
        details.frame = close.frame.offsetBy(dx: -31, dy: 0)
        title.frame = CGRect(x: inset, y: head / 2 - 21, width: chatLabelWidth(title), height: 20)
        projectName.frame = CGRect(x: title.frame.maxX, y: title.frame.minY + 1,
                                   width: max(0, details.frame.minX - title.frame.maxX - 5), height: 19)
        light.frame = CGRect(x: inset + 2, y: head / 2 + 9, width: 6, height: 6)
        state.frame = CGRect(x: inset + 13, y: head / 2 + 4, width: width - 76, height: 17)
        divider.frame = CGRect(x: 0, y: head - 1, width: w, height: 1)

        var bottom = h
        if active {
            let inputHeight = min(100, max(44, floor(h * 0.095)))
            let offset: CGFloat = preview.isHidden ? 0 : 46
            let boxHeight = offset + inputHeight + 47
            bottom = h - boxHeight - 31
            composer.frame = CGRect(x: inset, y: bottom, width: width, height: boxHeight)
            preview.frame = CGRect(x: 6, y: 6, width: width - 12, height: 42)
            cancel.frame = CGRect(x: preview.bounds.width - 32, y: 7, width: 28, height: 28)
            replying.frame = CGRect(x: 9, y: 4, width: width - 61, height: 16)
            excerpt.frame = CGRect(x: 9, y: 21, width: width - 61, height: 17)
            let editorFrame = CGRect(x: 10, y: offset + 8, width: width - 18, height: inputHeight)
            if inputScroll.frame != editorFrame {
                inputScroll.frame = editorFrame
                input.minSize = NSSize(width: 0, height: inputHeight)
                input.setFrameSize(NSSize(width: inputScroll.contentSize.width, height: inputHeight))
                input.sizeToFit()
            }
            let buttonWidth: CGFloat = PrismLanguage.isEnglish ? 83 : 99
            send.frame = CGRect(x: width - buttonWidth - 7, y: boxHeight - 35, width: buttonWidth, height: 28)
            picker.frame = CGRect(x: 8, y: boxHeight - 35, width: send.frame.minX - 15, height: 28)
            let countWidth = chatLabelWidth(count)
            count.frame = CGRect(x: w - inset - countWidth, y: h - 25, width: countWidth, height: 17)
            hint.frame = CGRect(x: inset + 1, y: h - 25, width: max(0, width - countWidth - 5), height: 17)
        } else if !openPanel.isHidden {
            bottom = h - 88
            unavailable.frame = CGRect(x: inset, y: bottom + 4, width: width, height: 34)
            openPanel.frame = CGRect(x: floor((w - 180) / 2), y: h - 43, width: 180, height: 29)
        }
        if !issue.isHidden {
            bottom -= 39
            issue.frame = CGRect(x: inset, y: bottom, width: width, height: 34)
        }
        let area = CGRect(x: 0, y: head, width: w, height: max(1, bottom - head - 6))
        placeMessages(in: area, inset: inset)
        if events.isEmpty {
            let top = floor(area.midY) - (emptyHint.isHidden ? 28 : 38)
            emptyIcon.frame = CGRect(x: floor(w / 2) - 15, y: top, width: 30, height: 29)
            emptyTitle.frame = CGRect(x: inset, y: top + 36, width: width, height: 20)
            emptyHint.frame = CGRect(x: inset, y: top + 59, width: width, height: 18)
        }
        if !suggestions.isHidden {
            let total = 8 + CGFloat(matches.count) * 30
            let height = min(total, 158, max(38, composer.frame.minY - head - 10))
            suggestions.frame = CGRect(x: inset, y: composer.frame.minY - height - 5, width: width, height: height)
            suggestions.document.frame = CGRect(x: 0, y: 0, width: width, height: total)
            for (i, button) in suggestions.document.subviews.enumerated() {
                button.frame = CGRect(x: 6, y: 5 + CGFloat(i) * 30, width: width - 12, height: 28)
            }
            showHighlight()
        }
        arranging = false
        reportRead()
    }

    private var atBottom: Bool {
        feed.documentVisibleRect.maxY >= feed.document.bounds.height - 5
    }

    private func placeMessages(in area: CGRect, inset: CGFloat) {
        guard feedChanged || resetPosition || feed.frame != area else { return }
        let follow = resetPosition || rows.isEmpty || atBottom
        let top = feed.documentVisibleRect.minY
        let anchor = rows.first { $0.frame.maxY > top }
        let offset = top - (anchor?.headingY ?? 0)
        feed.frame = area
        if feedChanged || resetPosition {
            // The feed is a bounded sliding window. Preserve the actual text views (including
            // selection) for surviving events, even when the window loses its first entry.
            var previous = [Int: ChatMessageRow]()
            for (i, row) in rows.enumerated() {
                previous[row.event.seq > 0 ? row.event.seq : -i - 1] = row
            }
            rows = events.enumerated().map { index, event in
                let key = event.seq > 0 ? event.seq : -index - 1
                if !resetPosition, let old = previous[key], old.event == event {
                    previous.removeValue(forKey: key)
                    return old
                }
                let row = ChatMessageRow(event, peers: peers, respond: { [weak self] in
                    self?.respond(to: $0)
                }, reveal: { [weak self, runID] event in
                    self?.onWorker?(runID, event)
                })
                row.setWorkerLink(workerLinks)
                feed.document.addSubview(row)
                return row
            }
            for row in previous.values { row.removeFromSuperview() }
        }
        var y: CGFloat = 12
        var round: Int?
        var latest = [Int:Int]()
        for (worker,count) in toolCounts {
            if let row = rows.last(where: { $0.event.kind == .peer && $0.event.member == worker }) {
                latest[row.event.seq] = count
            }
        }
        for row in rows {
            row.place(x: inset, y: y, width: area.width - 2 * inset,
                      startsRound: row.event.round != round, active: active, sending: sending, count: latest[row.event.seq])
            round = row.event.round
            y += row.frame.height
        }
        let size = CGSize(width: area.width, height: max(area.height, y))
        if feed.document.frame.size != size { feed.document.setFrameSize(size) }
        let end = size.height - area.height
        var position: CGFloat = 0
        if follow { position = end }
        else if let anchor, anchor.superview === feed.document {
            position = min(end, max(0, anchor.headingY + offset))
        }
        feed.contentView.scroll(to: CGPoint(x: 0, y: position))
        feed.reflectScrolledClipView(feed.contentView)
        feedChanged = false
        resetPosition = false
    }

    @objc private func scrolled() { reportRead() }

    private func reportRead() {
        guard !arranging, !feedChanged, !resetPosition, window?.isKeyWindow == true,
              window?.attachedSheet == nil, !isHiddenOrHasHiddenAncestor, !feed.visibleRect.isEmpty,
              suggestions.isHidden, atBottom, let onRead,
              let seq = events.last(where: { $0.kind == .peer && $0.seq > 0 })?.seq,
              seq > lastRead else { return }
        lastRead = seq
        onRead(seq)
    }
}
