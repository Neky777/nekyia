import AppKit

private struct SwarmPanelIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum SwarmRunStatus: String {
    case none, running, done, cancelled, failed, timeout
}

struct SwarmMember: Equatable {
    let id: String
    let name: String?
    let profile: String
    let status: String
    let report: String?
}

struct SwarmHistoryRound: Equatable {
    let round: Int
    let members: [SwarmMember]
}

struct SwarmEvent: Equatable {
    enum Kind: String { case peer, user, system }
    let kind: Kind
    let author: String
    let seq: Int
    let member, to, quote: String?
    let replyTo: Int?
    let text: String
    let round: Int

    init?(_ row: [String: Any]) {
        guard let raw = row["kind"] as? String, let kind = Kind(rawValue: raw),
              let author = row["author"] as? String, let text = row["text"] as? String,
              !text.isEmpty, let round = row["round"] as? Int, round >= 0 else { return nil }
        self.kind = kind
        self.author = author
        seq = row["seq"] as? Int ?? 0
        member = row["member"] as? String
        to = row["to"] as? String
        quote = row["quote"] as? String
        replyTo = row["replyTo"] as? Int
        self.text = text
        self.round = round
    }
}

struct SwarmSnapshot {
    let id: String
    let status: SwarmRunStatus
    let round: Int
    let rounds: Int
    let task: String
    let error: String?
    let members: [SwarmMember]
    let history: [SwarmHistoryRound]
    let events: [SwarmEvent]
    let maxPeers: Int
    let live: Bool
    let chat: Bool
    let eventSeq: Int

    static let empty = SwarmSnapshot(id: "", status: .none, round: 0, rounds: 0,
                                     task: "", error: nil, members: [], history: [])

    init(id: String, status: SwarmRunStatus, round: Int, rounds: Int, task: String,
         error: String?, members: [SwarmMember], history: [SwarmHistoryRound]) {
        self.id = id
        self.status = status
        self.round = round
        self.rounds = rounds
        self.task = task
        self.error = error
        self.members = members
        self.history = history
        self.events = []
        self.maxPeers = 8
        self.live = false
        chat = false
        eventSeq = 0
    }

    init(_ raw: [String: Any]) throws {
        let rawStatus = try Self.text(raw, "status", required: true) ?? ""
        guard let parsed = SwarmRunStatus(rawValue: rawStatus) else {
            throw SwarmPanelIssue(message:L("Неизвестный статус роя: \(rawStatus).", "Unknown swarm status: \(rawStatus)."))
        }
        status = parsed
        id = try Self.text(raw, "id") ?? ""
        round = try Self.number(raw, "round") ?? 0
        rounds = try Self.number(raw, "rounds") ?? 0
        guard round >= 0, rounds >= 0 else {
            throw SwarmPanelIssue(message:L("Некорректный номер раунда в ответе роя.", "Invalid round number in the swarm response."))
        }
        task = try Self.text(raw, "task") ?? ""
        let rawError = try Self.text(raw, "error")?.trimmingCharacters(in: .whitespacesAndNewlines)
        error = rawError?.isEmpty == false ? rawError : nil
        members = try Self.memberList(raw["members"], key: "members")
        maxPeers = max(0, min(8, try Self.number(raw, "maxPeers") ?? 8))
        live = raw["live"] as? Bool == true
        chat = raw["chat"] as? Bool == true
        eventSeq = raw["eventSeq"] as? Int ?? 0
        var parsedHistory = [SwarmHistoryRound]()
        if let rawHistory = raw["history"], !(rawHistory is NSNull) {
            guard let entries = rawHistory as? [[String: Any]] else {
                throw SwarmPanelIssue(message:L("Некорректный ответ роя: история раундов повреждена.", "Invalid swarm response: round history is malformed."))
            }
            for entry in entries {
                let number = try Self.number(entry, "round") ?? 0
                guard number >= 0 else {
                    throw SwarmPanelIssue(message:L("Некорректный номер раунда в истории роя.", "Invalid round number in swarm history."))
                }
                let list = try Self.memberList(entry["members"], key: "history.members")
                parsedHistory.append(SwarmHistoryRound(round: number, members: list))
            }
        }
        history = parsedHistory
        // Only the published channel is part of the feed. Older snapshots omit it.
        events = (raw["events"] as? [[String: Any]] ?? []).compactMap(SwarmEvent.init)
    }

    private static func text(_ raw: [String: Any], _ key: String, required: Bool = false) throws -> String? {
        guard let value = raw[key], !(value is NSNull) else {
            if required {
                throw SwarmPanelIssue(message:L("В ответе роя нет поля «\(key)».", "The swarm response is missing “\(key)”."))
            }
            return nil
        }
        guard let text = value as? String else {
            throw SwarmPanelIssue(message:L("Поле «\(key)» в ответе роя должно быть строкой.", "The swarm response field “\(key)” must be a string."))
        }
        return text
    }

    private static func number(_ raw: [String: Any], _ key: String) throws -> Int? {
        guard let value = raw[key], !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let string = value as? String, let int = Int(string) { return int }
        throw SwarmPanelIssue(message:L("Поле «\(key)» в ответе роя должно быть числом.", "The swarm response field “\(key)” must be a number."))
    }

    private static func memberList(_ value: Any?, key: String) throws -> [SwarmMember] {
        guard let value, !(value is NSNull) else { return [] }
        guard let rows = value as? [[String: Any]] else {
            throw SwarmPanelIssue(message:L("Поле «\(key)» в ответе роя повреждено.", "The swarm response field “\(key)” is malformed."))
        }
        var result = [SwarmMember]()
        result.reserveCapacity(rows.count)
        for row in rows {
            guard let id = try text(row, "id"), !id.isEmpty else {
                throw SwarmPanelIssue(message:L("В ответе роя у исполнителя нет идентификатора.", "A swarm member in the response has no ID."))
            }
            let profile = try text(row, "profile") ?? ""
            let status = try text(row, "status") ?? ""
            let report = try text(row, "report")
            let name = try text(row, "name")
            result.append(SwarmMember(id: id, name: name?.isEmpty == true ? nil : name, profile: profile, status: status,
                                      report: report?.isEmpty == true ? nil : report))
        }
        return result
    }
}

/// A placeholder inside the task box must never swallow the click that focuses the editor.
private final class SwarmHintLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class SwarmPanel: NSPanel, NSTextViewDelegate, NSTextFieldDelegate {
    var onOpenChat: ((SwarmSnapshot) -> Void)?
    var onSnapshot: ((SwarmSnapshot) -> Void)?
    var onReturnToTeam: (() -> Void)? {
        didSet { teamButton.isHidden = onReturnToTeam == nil }
    }

    private static let roundRange = 1...8
    private static let minuteRange = 1...180
    private static let messageLimit = 2_000

    private enum RosterMode {
        case configured, custom
    }

    private struct Peer {
        var kind: AgentKind?
    }

    private struct StartPlan {
        let task: String
        let rounds: Int
        let minutes: Int
        let roster: TeamRoster
        let rosterObject: [String: Any]
    }

    private let target: ProjectChannel
    private let paint: Paint
    private let availableKinds: [AgentKind]
    private let configuredInput: TeamRoster

    private let root = Surface()
    private let setup = Surface()
    private let activity = Surface()
    private let composer = Surface()
    private let feedBox = Surface(10)
    private let feedScroll = NSScrollView()
    private let feedView = NSTextView()
    private let directionBox = Surface(10)
    private let directionView = NSTextView()
    private let directionPlaceholder = SwarmHintLabel(frame: .zero)
    private let directionHint = caption("", 11.5, .regular, .labelColor)
    private let byteCount = caption("", 11.5, .regular, .labelColor)
    private let runTask = caption("", 12.5, .regular, .labelColor)
    private let inviteButton = FlowButton("", .secondary)
    private let sendButton = FlowButton("", .primary)
    private let teamButton = FlowButton("", .quiet)
    private let chatButton = FlowButton(L("Чат роя", "Swarm Chat"), .secondary)
    private let historyButton = FlowButton("", .secondary)
    private let peerBox = Surface(10)
    private let summaryScroll = Scroller()
    private let builderContainer = Surface()
    private let taskBox = Surface(10)
    private let reportBox = Surface(10)
    private let taskScroll = NSScrollView()
    private let reportScroll = NSScrollView()
    private let taskView = NSTextView()
    private let taskPlaceholder = SwarmHintLabel(frame: .zero)
    private let reportView = NSTextView()

    private let heading = caption("", 20, .semibold, .labelColor)
    private let swarmSubtitle = caption("", 12.5, .regular, .labelColor)
    private let accessLabel = caption("", 12, .medium, .labelColor)
    private let peerCountLabel = caption("", 11.5, .medium, .labelColor)
    private let rosterHeader = caption("", 12.5, .medium, .labelColor)
    private let footnoteLabel = caption(L("Без оркестратора", "No leader"), 11.5, .regular, .labelColor)
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = caption("", 15, .semibold, .labelColor)
    private let metaLabel = caption("", 12, .regular, .labelColor)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    private let roundsPicker = NSPopUpButton()
    private let minutesField = NSTextField(string: "15")
    private let minutesStepper = NSStepper()
    private let roundPicker = NSPopUpButton()
    private let addPeerButton = NSButton(title: "", target: nil, action: nil)
    private let switchButton = NSButton(title: "", target: nil, action: nil)
    private let refreshButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = FlowButton("", .secondary)
    private let closeButton = FlowButton("", .quiet)
    private let startButton = FlowButton("", .primary)

    private var peerRows = [NSPopUpButton]()
    private var peerRemoveButtons = [Tool]()

    private var rosterMode: RosterMode = .custom
    private var customPeers = [Peer]()
    private var customPrepared = false

    private var snapshot: SwarmSnapshot = .empty
    private var roundSnapshots: [Int: SwarmHistoryRound] = [:]
    private var renderedRound: SwarmHistoryRound?
    private var viewedRound: Int?
    private var roundMenuKeys: [Int] = []
    private var showingRun = false
    private var renderedEvents: [SwarmEvent]?
    private enum Change { case start, stop, message, invite }
    private var pending: Change?
    private var sending: Bool { pending == .message }
    private var inviting: Bool { pending == .invite }

    private var actionError: String?
    private var statusError: String?

    private var confirming = false
    private var starting: Bool { pending == .start }
    private var stopping: Bool { pending == .stop }
    private var refreshing = false
    private var operationEpoch = 0
    private var monitor: Task<Void, Never>?
    private var monitorPaused = false

    private var primaryInk: NSColor { usesPrismSettings ? PrismChrome.text : paint.text }
    private var secondaryInk: NSColor { usesPrismSettings ? SettingsInk.secondary : paint.secondary }
    private var lineInk: NSColor { usesPrismSettings ? SettingsInk.line : paint.line }
    private var fieldInk: NSColor { usesPrismSettings ? NSColor(white: 0.055, alpha: 1) : paint.panel }
    private var accentInk: NSColor { usesPrismSettings ? PrismChrome.text : paint.accent }
    private var busy: Bool { pending != nil || confirming }
    private var locked: Bool { busy || snapshot.status == .running }
    private var canStop: Bool { !busy && snapshot.status == .running && !snapshot.id.isEmpty }
    private var canDirect: Bool { canStop && snapshot.live }
    private var canInvite: Bool {
        canDirect && !snapshot.members.isEmpty && snapshot.members.count < snapshot.maxPeers
    }
    private var minutes: Int? {
        guard let value = Int(minutesField.stringValue.trimmingCharacters(in: .whitespaces)),
              Self.minuteRange.contains(value) else { return nil }
        return value
    }

    init(target: ProjectChannel, paint: Paint, roster: TeamRoster, available: [AgentKind]) {
        self.target = target
        self.paint = paint
        self.configuredInput = roster
        var kinds = [AgentKind]()
        for kind in AgentKind.allCases where kind.supportsTeam && available.contains(kind) {
            kinds.append(kind)
        }
        self.availableKinds = kinds
        super.init(contentRect: CGRect(x: 0, y: 0, width: 760, height: 530),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        title = L("Рой", "Swarm")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        let solid = usesPrismSettings ? NSColor.black : paint.solid
        backgroundColor = solid
        contentView = root
        root.layer?.backgroundColor = solid.cgColor
        rosterMode = configuredInput.slots.isEmpty ? .custom : .configured
        setup.frame = CGRect(x: 0, y: 70, width: 760, height: 400)
        activity.frame = setup.frame
        root.add(setup, activity)
        configureHeader()
        configurePeers()
        configureControls()
        configureTask()
        configureReports()
        configureComposer()
        configureFooter()
        rebuildSummary()
        if rosterMode == .custom {
            prepareCustomPeers()
            rebuildPeerRows()
        }
        initialFirstResponder = taskView
        refreshUI(scrollReports: true)
        for event in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                      NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)),
                                                   name: event, object: nil)
        }
        startMonitor()
    }

    override var canBecomeKey: Bool { true }

    /// PrismFlowPreview can supply successive snapshots without a live project channel.
    @discardableResult
    func previewRunning(_ raw: [String: Any]? = nil) -> Bool {
        guard isFlowPreview else { return false }
        guard let next = try? SwarmSnapshot(raw ?? Self.previewSnapshot()) else { return false }
        let advance = apply(next, resetHistory: false)
        showingRun = next.status != .none
        refreshUI(scrollReports: advance)
        return true
    }

    private static func previewSnapshot() -> [String: Any] {
        guard isFlowPreview else { return [:] }
        let first = ["id": "one", "profile": "codex", "status": "done",
                     "report": L("Проверил запуск без сети. Список проектов доступен.",
                                 "Verified offline startup. The project list is available.")]
        let second = ["id": "two", "profile": "opencode", "status": "done",
                      "report": L("Нашёл задержку при повторном открытии окна.",
                                  "Found a delay when reopening the window.")]
        let events: [[String: Any]] = [
            ["kind": "peer", "author": "2 · opencode", "round": 1,
             "text": L("Проверю повторное открытие окна.", "I’ll check reopening the window.")],
            ["kind": "user", "author": "user", "round": 1,
             "text": L("Проверьте также запуск без сети.", "Please check offline startup too.")],
            ["kind": "system", "author": "system", "round": 2,
             "text": L("Новый участник подключился.", "Another peer joined.")],
            ["kind": "peer", "author": "1 · codex", "round": 2,
             "text": L("Запуск без сети проверен.", "Offline startup verified.")]
        ]
        return ["id": "preview", "status": "running", "live": true, "maxPeers": 8,
                "round": 2, "rounds": 3, "task": L("Проверьте запуск приложения.", "Check app startup."),
                "history": [["round": 1, "members": [first, second]] as [String: Any]],
                "members": [first, ["id": "two", "profile": "opencode", "status": "running"],
                            ["id": "three", "profile": "codex", "status": "running"]],
                "events": events]
    }

    // MARK: - Layout

    private func configureHeader() {
        heading.stringValue = L("Рой", "Swarm")
        heading.font = Prism.font(20, .semibold)
        heading.textColor = primaryInk
        heading.frame = CGRect(x: 20, y: 17, width: 280, height: 26)
        heading.setAccessibilityLabel(heading.stringValue)

        swarmSubtitle.stringValue = "\(target.title)   ·   \(L("общая задача без оркестратора", "shared task without a leader"))"
        swarmSubtitle.font = Prism.font(12.5, .regular)
        swarmSubtitle.textColor = secondaryInk
        swarmSubtitle.frame = CGRect(x: 20, y: 43, width: 720, height: 18)
        swarmSubtitle.toolTip = target.title
        swarmSubtitle.setAccessibilityLabel(swarmSubtitle.stringValue)

        accessLabel.font = Prism.font(12, .medium)
        accessLabel.textColor = secondaryInk
        accessLabel.alignment = .right
        accessLabel.frame = CGRect(x: 310, y: 22, width: 304, height: 18)
        accessLabel.toolTip = L("Рой использует текущий уровень доступа. Он не меняется.", "The swarm uses the current access level. It is not changed.")

        let rule = Surface()
        rule.frame = CGRect(x: 20, y: 64, width: 720, height: 1)
        rule.layer?.backgroundColor = lineInk.cgColor
        root.add(heading, swarmSubtitle, accessLabel, rule)
    }

    private func configurePeers() {
        let peersTitle = caption(L("Состав роя", "Swarm Peers"), 13, .semibold, primaryInk)
        peersTitle.frame = CGRect(x: 20, y: 14, width: 170, height: 18)
        peerCountLabel.alignment = .right
        peerCountLabel.font = Prism.font(11.5, .medium)
        peerCountLabel.textColor = secondaryInk
        peerCountLabel.frame = CGRect(x: 200, y: 16, width: 122, height: 16)

        peerBox.frame = CGRect(x: 20, y: 42, width: 302, height: 216)
        peerBox.layer?.backgroundColor = fieldInk.cgColor
        peerBox.layer?.cornerRadius = 10
        peerBox.layer?.masksToBounds = true

        rosterHeader.font = Prism.font(12.5, .medium)
        rosterHeader.textColor = primaryInk
        rosterHeader.frame = CGRect(x: 10, y: 8, width: 282, height: 18)

        summaryScroll.frame = CGRect(x: 10, y: 30, width: 282, height: 148)
        summaryScroll.drawsBackground = false
        summaryScroll.hasVerticalScroller = true
        summaryScroll.autohidesScrollers = true
        summaryScroll.scrollerStyle = .overlay

        builderContainer.frame = CGRect(x: 0, y: 30, width: 302, height: 148)

        footnoteLabel.font = Prism.font(11.5, .regular)
        footnoteLabel.textColor = secondaryInk
        footnoteLabel.frame = CGRect(x: 10, y: 185, width: 124, height: 18)

        addPeerButton.title = L("Добавить", "Add Peer")
        addPeerButton.target = self
        addPeerButton.action = #selector(addPeer)
        SettingsInk.action(addPeerButton, icon: "plus")
        addPeerButton.alignment = .left
        addPeerButton.imagePosition = .imageLeading
        addPeerButton.frame = CGRect(x: 10, y: 182, width: 112, height: 24)
        addPeerButton.toolTip = L("Добавить исполнителя (до 8). Один CLI можно выбрать дважды.", "Add a peer (up to 8). The same CLI can be selected twice.")
        addPeerButton.setAccessibilityLabel(L("Добавить исполнителя", "Add Peer"))

        switchButton.target = self
        switchButton.action = #selector(toggleRosterMode)
        SettingsInk.action(switchButton)
        switchButton.alignment = .right
        switchButton.frame = CGRect(x: 138, y: 182, width: 154, height: 24)
        switchButton.toolTip = L("Изменения состава действуют только для этого роя и не меняют команду проекта.", "Roster changes apply only to this swarm and do not change the project team.")

        peerBox.add(rosterHeader, summaryScroll, builderContainer, addPeerButton, footnoteLabel, switchButton)
        setup.add(peersTitle, peerCountLabel, peerBox)
    }

    private func configureControls() {
        let roundsCaption = caption(L("Раунды", "Rounds"), 12, .medium, secondaryInk)
        roundsCaption.frame = CGRect(x: 20, y: 280, width: 54, height: 18)
        roundsPicker.frame = CGRect(x: 76, y: 274, width: 60, height: 28)
        roundsPicker.autoenablesItems = false
        roundsPicker.addItems(withTitles: Self.roundRange.map(String.init))
        roundsPicker.selectItem(at: 1)
        roundsPicker.setAccessibilityLabel(L("Число раундов", "Number of rounds"))
        roundsPicker.toolTip = L("От 1 до 8 раундов", "1 to 8 rounds")
        FlowInk.menu(roundsPicker)

        let minutesCaption = caption(L("Лимит, мин", "Limit, min"), 12, .medium, secondaryInk)
        minutesCaption.frame = CGRect(x: 154, y: 280, width: 78, height: 18)
        minutesField.frame = CGRect(x: 234, y: 276, width: 56, height: 24)
        minutesField.alignment = .center
        minutesField.font = Prism.font(13, .medium)
        minutesField.delegate = self
        minutesField.setAccessibilityLabel(L("Лимит времени в минутах", "Time limit in minutes"))
        minutesField.toolTip = L("От 1 до 180 минут на весь рой", "1 to 180 minutes for the whole run")
        minutesStepper.frame = CGRect(x: 294, y: 273, width: 22, height: 30)
        minutesStepper.minValue = Double(Self.minuteRange.lowerBound)
        minutesStepper.maxValue = Double(Self.minuteRange.upperBound)
        minutesStepper.valueWraps = false
        minutesStepper.integerValue = 15
        minutesStepper.target = self
        minutesStepper.action = #selector(stepMinutes)
        minutesStepper.setAccessibilityLabel(L("Изменить лимит времени", "Adjust time limit"))

        let explanation = NSTextField(wrappingLabelWithString: L(
            "В каждом раунде участники работают параллельно. В следующем они сверяют отчёты и уточняют результат.",
            "Peers work in parallel each round. In the next round they compare reports and refine the result."))
        explanation.font = Prism.font(12, .regular)
        explanation.textColor = secondaryInk
        explanation.frame = CGRect(x: 20, y: 316, width: 302, height: 76)
        setup.add(roundsCaption, roundsPicker, minutesCaption, minutesField, minutesStepper, explanation)
    }

    @objc private func stepMinutes() {
        minutesField.integerValue = minutesStepper.integerValue
        refreshUI()
    }

    func controlTextDidChange(_ notification: Notification) {
        if let minutes { minutesStepper.integerValue = minutes }
        refreshUI()
    }

    // All four text areas share the same wrapping, insets and scrolling behavior.
    private func configureText(_ view: NSTextView, in box: Surface, scroll: NSScrollView,
                               label: String, placeholder: SwarmHintLabel? = nil) {
        box.layer?.backgroundColor = fieldInk.cgColor
        box.layer?.masksToBounds = true
        scroll.frame = box.bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        view.frame = CGRect(origin: .zero, size: scroll.contentSize)
        view.textContainer?.containerSize = CGSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 8, height: 10)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.isEditable = placeholder != nil
        view.isSelectable = true
        view.isRichText = placeholder == nil
        view.drawsBackground = false
        view.backgroundColor = .clear
        view.font = Prism.font(13, .regular)
        view.textColor = primaryInk
        view.setAccessibilityLabel(label)
        scroll.documentView = view
        box.add(scroll)

        guard let placeholder else { return }
        view.allowsUndo = true
        view.insertionPointColor = primaryInk
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.delegate = self
        placeholder.font = view.font
        placeholder.textColor = secondaryInk.withAlphaComponent(0.8)
        placeholder.isEditable = false
        placeholder.isSelectable = false
        placeholder.isBordered = false
        placeholder.drawsBackground = false
        placeholder.lineBreakMode = .byTruncatingTail
        placeholder.maximumNumberOfLines = 1
        placeholder.frame = CGRect(x: 12, y: 10, width: box.bounds.width - 24, height: 18)
        box.add(placeholder)
    }

    private func configureTask() {
        let title = caption(L("Общая задача", "Shared Task"), 13, .semibold, primaryInk)
        title.frame = CGRect(x: 346, y: 14, width: 394, height: 18)
        taskBox.frame = CGRect(x: 346, y: 42, width: 394, height: 216)
        taskPlaceholder.stringValue = L("Опиши общую задачу…", "Describe the shared task…")
        configureText(taskView, in: taskBox, scroll: taskScroll, label: title.stringValue, placeholder: taskPlaceholder)
        hintLabel.font = Prism.font(12, .regular)
        hintLabel.maximumNumberOfLines = 3
        hintLabel.frame = CGRect(x: 346, y: 274, width: 394, height: 54)
        setup.add(title, taskBox, hintLabel)
    }

    private func configureReports() {
        refreshButton.title = L("Обновить", "Refresh")
        refreshButton.target = self
        refreshButton.action = #selector(refreshPressed)
        SettingsInk.action(refreshButton, icon: "arrow.clockwise")
        refreshButton.frame = CGRect(x: 626, y: 18, width: 114, height: 24)
        refreshButton.setAccessibilityLabel(L("Обновить состояние роя", "Refresh Swarm Status"))

        errorLabel.font = Prism.font(12, .regular)
        errorLabel.textColor = .systemOrange
        errorLabel.maximumNumberOfLines = 2
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.isSelectable = true
        root.add(refreshButton, errorLabel)

        statusLabel.font = Prism.font(15, .semibold)
        statusLabel.frame = CGRect(x: 20, y: 6, width: 178, height: 22)
        metaLabel.textColor = secondaryInk
        metaLabel.frame = CGRect(x: 202, y: 9, width: 378, height: 18)
        runTask.textColor = secondaryInk
        runTask.frame = CGRect(x: 20, y: 34, width: 720, height: 19)

        inviteButton.title = L("Пригласить…", "Invite Peer…")
        inviteButton.target = self
        inviteButton.action = #selector(invitePeer)
        inviteButton.frame = CGRect(x: 590, y: 0, width: 150, height: 32)

        let feedTitle = caption(L("Общий канал", "Shared Channel"), 13, .semibold, primaryInk)
        feedTitle.frame = CGRect(x: 20, y: 66, width: 354, height: 20)
        let reportsTitle = caption(L("Отчёты", "Reports"), 13, .semibold, primaryInk)
        reportsTitle.frame = CGRect(x: 396, y: 66, width: 144, height: 20)
        roundPicker.frame = CGRect(x: 548, y: 61, width: 192, height: 28)
        roundPicker.autoenablesItems = false
        roundPicker.target = self
        roundPicker.action = #selector(selectRound)
        FlowInk.menu(roundPicker)
        roundPicker.setAccessibilityLabel(L("Раунд для просмотра", "Round to View"))

        feedBox.frame = CGRect(x: 20, y: 94, width: 356, height: 216)
        reportBox.frame = CGRect(x: 396, y: 94, width: 344, height: 216)
        configureText(feedView, in: feedBox, scroll: feedScroll, label: feedTitle.stringValue)
        configureText(reportView, in: reportBox, scroll: reportScroll, label: reportsTitle.stringValue)
        activity.add(statusLabel, metaLabel, runTask, inviteButton, feedTitle, reportsTitle,
                     roundPicker, feedBox, reportBox)
    }

    private func configureComposer() {
        composer.frame = CGRect(x: 20, y: 320, width: 720, height: 80)
        directionBox.frame = CGRect(x: 0, y: 0, width: 588, height: 54)
        directionPlaceholder.stringValue = L("Дай указание всем участникам…", "Send direction to all peers…")
        configureText(directionView, in: directionBox, scroll: NSScrollView(),
                      label: L("Указание рою", "Direction for the swarm"), placeholder: directionPlaceholder)
        directionHint.frame = CGRect(x: 0, y: 58, width: 586, height: 18)
        directionHint.textColor = secondaryInk
        sendButton.target = self
        sendButton.action = #selector(sendDirection)
        sendButton.frame = CGRect(x: 600, y: 10, width: 120, height: 32)
        byteCount.alignment = .right
        byteCount.frame = CGRect(x: 592, y: 58, width: 128, height: 18)
        composer.add(directionBox, directionHint, sendButton, byteCount)
        activity.add(composer)
    }

    private func configureFooter() {
        let rule = Surface()
        rule.frame = CGRect(x: 20, y: 472, width: 720, height: 1)
        rule.layer?.backgroundColor = lineInk.cgColor

        cancelButton.title = L("Отменить рой", "Cancel Swarm")
        cancelButton.target = self
        cancelButton.action = #selector(cancelSwarm)
        cancelButton.frame = CGRect(x: 486, y: 482, width: 158, height: 32)
        cancelButton.toolTip = L("Остановить выполняющийся рой", "Stop the running swarm")
        cancelButton.setAccessibilityLabel(L("Отменить рой", "Cancel Swarm"))

        closeButton.title = L("Закрыть", "Close")
        closeButton.target = self
        closeButton.action = #selector(dismiss)
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.frame = CGRect(x: 652, y: 482, width: 88, height: 32)

        startButton.title = L("Запустить", "Start")
        startButton.target = self
        startButton.action = #selector(requestStart)
        startButton.frame = CGRect(x: 516, y: 482, width: 128, height: 32)
        startButton.toolTip = L("Подтвердить состав и запустить общий раунд", "Confirm the peers and start the shared rounds")
        startButton.setAccessibilityLabel(L("Запустить рой", "Start Swarm"))

        teamButton.title = L("Команда", "Team")
        teamButton.image = glyph("chevron.left", size: 13)
        teamButton.imagePosition = .imageLeading
        teamButton.frame = CGRect(x: 20, y: 482, width: 116, height: 32)
        teamButton.isHidden = true
        teamButton.target = self
        teamButton.action = #selector(returnToTeam)

        historyButton.target = self
        historyButton.action = #selector(toggleHistory)
        historyButton.frame = CGRect(x: 336, y: 482, width: 172, height: 32)
        chatButton.frame = CGRect(x: 152, y: 482, width: 150, height: 32)
        chatButton.target = self
        chatButton.action = #selector(openChat)
        chatButton.toolTip = L("Открыть переписку справа от терминалов", "Open the chat beside the terminals")
        root.add(rule, teamButton, chatButton, historyButton, cancelButton, closeButton, startButton)
    }

    // MARK: - Roster

    private static func swarmRoster(from source: TeamRoster, available: [AgentKind]) -> TeamRoster? {
        guard !source.slots.isEmpty else { return nil }
        if let shared = source.sharedLimit, shared != 4 { return nil }
        var merged = [TeamSlot]()
        var total = 0
        for slot in source.slots {
            guard slot.quantity > 0, slot.kind != .zsh, available.contains(slot.kind),
                  slot.options.valid(for: slot.kind) else { return nil }
            total += slot.quantity
            guard total <= 8 else { return nil }
            if let index = merged.firstIndex(where: { $0.kind == slot.kind && $0.options == slot.options }) {
                merged[index].quantity += slot.quantity
            } else {
                merged.append(TeamSlot(kind: slot.kind, options: slot.options, quantity: slot.quantity))
            }
        }
        guard total >= 2, total <= 8, !merged.isEmpty else { return nil }
        let result = TeamRoster(slots: merged, sharedLimit: source.sharedLimit)
        guard result.validPool, total <= result.limit else { return nil }
        return result
    }

    private var configuredRoster: TeamRoster? {
        Self.swarmRoster(from: configuredInput, available: availableKinds)
    }

    private var configuredTotal: Int { max(0, configuredInput.total) }

    private var configuredProblem: String? {
        let source = configuredInput
        guard !source.slots.isEmpty else { return nil }
        if let shared = source.sharedLimit, shared != 4 {
            return L("В составе команды недопустимый общий лимит. Измени состав только для роя.",
                     "The team roster has an unsupported shared limit. Override the roster for this swarm.")
        }
        if source.slots.contains(where: { $0.quantity <= 0 || !$0.options.valid(for: $0.kind) }) {
            return L("В составе команды есть недоступные настройки. Измени состав только для роя.",
                     "The team roster has unsupported settings. Override the roster for this swarm.")
        }
        if source.slots.contains(where: { $0.kind == .zsh || !availableKinds.contains($0.kind) }) {
            return L("В команде есть недоступный CLI. Измени состав только для роя.",
                     "The team roster includes an unavailable CLI. Override the roster for this swarm.")
        }
        let total = configuredTotal
        if total < 2 {
            return L("В команде меньше 2 исполнителей. Измени состав только для роя.",
                     "The team has fewer than 2 peers. Override the roster for this swarm.")
        }
        if total > 8 {
            return L("В команде \(total) исполнителей, а рою нужно 2–8. Измени состав только для роя.",
                     "The team has \(total) peers, but a swarm needs 2–8. Override the roster for this swarm.")
        }
        if let shared = source.sharedLimit, total > shared {
            return L("Общий лимит команды — \(shared). Рою нужны все \(total) сразу. Измени состав только для роя.",
                     "The team limit is \(shared). A swarm runs all \(total) at once. Override the roster for this swarm.")
        }
        if configuredRoster == nil {
            return L("Состав команды не подходит для роя. Измени состав только для роя.",
                     "The team roster isn't valid for a swarm. Override the roster for this swarm.")
        }
        return nil
    }

    private func configuredPeerKindsForOverride() -> [AgentKind]? {
        guard !configuredInput.slots.isEmpty else { return nil }
        var kinds = [AgentKind]()
        for slot in configuredInput.slots {
            guard slot.quantity > 0, slot.kind != .zsh, availableKinds.contains(slot.kind),
                  slot.options.valid(for: slot.kind) else { return nil }
            if kinds.count + slot.quantity > 8 { return nil }
            for _ in 0..<slot.quantity { kinds.append(slot.kind) }
        }
        guard (2...8).contains(kinds.count) else { return nil }
        return kinds
    }

    private func customRoster() -> TeamRoster? {
        let kinds = customPeers.compactMap { $0.kind }
        guard kinds.count == customPeers.count, (2...8).contains(kinds.count) else { return nil }
        var slots = [TeamSlot]()
        for kind in kinds {
            guard kind != .zsh, availableKinds.contains(kind) else { return nil }
            if let index = slots.firstIndex(where: { $0.kind == kind }) {
                slots[index].quantity += 1
            } else {
                slots.append(TeamSlot(kind: kind, options: .newWorker(kind), quantity: 1))
            }
        }
        let roster = TeamRoster(slots: slots)
        guard roster.validPool, (2...8).contains(roster.total) else { return nil }
        return roster
    }

    private func selectedRoster() -> TeamRoster? {
        switch rosterMode {
        case .configured: return configuredRoster
        case .custom: return customRoster()
        }
    }

    private func prepareCustomPeers() {
        guard !customPrepared else { return }
        customPrepared = true
        if let kinds = configuredPeerKindsForOverride() {
            customPeers = kinds.map { Peer(kind: $0) }
        } else {
            customPeers = [Peer(kind: nil), Peer(kind: nil)]
        }
        while customPeers.count < 2 { customPeers.append(Peer(kind: nil)) }
        if customPeers.count > 8 { customPeers = Array(customPeers.prefix(8)) }
    }

    private func rebuildSummary() {
        summaryScroll.document.clear()
        let width: CGFloat = 280
        let height = max(148, CGFloat(max(configuredInput.slots.count, 1)) * 21)
        summaryScroll.document.frame = CGRect(x: 0, y: 0, width: width, height: height)
        for (index, slot) in configuredInput.slots.enumerated() {
            let usable = slot.quantity > 0 && slot.kind != .zsh && availableKinds.contains(slot.kind) && slot.options.valid(for: slot.kind)
            let base = "\(slot.quantity)× \(slot.options.label(slot.kind.title))"
            let text = usable ? base : base + "  ·  " + L("недоступно", "unavailable")
            let label = caption(text, 12.5, .regular, usable ? primaryInk : .systemOrange)
            label.frame = CGRect(x: 2, y: CGFloat(index) * 21, width: width - 8, height: 18)
            label.toolTip = text
            summaryScroll.document.addSubview(label)
        }
    }

    private func rebuildPeerRows() {
        builderContainer.clear()
        peerRows.removeAll()
        peerRemoveButtons.removeAll()
        let columns: [CGFloat] = [10, 156]
        for (index, peer) in customPeers.enumerated() {
            let x = columns[index % 2]
            let y = 5 + CGFloat(index / 2) * 35
            let popup = NSPopUpButton(frame: CGRect(x: x, y: y, width: 110, height: 26), pullsDown: false)
            popup.autoenablesItems = false
            popup.addItem(withTitle: L("Выбери CLI…", "Choose CLI…"))
            popup.lastItem?.representedObject = nil
            for kind in availableKinds {
                popup.addItem(withTitle: kind.title)
                popup.lastItem?.representedObject = kind.rawValue
                if usesPrismSettings { popup.lastItem?.image = glyph(kind.symbol, size: 13) }
            }
            if let selected = peer.kind, let kindIndex = availableKinds.firstIndex(of: selected) {
                popup.selectItem(at: kindIndex + 1)
            } else {
                popup.selectItem(at: 0)
            }
            popup.tag = index
            popup.target = self
            popup.action = #selector(peerKindChanged(_:))
            popup.setAccessibilityLabel("\(L("Исполнитель", "Peer")) \(index + 1)")
            popup.toolTip = peer.kind?.title ?? L("Выбери CLI для исполнителя", "Choose a CLI for this peer")
            FlowInk.menu(popup)
            builderContainer.addSubview(popup)
            peerRows.append(popup)

            let remove = Tool("minus.circle", L("Убрать исполнителя", "Remove Peer"), secondaryInk, size: 13) { [weak self] in
                self?.removePeer(at: index)
            }
            remove.frame = CGRect(x: x + 112, y: y + 1, width: 24, height: 24)
            if usesPrismSettings { remove.styleToolbar() }
            builderContainer.addSubview(remove)
            peerRemoveButtons.append(remove)
        }
    }

    private func updateRosterModeUI() {
        let configured = rosterMode == .configured
        summaryScroll.isHidden = !configured
        builderContainer.isHidden = configured
        addPeerButton.isHidden = configured
        if configured {
            rosterHeader.stringValue = L("Из команды проекта", "From the project team")
            footnoteLabel.isHidden = false
            footnoteLabel.stringValue = L("Без оркестратора", "No leader")
            footnoteLabel.textColor = secondaryInk
            switchButton.isHidden = false
            switchButton.title = configuredRoster == nil
                ? L("Собрать для роя", "Build for Swarm")
                : L("Изменить для роя", "Override for Swarm")
        } else {
            rosterHeader.stringValue = L("Только для этого роя", "For this swarm only")
            footnoteLabel.isHidden = true
            switchButton.isHidden = configuredInput.slots.isEmpty
            switchButton.title = L("Состав команды", "Use Team Roster")
        }
        rosterHeader.setAccessibilityLabel(rosterHeader.stringValue)
        rosterHeader.toolTip = rosterHeader.stringValue
    }

    @objc private func toggleRosterMode() {
        guard !locked else { return }
        if rosterMode == .configured {
            prepareCustomPeers()
            rosterMode = .custom
            rebuildPeerRows()
        } else if !configuredInput.slots.isEmpty {
            rosterMode = .configured
        }
        refreshUI()
    }

    @objc private func addPeer() {
        guard !locked, rosterMode == .custom, !availableKinds.isEmpty, customPeers.count < 8 else { return }
        customPeers.append(Peer(kind: nil))
        rebuildPeerRows()
        refreshUI()
    }

    private func removePeer(at index: Int) {
        guard !locked, rosterMode == .custom, customPeers.count > 2, customPeers.indices.contains(index) else { return }
        customPeers.remove(at: index)
        rebuildPeerRows()
        refreshUI()
    }

    @objc private func peerKindChanged(_ sender: NSPopUpButton) {
        let index = sender.tag
        guard customPeers.indices.contains(index) else { return }
        guard let raw = sender.selectedItem?.representedObject as? String else {
            customPeers[index].kind = nil
            sender.toolTip = L("Выбери CLI для исполнителя", "Choose a CLI for this peer")
            refreshUI()
            return
        }
        guard let kind = AgentKind(rawValue: raw), availableKinds.contains(kind) else { return }
        customPeers[index].kind = kind
        sender.toolTip = kind.title
        refreshUI()
    }

    // MARK: - Status and reports

    private func apply(_ next: SwarmSnapshot, resetHistory: Bool) -> Bool {
        let oldMax = roundSnapshots.keys.max()
        let changedRun = resetHistory || next.id != snapshot.id
        if changedRun {
            roundSnapshots.removeAll()
            viewedRound = nil
            renderedEvents = nil
            renderedRound = nil
            directionView.string = ""
            showingRun = next.status == .running || resetHistory
        }
        if next.status == .running { showingRun = true }
        if next.status == .none { showingRun = false }
        for item in next.history where item.round > 0 { roundSnapshots[item.round] = item }
        if next.status != .none, next.round > 0 {
            roundSnapshots[next.round] = SwarmHistoryRound(round: next.round, members: next.members)
        }
        snapshot = next
        onSnapshot?(next)
        return changedRun || (viewedRound == nil && roundSnapshots.keys.max() != oldMax)
    }

    private func refreshRoundMenu() {
        let keys = roundSnapshots.keys.sorted()
        if let viewedRound, !keys.contains(viewedRound) { self.viewedRound = nil }
        if keys != roundMenuKeys || roundPicker.numberOfItems == 0 {
            roundMenuKeys = keys
            roundPicker.removeAllItems()
            let latest = keys.last ?? 0
            roundPicker.addItem(withTitle: latest > 0 ? L("Последний · \(latest)", "Latest · \(latest)") : L("Последний", "Latest"))
            for key in keys {
                roundPicker.addItem(withTitle: L("Раунд \(key)", "Round \(key)"))
            }
        }
        let desired: Int
        if let viewedRound, let index = keys.firstIndex(of: viewedRound) {
            desired = index + 1
        } else {
            desired = 0
        }
        if roundPicker.numberOfItems > desired, roundPicker.indexOfSelectedItem != desired {
            roundPicker.selectItem(at: desired)
        }
        roundPicker.isEnabled = !keys.isEmpty
    }

    @objc private func selectRound() {
        let index = roundPicker.indexOfSelectedItem
        if index <= 0 || index > roundMenuKeys.count {
            viewedRound = nil
        } else {
            viewedRound = roundMenuKeys[index - 1]
        }
        refreshUI(scrollReports: true)
    }

    private func statusHeadline() -> String {
        if starting { return L("Запуск…", "Starting…") }
        if stopping { return L("Отмена…", "Cancelling…") }
        switch snapshot.status {
        case .none: return L("Рой не запущен", "No Active Swarm")
        case .running: return L("Рой выполняется", "Swarm Running")
        case .done: return L("Рой завершён", "Swarm Complete")
        case .cancelled: return L("Рой отменён", "Swarm Cancelled")
        case .failed: return L("Ошибка роя", "Swarm Failed")
        case .timeout: return L("Время истекло", "Swarm Timed Out")
        }
    }

    private func statusTone() -> NSColor {
        if starting || stopping { return accentInk }
        switch snapshot.status {
        case .running: return accentInk
        case .done: return primaryInk
        case .failed, .timeout: return .systemOrange
        case .none, .cancelled: return secondaryInk
        }
    }

    private func metaText() -> String {
        if starting { return L("Отправляю общую задачу выбранным CLI…", "Sending the shared task to the selected CLIs…") }
        if stopping { return L("Останавливаю выбранный рой…", "Stopping the selected swarm…") }
        if snapshot.status == .none {
            return roundSnapshots.isEmpty
                ? L("Запусков пока не было.", "No runs yet.")
                : L("Последний запуск сохранён в отчётах ниже.", "The last run is kept in the reports below.")
        }
        let total = max(snapshot.rounds, snapshot.round, 0)
        let roundText = total > 0
            ? L("Раунд \(snapshot.round) из \(total)", "Round \(snapshot.round) of \(total)")
            : L("Раунд \(snapshot.round)", "Round \(snapshot.round)")
        let totalPeers = snapshot.members.count
        let reports = snapshot.members.filter { $0.report != nil }.count
        return roundText + "   ·   " + L("Отчёты \(reports)/\(totalPeers)", "Reports \(reports)/\(totalPeers)")
            + "   ·   " + L("Участники \(totalPeers)/\(snapshot.maxPeers)", "Peers \(totalPeers)/\(snapshot.maxPeers)")
    }

    private func profileTitle(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return L("Исполнитель", "Peer") }
        if let kind = AgentKind(rawValue: value) { return kind.title }
        let pieces = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if let base = pieces.first, let kind = AgentKind(rawValue: String(base)) {
            var parts = [kind.title]
            if pieces.count > 1 {
                let tail = String(pieces[1])
                let modelAndEffort = tail.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: true)
                if let model = modelAndEffort.first, !model.isEmpty { parts.append(String(model)) }
                if modelAndEffort.count > 1, !modelAndEffort[1].isEmpty { parts.append(String(modelAndEffort[1])) }
            }
            return parts.joined(separator: " · ")
        }
        return value
    }

    private func memberStatusTitle(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch value.lowercased() {
        case "idle", "done", "completed", "complete", "finished", "ok", "success":
            return L("Готово", "Done")
        case "running", "active", "working", "in_progress":
            return L("В работе", "Running")
        case "pending", "queued", "waiting":
            return L("Ожидает", "Pending")
        case "failed", "error", "errored":
            return L("Ошибка", "Failed")
        case "cancelled", "canceled":
            return L("Отменён", "Cancelled")
        case "timeout", "timed_out", "timedout":
            return L("Время истекло", "Timed out")
        default:
            return value.isEmpty ? L("Нет статуса", "No status") : value
        }
    }

    private func appendEntry(to text: NSMutableAttributedString, heading: String, body: String,
                             tint: NSColor, muted: Bool = false) {
        let header = NSMutableParagraphStyle()
        header.paragraphSpacingBefore = text.length == 0 ? 0 : 13
        header.paragraphSpacing = 3
        let separator = text.length == 0 ? "" : "\n"
        text.append(NSAttributedString(string: separator + heading + "\n", attributes: [
            .font: Prism.font(12, .semibold), .foregroundColor: tint, .paragraphStyle: header
        ]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        text.append(NSAttributedString(string: body, attributes: [
            .font: Prism.font(13, .regular), .foregroundColor: muted ? secondaryInk : primaryInk,
            .paragraphStyle: paragraph
        ]))
    }

    private func renderFeed() {
        guard renderedEvents != snapshot.events else { return }
        // Stay at the tail only when the reader hasn't scrolled up to an older post.
        let visible = feedScroll.documentVisibleRect
        let follow = renderedEvents?.isEmpty != false || visible.maxY >= feedView.bounds.maxY - 12
        let text = NSMutableAttributedString()
        for event in snapshot.events {
            let author: String
            let tint: NSColor
            switch event.kind {
            case .user:
                author = L("Вы", "You")
                tint = accentInk
            case .system:
                author = L("Система", "System")
                tint = secondaryInk
            case .peer:
                if let peer = snapshot.members.first(where: { $0.id == event.member }), let name = peer.name {
                    author = name + " · " + profileTitle(peer.profile)
                } else {
                    author = profileTitle(event.author)
                }
                tint = primaryInk
            }
            let recipient = snapshot.members.first { $0.id == event.to }?.name.map { " → " + $0 } ?? ""
            let round = event.round > 0 ? L("   ·   Раунд \(event.round)", "   ·   Round \(event.round)") : ""
            appendEntry(to: text, heading: author + recipient + round, body: event.text, tint: tint, muted: event.kind == .system)
        }
        if text.length == 0 {
            appendEntry(to: text, heading: L("Сообщений пока нет", "No messages yet"),
                        body: L("Здесь видны только сообщения, опубликованные в общем канале.",
                                "Only messages posted to the shared channel appear here."), tint: primaryInk, muted: true)
        }
        renderedEvents = snapshot.events
        feedView.textStorage?.setAttributedString(text)
        if follow { feedView.scrollToEndOfDocument(nil) }
        else { feedView.scroll(visible.origin) }
    }

    private func renderReports(resetScroll: Bool) {
        let selected = (viewedRound ?? roundMenuKeys.last).flatMap { roundSnapshots[$0] }
        guard resetScroll || selected != renderedRound else { return }
        let text = NSMutableAttributedString()
        let members = selected?.members ?? []
        for (index, member) in members.enumerated() {
            let title = "\(member.name ?? String(index + 1))  ·  \(profileTitle(member.profile))"
            let status = memberStatusTitle(member.status)
            if let report = member.report {
                appendEntry(to: text, heading: title + "   ·   " + status, body: report, tint: primaryInk)
            } else {
                appendEntry(to: text, heading: title, body: status, tint: primaryInk, muted: true)
            }
        }
        if members.isEmpty {
            text.append(NSAttributedString(string: L("Отчётов пока нет.", "No reports yet."),
                                           attributes: [.font: Prism.font(13), .foregroundColor: secondaryInk]))
        }
        if !snapshot.task.isEmpty {
            appendEntry(to: text, heading: L("Общая задача", "Shared task"), body: snapshot.task,
                        tint: secondaryInk, muted: true)
        }
        let origin = reportScroll.documentVisibleRect.origin
        reportView.textStorage?.setAttributedString(text)
        renderedRound = selected
        if resetScroll { reportView.scrollToBeginningOfDocument(nil) }
        else { reportView.scroll(origin) }
    }

    private func rosterSummary(_ roster: TeamRoster) -> String {
        roster.slots.map { "\($0.quantity)× \($0.options.label($0.kind.title))" }.joined(separator: "  ·  ")
    }

    private var trimmedTask: String {
        taskView.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Refresh

    private var canPoll: Bool {
        isVisible && occlusionState.contains(.visible) && !isMiniaturized && sheetParent?.isMiniaturized != true
    }

    @objc private func visibilityChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === self || window === sheetParent else { return }
        if canPoll {
            if monitorPaused { startMonitor() }
        } else if monitor != nil && !refreshing {
            // Let an in-flight read finish. Only interrupt the wait between reads.
            stopMonitor(paused: true)
        }
    }

    private func startMonitor() {
        guard !isFlowPreview, monitor == nil else { return }
        monitorPaused = false
        monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let self {
                    guard self.canPoll else {
                        self.stopMonitor(paused: true)
                        return
                    }
                    await self.refreshStatus(manual: false)
                    guard !Task.isCancelled else { return }
                    guard self.snapshot.status == .running || self.starting else {
                        self.monitor = nil
                        return
                    }
                    guard self.canPoll else {
                        self.stopMonitor(paused: true)
                        return
                    }
                } else { return }
                let interval = self?.target.remote == nil ? 1500 : 4500
                do { try await Task.sleep(for: .milliseconds(interval)) }
                catch { return }
            }
        }
    }

    private func stopMonitor(paused: Bool = false) {
        monitorPaused = paused
        monitor?.cancel()
        monitor = nil
    }

    private func refreshStatus(manual: Bool) async {
        guard !isFlowPreview, !busy, !refreshing else { return }
        if manual { actionError = nil }
        refreshing = true
        let epoch = operationEpoch
        defer { refreshing = false }
        do {
            let raw = try await target.call(["op": "swarm_status"])
            guard !Task.isCancelled, epoch == operationEpoch, !busy else { return }
            let next = try SwarmSnapshot(raw)
            let advance = apply(next, resetHistory: false)
            statusError = nil
            refreshUI(scrollReports: advance)
        } catch {
            guard !Task.isCancelled, epoch == operationEpoch, !busy else { return }
            statusError = errorText(error)
            refreshUI()
        }
    }

    @objc private func refreshPressed() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshStatus(manual: true)
            if self.snapshot.status == .running { self.startMonitor() }
        }
    }

    private func errorText(_ error: Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? L("Неизвестная ошибка.", "Unknown error.") : text
    }

    private func hintMessage() -> (text: String, warning: Bool) {
        if confirming { return (L("Подтверди запуск в диалоге.", "Confirm the start in the dialog."), false) }
        if starting { return (L("Запускаю выбранных исполнителей…", "Starting the selected peers…"), false) }
        if availableKinds.isEmpty {
            return (L("Нет доступных CLI для роя.", "No CLIs are available for a swarm."), true)
        }
        if rosterMode == .configured, let problem = configuredProblem {
            return (problem, true)
        }
        if rosterMode == .custom, customRoster() == nil {
            return (L("Выбери от 2 до 8 исполнителей. Один CLI можно выбрать дважды.", "Choose 2–8 peers. The same CLI can be selected twice."), true)
        }
        if minutes == nil {
            return (L("Укажи лимит от 1 до 180 минут.", "Enter a time limit from 1 to 180 minutes."), true)
        }
        if trimmedTask.isEmpty {
            return (L("Например, «Проверьте первый запуск. Разделите проверку и сверьте выводы. Файлы не меняйте».",
                      "Try “Review the first launch. Divide up the checks, then compare findings. Leave files unchanged.”"), false)
        }
        if rosterMode == .configured {
            return (L("Состав команды используется без оркестратора.", "The team roster is used without a leader."), false)
        }
        return (L("Только для этого роя. Команда проекта не изменится.", "This swarm only. The project team stays unchanged."), false)
    }

    private func refreshUI(scrollReports: Bool = false) {
        let running = snapshot.status == .running
        let interactive = running && snapshot.live
        let editable = !locked && !showingRun
        setup.isHidden = showingRun
        activity.isHidden = !showingRun
        composer.isHidden = !interactive
        inviteButton.isHidden = !interactive
        cancelButton.isHidden = !running
        startButton.isHidden = showingRun
        chatButton.isHidden = !showingRun || !snapshot.chat
        chatButton.isEnabled = !busy
        historyButton.isHidden = running || snapshot.status == .none
        historyButton.title = showingRun ? L("Новый рой", "New Swarm") : L("Последний запуск", "Last Run")
        historyButton.isEnabled = !busy
        historyButton.frame.origin.x = showingRun ? 472 : 336
        teamButton.isEnabled = !busy
        let accessTitle = target.swarmAccess.title
        accessLabel.stringValue = L("Доступ: \(accessTitle)", "Access: \(accessTitle)")
        accessLabel.setAccessibilityLabel(accessLabel.stringValue)

        updateRosterModeUI()
        if rosterMode == .configured {
            peerCountLabel.stringValue = "\(configuredTotal) / 8"
            peerCountLabel.textColor = configuredRoster == nil ? .systemOrange : secondaryInk
        } else {
            let chosen = customPeers.reduce(0) { $0 + ($1.kind == nil ? 0 : 1) }
            peerCountLabel.stringValue = "\(chosen) / 8"
            peerCountLabel.textColor = customRoster() == nil ? .systemOrange : secondaryInk
        }
        peerCountLabel.setAccessibilityLabel(L("Исполнителей: \(peerCountLabel.stringValue)", "Peers: \(peerCountLabel.stringValue)"))

        roundsPicker.isEnabled = editable
        minutesField.isEnabled = editable
        minutesStepper.isEnabled = editable
        taskView.isEditable = editable
        addPeerButton.isEnabled = editable && customPeers.count < 8 && !availableKinds.isEmpty
        switchButton.isEnabled = editable
        for popup in peerRows { popup.isEnabled = editable }
        for button in peerRemoveButtons { button.isEnabled = editable && customPeers.count > 2 }
        taskPlaceholder.isHidden = !taskView.string.isEmpty

        let hint = hintMessage()
        hintLabel.stringValue = hint.text
        hintLabel.textColor = hint.warning ? .systemOrange : secondaryInk
        hintLabel.toolTip = hint.text
        hintLabel.setAccessibilityLabel(hint.text)

        statusLabel.stringValue = statusHeadline()
        statusLabel.textColor = statusTone()
        statusLabel.setAccessibilityLabel(statusLabel.stringValue)
        metaLabel.stringValue = metaText()
        metaLabel.setAccessibilityLabel(metaLabel.stringValue)

        runTask.stringValue = snapshot.task.components(separatedBy: .newlines).joined(separator: " ")
        runTask.toolTip = snapshot.task
        runTask.setAccessibilityLabel(snapshot.task)

        let candidates = [actionError, statusError, showingRun ? snapshot.error : nil]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        if let errorText = candidates.first {
            errorLabel.stringValue = errorText
            errorLabel.toolTip = errorText
            errorLabel.setAccessibilityLabel("\(L("Ошибка", "Error")): \(errorText)")
            errorLabel.isHidden = false
        } else {
            errorLabel.stringValue = ""
            errorLabel.toolTip = nil
            errorLabel.setAccessibilityLabel("")
            errorLabel.isHidden = true
        }

        if showingRun {
            // Reserve space for errors above the composer, or below the final reports.
            let bottom: CGFloat = interactive ? 310 : 392
            let height = bottom - feedBox.frame.minY - (errorLabel.isHidden ? 0 : 38)
            feedBox.frame.size.height = height
            reportBox.frame.size.height = height
            errorLabel.frame = CGRect(x: 20, y: activity.frame.minY + bottom - 34, width: 720, height: 34)
            refreshRoundMenu()
            renderFeed()
            renderReports(resetScroll: scrollReports)

            let full = snapshot.members.count >= snapshot.maxPeers
            inviteButton.title = inviting ? L("Приглашаю…", "Inviting…") : L("Пригласить…", "Invite Peer…")
            inviteButton.isEnabled = canInvite
            inviteButton.toolTip = full ? L("Лимит участников: \(snapshot.maxPeers).", "Peer limit: \(snapshot.maxPeers).")
                : L("Ещё один участник с профилем из этого роя начнёт в текущем раунде.",
                    "Another peer with an existing profile will join this round.")
            updateComposer()
        } else {
            errorLabel.frame = CGRect(x: 346, y: setup.frame.minY + 334, width: 394, height: 48)
        }

        startButton.title = starting ? L("Запуск…", "Starting…") : L("Запустить", "Start")
        startButton.isEnabled = editable && minutes != nil && selectedRoster() != nil && !trimmedTask.isEmpty
        startButton.setAccessibilityLabel(L("Запустить рой", "Start Swarm"))
        cancelButton.title = stopping ? L("Отмена…", "Cancelling…") : L("Отменить рой", "Cancel Swarm")
        cancelButton.isEnabled = canStop
        closeButton.isEnabled = !busy
        refreshButton.isEnabled = !busy
    }

    private var direction: String {
        directionView.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateComposer() {
        let bytes = direction.utf8.count
        let tooLong = bytes > Self.messageLimit
        byteCount.stringValue = L("\(bytes) / \(Self.messageLimit) Б", "\(bytes) / \(Self.messageLimit) B")
        byteCount.textColor = tooLong ? .systemOrange : secondaryInk
        byteCount.setAccessibilityLabel(byteCount.stringValue)
        directionPlaceholder.isHidden = !directionView.string.isEmpty
        if directionView.isEditable != canDirect { directionView.isEditable = canDirect }
        sendButton.title = sending ? L("Отправка…", "Sending…") : L("Отправить", "Send")
        sendButton.isEnabled = canDirect && bytes > 0 && !tooLong
        directionHint.textColor = tooLong ? .systemOrange : secondaryInk
        if tooLong {
            directionHint.stringValue = L("Сократи сообщение до 2000 байт UTF-8.", "Keep the message within 2000 UTF-8 bytes.")
        } else if snapshot.round < snapshot.rounds {
            directionHint.stringValue = L("Всем во входящие. Последнее указание повторится в следующем раунде.",
                                          "Sent to all inboxes. The latest direction repeats in the next round.")
        } else {
            directionHint.stringValue = L("Последний раунд. Участники увидят сообщение, когда проверят входящие.",
                                          "Final round. Peers see your message when they check their inbox.")
        }
        directionHint.setAccessibilityLabel(directionHint.stringValue)
    }

    func textDidChange(_ notification: Notification) {
        if notification.object as? NSTextView === directionView {
            updateComposer()
        } else {
            refreshUI()
        }
    }

    // MARK: - Actions

    @objc private func toggleHistory() {
        guard !locked, snapshot.status != .none else { return }
        showingRun.toggle()
        actionError = nil
        refreshUI(scrollReports: true)
        if !showingRun { makeFirstResponder(taskView) }
    }

    @objc private func returnToTeam() {
        guard !busy, let onReturnToTeam else { return }
        onReturnToTeam()
        dismiss()
    }

    @objc private func sendDirection() {
        let text = direction
        guard canDirect, !text.isEmpty, text.utf8.count <= Self.messageLimit else { return }
        submit(.message, ["op": "swarm_message", "id": snapshot.id, "text": text,
                          "request": UUID().uuidString])
    }

    @objc private func invitePeer() {
        let peers = snapshot.members
        guard canInvite else { return }
        let id = snapshot.id
        let picker = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 322, height: 28), pullsDown: false)
        picker.autoenablesItems = false
        for (index, peer) in peers.enumerated() {
            picker.addItem(withTitle: "\(peer.name ?? String(index + 1))  ·  \(profileTitle(peer.profile))")
            picker.lastItem?.representedObject = peer.id
        }
        picker.selectItem(at: 0)
        picker.setAccessibilityLabel(L("Чей профиль повторить", "Peer profile to duplicate"))
        FlowInk.menu(picker)
        let alert = NSAlert()
        alert.messageText = L("Пригласить ещё одного участника?", "Invite one more peer?")
        alert.informativeText = L(
            "Выбери, чей профиль повторить. Новый участник начнёт в текущем раунде. Он расходует дополнительную квоту и может увеличить стоимость. Команда проекта и права доступа не изменятся.",
            "Choose an existing profile for the new peer. They join this round, use additional quota and may increase costs. The project team and permissions stay unchanged.")
        alert.accessoryView = picker
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        alert.addButton(withTitle: L("Пригласить", "Invite"))
        confirming = true
        refreshUI()
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            self.confirming = false
            guard response == .alertSecondButtonReturn, self.canInvite, self.snapshot.id == id,
                  let member = picker.selectedItem?.representedObject as? String,
                  self.snapshot.members.contains(where: { $0.id == member }) else {
                self.refreshUI()
                return
            }
            self.submit(.invite, ["op": "swarm_add", "id": id, "member": member,
                                  "request": UUID().uuidString])
        }
    }

    @objc private func requestStart() {
        guard !showingRun, !locked else { return }
        let task = trimmedTask
        guard !task.isEmpty else { refreshUI(); return }
        guard task.utf8.count <= 8192 else {
            actionError = L("Сократи задачу до 8 КБ.", "Keep the task under 8 KiB.")
            refreshUI()
            return
        }
        guard let roster = selectedRoster() else { refreshUI(); return }
        let rounds = roundsPicker.indexOfSelectedItem + 1
        guard Self.roundRange.contains(rounds), let minutes else { refreshUI(); return }
        let object: [String: Any]
        do {
            object = try rosterObject(roster)
        } catch {
            actionError = errorText(error)
            refreshUI()
            return
        }
        let plan = StartPlan(task: task, rounds: rounds, minutes: minutes, roster: roster, rosterObject: object)
        confirming = true
        refreshUI()

        let access = target.swarmAccess
        let alert = NSAlert()
        alert.messageText = L("Запустить рой?", "Start Swarm?")
        alert.informativeText = confirmationText(plan: plan, access: access)
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        let launch = alert.addButton(withTitle: L("Запустить", "Start"))
        if usesPrismSettings { launch.hasDestructiveAction = true }
        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.confirming = false
            guard response == .alertSecondButtonReturn else {
                self.refreshUI()
                return
            }
            self.beginStart(plan)
        }
        let parent: NSWindow = self
        alert.beginSheetModal(for: parent, completionHandler: complete)
    }

    private func confirmationText(plan: StartPlan, access: AgentAccess) -> String {
        let previewLimit = 360
        let taskPreview: String
        if plan.task.count > previewLimit {
            taskPreview = String(plan.task.prefix(previewLimit)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        } else {
            taskPreview = plan.task
        }
        return [
            L("Проект: \(target.title)", "Project: \(target.title)"),
            L("Состав: \(rosterSummary(plan.roster))", "Peers: \(rosterSummary(plan.roster))"),
            L("Раунды: \(plan.rounds)   ·   Лимит: \(plan.minutes) мин", "Rounds: \(plan.rounds)   ·   Deadline: \(plan.minutes) min"),
            L("Текущий доступ: \(access.title) — не меняется.", "Current access: \(access.title) — unchanged."),
            L("Участники работают в одной папке без оркестратора. Каждый использует лимиты своего аккаунта.",
              "Peers share a folder and work without a lead. Each uses its own account quota."),
            "",
            L("Задача", "Task") + ":\n" + taskPreview
        ].joined(separator: "\n")
    }

    private func rosterObject(_ roster: TeamRoster) throws -> [String: Any] {
        let data: Data
        do {
            data = try JSONEncoder().encode(roster)
        } catch {
            throw SwarmPanelIssue(message:L("Не удалось подготовить состав роя.", "Couldn't prepare the swarm roster."))
        }
        guard let raw = try? JSONSerialization.jsonObject(with: data), let object = raw as? [String: Any] else {
            throw SwarmPanelIssue(message:L("Не удалось подготовить состав роя.", "Couldn't prepare the swarm roster."))
        }
        return object
    }

    private func beginStart(_ plan: StartPlan) {
        guard !locked else { refreshUI(); return }
        submit(.start, ["op": "swarm_start", "task": plan.task, "rounds": plan.rounds,
                        "minutes": plan.minutes, "roster": plan.rosterObject])
    }

    @objc private func cancelSwarm() {
        guard canStop else { return }
        submit(.stop, ["op": "swarm_stop", "id": snapshot.id])
    }

    // Serialize mutations and invalidate any poll that began before this request.
    private func submit(_ change: Change, _ request: [String: Any]) {
        guard !isFlowPreview, !busy else { refreshUI(); return }
        pending = change
        operationEpoch += 1
        actionError = nil
        statusError = nil
        refreshUI()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let raw = try await self.target.call(request)
                let next = try SwarmSnapshot(raw)
                self.pending = nil
                if change == .message { self.directionView.string = "" }
                let advance = self.apply(next, resetHistory: change == .start)
                self.refreshUI(scrollReports: advance)
                if change == .start, next.chat, self.onOpenChat != nil {
                    self.openChat()
                } else if next.status == .running { self.startMonitor() }
            } catch {
                self.pending = nil
                self.actionError = self.errorText(error)
                self.refreshUI()
            }
        }
    }

    @objc private func openChat() {
        guard !busy, snapshot.chat, let onOpenChat else { return }
        onOpenChat(snapshot)
        dismiss()
    }

    @objc func dismiss() {
        guard !busy else { return }
        stopMonitor()
        if let parent = sheetParent {
            parent.endSheet(self)
        } else {
            close()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    override func orderFront(_ sender: Any?) {
        super.orderFront(sender)
        startMonitor()
    }

    override func orderOut(_ sender: Any?) {
        stopMonitor()
        super.orderOut(sender)
    }

    override func close() {
        stopMonitor()
        super.close()
    }
}
