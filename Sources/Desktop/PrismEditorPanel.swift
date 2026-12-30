import AppKit
import Darwin

/// Lightweight text/code editor surface for one relative project path.
/// It uses the system NSTextView stack (input, selection, undo, find bar) and
/// saves only when the host calls `saveDocument()` or the user presses the save
/// control. Conflicts with agent edits are detected via content revisions.
@MainActor
final class PrismEditorPanel: Surface, NSTextViewDelegate {
    let path: String
    private let project: Project
    private let paint: Paint
    private let language: PrismSyntaxLanguage
    private let codeFont: NSFont
    private let codeSize: CGFloat = 13
    private let baseAttributes: [NSAttributedString.Key: Any]
    private let backend: (any PrismFileBackend)?
    private let setupError: PrismFileError?
    private var model: PrismEditorModel?

    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let statusLabel: NSTextField
    private let bannerLabel: NSTextField
    private let messageLabel: NSTextField
    private let banner = Surface()
    private let headerRule = Surface()
    private let footerRule = Surface()
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private var lineNumbers: PrismLineNumberView!
    private lazy var findTool: Tool = Tool("magnifyingglass", L("Найти в файле", "Find in file"),
                                           PrismChrome.secondary, size: 16) { [weak self] in self?.focusFind() }
    private lazy var saveTool: Tool = Tool("square.and.arrow.down", L("Сохранить (⌘S)", "Save (⌘S)"),
                                           PrismChrome.text, size: 16) { [weak self] in self?.saveDocument() }
    // On the desk the enclosing pane owns the only title row.
    var deskTools:[Tool] { [findTool,saveTool] }
    private lazy var reloadButton: PrismGitButton = {
        let button = PrismGitButton(L("Загрузить", "Reload"), ink: PrismChrome.text) { [weak self] in self?.reloadPressed() }
        button.toolTip = L("Загрузить файл с диска", "Reload file from disk")
        button.setAccessibilityLabel(L("Загрузить файл с диска", "Reload file from disk"))
        return button
    }()
    private lazy var overwriteButton: PrismGitButton = {
        let button = PrismGitButton(L("Перезаписать", "Overwrite"), ink: PrismChrome.text) { [weak self] in self?.overwritePressed() }
        button.toolTip = L("Перезаписать файл на диске", "Overwrite file on disk")
        button.setAccessibilityLabel(L("Перезаписать файл на диске", "Overwrite file on disk"))
        return button
    }()
    private lazy var retryButton: PrismGitButton = {
        let button = PrismGitButton(L("Повторить", "Retry"), ink: PrismChrome.text) { [weak self] in self?.retryPressed() }
        button.toolTip = L("Повторить загрузку файла", "Retry loading the file")
        button.setAccessibilityLabel(L("Повторить загрузку файла", "Retry loading the file"))
        return button
    }()

    private var isLoading = false
    private var isSaving = false
    private var conflict = false
    private var notice: String?
    private var statusNote: String?
    private var loadGeneration = 0
    private var loadTask: Task<Void, Never>?
    private var highlightTask: Task<Void, Never>?
    private var highlightGeneration = 0
    private var suppressTextChanges = false
    private var isApplyingHighlight = false
    // A late load in one pane must never clear another pane's undo history.
    private let editorUndo = UndoManager()

    /// Keep the host close guard active until a pending write is resolved.
    private(set) var isDirty = false

    /// Called when `isDirty` changes. Read `isDirty` for the new value.
    var onDirty: (() -> Void)?

    init(project: Project, path: String) {
        self.project = project
        self.path = path
        let style = Paint(style: DesktopStyle())
        paint = style
        language = PrismSyntaxLanguage(path: path)
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        codeFont = font
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        baseAttributes = [
            .font: font,
            .foregroundColor: style.text,
            .paragraphStyle: paragraph.copy() as? NSParagraphStyle ?? NSParagraphStyle.default
        ]
        let name = (path as NSString).lastPathComponent
        titleLabel = caption(name.isEmpty ? path : name, 13, .medium, PrismChrome.text)
        subtitleLabel = caption(project.title + " · " + path, 12, .regular, PrismChrome.secondary)
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel = caption("", 11.5, .regular, PrismChrome.secondary)
        bannerLabel = caption("", 12, .medium, PrismChrome.text)
        bannerLabel.lineBreakMode = .byTruncatingTail
        messageLabel = NSTextField(wrappingLabelWithString: "")
        messageLabel.font = Prism.font(12, .regular)
        messageLabel.textColor = PrismChrome.secondary
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 4
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.isSelectable = false
        messageLabel.isHidden = true

        let made = PrismFileBackendFactory.make(for: project)
        var setup: PrismFileError?
        var madeModel: PrismEditorModel?
        switch made {
        case .success(let value):
            backend = value
            do {
                madeModel = try PrismEditorModel(backend: value, path: path)
            } catch let error as PrismFileError {
                setup = error
            } catch {
                setup = .io(code: EIO)
            }
        case .failure(let error):
            backend = nil
            setup = error
        }
        setupError = setup
        model = madeModel

        super.init(isCanvasLab ? 10 : 0)

        layer?.backgroundColor = (isCanvasLab ? style.panel : PrismChrome.bar).cgColor
        layer?.borderWidth = isCanvasLab ? 1 : 0
        layer?.borderColor = style.line.cgColor
        layer?.masksToBounds = true
        frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        autoresizingMask = [.width, .height]

        statusLabel.font = .monospacedSystemFont(ofSize:11,weight:.regular)
        titleLabel.toolTip = path
        titleLabel.setAccessibilityLabel(L("Имя файла: \(name)", "File name: \(name)"))
        subtitleLabel.toolTip = project.remote == nil ? project.path + "/" + path : project.title

        headerRule.layer?.backgroundColor = PrismChrome.hair.cgColor
        footerRule.layer?.backgroundColor = PrismChrome.hair.cgColor
        banner.layer?.backgroundColor = PrismChrome.hover.cgColor
        banner.layer?.borderWidth = 1
        banner.layer?.borderColor = PrismChrome.hair.cgColor
        findTool.styleToolbar()
        saveTool.styleToolbar(primary: true)
        banner.add(bannerLabel, reloadButton, overwriteButton)
        banner.isHidden = true
        reloadButton.isHidden = true
        overwriteButton.isHidden = true

        configureTextView()
        add(titleLabel, subtitleLabel, findTool, saveTool, headerRule, banner,
            scroll, messageLabel, retryButton, footerRule, statusLabel)
        retryButton.isHidden = true
        updateLabels()
        updateBanner()
        refreshControls()
        if let setupError {
            showInitialError(setupError, retryable: false)
        } else if model == nil {
            showInitialError(.unavailableRoot, retryable: false)
        } else {
            loadDocument()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
        highlightTask?.cancel()
    }

    // MARK: - Public contract

    /// Saves the buffer atomically if the user changed it and the file on disk
    /// still matches the loaded revision. Never called automatically.
    func saveDocument() {
        guard !conflict else {return}
        persist(force:false)
    }

    private func persist(force:Bool, afterRemoteSave:(() -> Void)? = nil) {
        guard !isSaving, !isLoading, var current = model, current.loaded, current.isDirty else {return}
        guard project.station != nil else {
            let outcome = current.save(force:force)
            model = current
            handle(outcome)
            return
        }
        isSaving = true
        textView.isEditable = false
        statusNote = L("Сохраняю на Server AI…", "Saving to Server AI…")
        updateStatus()
        refreshControls()
        Task { @MainActor [weak self, current] in
            let outcome = await Task.detached(priority:.userInitiated) {
                current.writeSnapshot(force: force)
            }.value
            guard let self else {return}
            self.model?.finishSave(outcome, submittedText: current.text)
            self.isSaving = false
            self.textView.isEditable = true
            self.handle(outcome)
            if case .saved = outcome, !self.isDirty { afterRemoteSave?() }
        }
    }

    // A conflicting save needs an explicit choice. The default action
    // returns to the editor, leaving both versions untouched.
    static func closeAlert(path:String, conflict:Bool) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if conflict {
            alert.messageText = L("Файл «\(path)» изменён на диске", "“\(path)” changed on disk")
            alert.informativeText = L("Можно вернуться к правкам, оставить версию на диске или заменить её текстом редактора.",
                                      "Discard keeps the file on disk. Overwrite replaces it with your edits.")
            alert.addButton(withTitle:L("Продолжить правки", "Keep Editing"))
            alert.addButton(withTitle:L("Отбросить правки", "Discard My Edits")).hasDestructiveAction = true
            alert.addButton(withTitle:L("Перезаписать", "Overwrite")).hasDestructiveAction = true
        } else {
            alert.messageText = L("Сохранить изменения в «\(path)»?", "Save changes to “\(path)”?")
            alert.informativeText = L("Несохранённые изменения будут потеряны при закрытии.", "Unsaved changes will be lost when closing.")
            alert.addButton(withTitle:L("Сохранить", "Save"))
            alert.addButton(withTitle:L("Не сохранять", "Don't Save")).hasDestructiveAction = true
            alert.addButton(withTitle:L("Отмена", "Cancel")).keyEquivalent = "\u{1b}"
        }
        return alert
    }

    /// An inactive desk can still have a draft when the user quits.
    func allowClose(afterRemoteSave:(() -> Void)? = nil) -> Bool {
        guard !isSaving else {return false}
        guard isDirty, let current = model, current.loaded else { return true }
        guard window != nil || NSApp?.mainWindow != nil else { return false }
        let wasConflict = conflict
        let result = Self.closeAlert(path:path,conflict:wasConflict).runModal()
        guard !isSaving, conflict == wasConflict else { return false }
        if result == .alertSecondButtonReturn { return true }
        guard result == (wasConflict ? .alertThirdButtonReturn : .alertFirstButtonReturn) else { return false }
        persist(force:wasConflict,afterRemoteSave:afterRemoteSave)
        return !isDirty
    }

    // MARK: - Loading and saving

    private func loadDocument() {
        guard !isSaving else {return}
        loadGeneration += 1
        let token = loadGeneration
        loadTask?.cancel()
        highlightTask?.cancel()
        highlightGeneration += 1
        guard let backend, setupError == nil, model != nil else {
            showInitialError(setupError ?? .notLoaded, retryable: false)
            return
        }
        isLoading = true
        notice = nil
        if model?.loaded == true {
            textView.isEditable = false
            messageLabel.isHidden = true
            retryButton.isHidden = true
            statusLabel.stringValue = L("Загрузка…", "Loading…")
            statusLabel.toolTip = statusLabel.stringValue
        } else {
            messageLabel.stringValue = L("Загрузка…", "Loading…")
            messageLabel.toolTip = nil
            messageLabel.isHidden = false
            retryButton.isHidden = true
            textView.isEditable = false
            statusLabel.stringValue = L("Загрузка…", "Loading…")
            statusLabel.toolTip = statusLabel.stringValue
        }
        updateBanner()
        refreshControls()
        needsLayout = true

        let relative = path
        loadTask = Task { [weak self, backend] in
            do {
                let document = try await Task.detached(priority: .userInitiated) {
                    try backend.read(relative)
                }.value
                guard !Task.isCancelled, let self, self.loadGeneration == token else { return }
                self.finishLoad(.success(document))
            } catch let error as PrismFileError {
                guard !Task.isCancelled, let self, self.loadGeneration == token else { return }
                self.finishLoad(.failure(error))
            } catch {
                guard !Task.isCancelled, let self, self.loadGeneration == token else { return }
                self.finishLoad(.failure(.io(code: EIO)))
            }
        }
    }

    private func finishLoad(_ result: Result<PrismLoadedDocument, PrismFileError>) {
        isLoading = false
        switch result {
        case .success(let document):
            guard var current = model else {
                showInitialError(.notLoaded, retryable: false)
                return
            }
            current.apply(document)
            model = current
            applyDocumentToUI(document.text)
            conflict = false
            notice = nil
            messageLabel.isHidden = true
            messageLabel.toolTip = nil
            retryButton.isHidden = true
            statusNote = nil
            suppressTextChanges = true
            textView.isEditable = true
            suppressTextChanges = false
            syncDirty()
            lineNumbers.refresh()
            updateStatus()
            updateLabels()
            updateBanner()
            refreshControls()
            scheduleHighlight(immediate: true)
        case .failure(let error):
            if model?.loaded == true {
                textView.isEditable = true
                notice = error.localizedDescription
                updateBanner()
                updateStatus()
                refreshControls()
                needsLayout = true
            } else {
                showInitialError(error, retryable: true)
            }
        }
    }

    private func applyDocumentToUI(_ text: String) {
        suppressTextChanges = true
        isApplyingHighlight = true
        textView.string = text
        editorUndo.removeAllActions()
        let length = (text as NSString).length
        if length > 0, let storage = textView.textStorage {
            let undo = textView.undoManager
            undo?.disableUndoRegistration()
            storage.beginEditing()
            storage.setAttributes(baseAttributes, range: NSRange(location: 0, length: length))
            storage.endEditing()
            undo?.enableUndoRegistration()
        }
        textView.typingAttributes = baseAttributes
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        isApplyingHighlight = false
        suppressTextChanges = false
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        let clip = scroll.contentView
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
    }

    private func handle(_ outcome: PrismSaveOutcome) {
        switch outcome {
        case .saved(_):
            conflict = false
            notice = nil
            statusNote = model?.isDirty == true ? nil : L("Сохранено", "Saved")
            syncDirty()
            updateBanner()
            updateLabels()
            updateStatus()
            refreshControls()
        case .unchanged:
            syncDirty()
            updateStatus()
            refreshControls()
        case .conflict(_):
            conflict = true
            notice = nil
            statusNote = nil
            syncDirty()
            updateBanner()
            updateStatus()
            refreshControls()
        case .failure(let error):
            conflict = false
            notice = error.localizedDescription
            statusNote = nil
            syncDirty()
            updateBanner()
            updateStatus()
            refreshControls()
        }
        needsLayout = true
    }

    private func showInitialError(_ error: PrismFileError, retryable: Bool) {
        isLoading = false
        let text = error.localizedDescription
        messageLabel.stringValue = text
        messageLabel.toolTip = text
        messageLabel.isHidden = false
        retryButton.isHidden = !retryable
        textView.isEditable = false
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        conflict = false
        notice = nil
        updateBanner()
        refreshControls()
        needsLayout = true
    }

    // MARK: - Dirty state and labels

    private func syncDirty() {
        let next = isSaving || model?.isDirty == true
        guard next != isDirty else { return }
        isDirty = next
        onDirty?()
        updateLabels()
        refreshControls()
    }

    private func updateLabels() {
        let name = (path as NSString).lastPathComponent
        titleLabel.stringValue = isDirty ? "• " + (name.isEmpty ? path : name) : (name.isEmpty ? path : name)
        subtitleLabel.stringValue = project.title + " · " + path
        subtitleLabel.toolTip = (project.remote == nil ? project.path : project.title) + "/" + path
    }

    private func refreshControls() {
        let ready = (model?.loaded ?? false) && !isLoading && setupError == nil
        findTool.isEnabled = ready
        findTool.alphaValue = ready ? 1 : 0.35
        reloadButton.isEnabled = !isSaving && ready
        overwriteButton.isEnabled = !isSaving && ready
        let canSave = ready && isDirty && !conflict && !isSaving
        saveTool.isEnabled = canSave
        saveTool.alphaValue = canSave ? 1 : 0.35
    }

    private func updateBanner() {
        let visible = conflict || notice != nil
        banner.isHidden = !visible
        if conflict {
            bannerLabel.stringValue = L("Файл изменён на диске. Сохранить поверх?", "File changed on disk. Overwrite it?")
            bannerLabel.toolTip = L("Файл изменён агентом или другим редактором после открытия. Загрузите версию с диска или перезапишите её своим текстом.", "The file was changed by an agent or another editor after it opened. Reload the version from disk or overwrite it with your text.")
        } else if let notice {
            bannerLabel.stringValue = notice
            bannerLabel.toolTip = notice
        }
        reloadButton.isHidden = !conflict
        overwriteButton.isHidden = !conflict
        needsLayout = true
    }

    private func updateStatus() {
        guard let model, model.loaded else { return }
        let (line, column) = lineNumbers.index.position(textView.selectedRange().location)
        lineNumbers.currentLine = line
        var parts: [String] = []
        if let statusNote { parts.append(statusNote) }
        parts.append(L("Стр \(line), стлб \(column)", "Ln \(line), Col \(column)"))
        parts.append(model.format.label)
        if isDirty { parts.append(L("Изменён", "Modified")) }
        if conflict { parts.append(L("Конфликт версий", "Version conflict")) }
        let text = parts.joined(separator: " · ")
        if statusLabel.stringValue != text {
            statusLabel.stringValue = text
            statusLabel.toolTip = text
        }
    }

    // MARK: - Text view delegate

    func undoManager(for view: NSTextView) -> UndoManager? { editorUndo }

    func textDidChange(_ notification: Notification) {
        guard !suppressTextChanges, !isApplyingHighlight else { return }
        let text = textView.string
        guard var current = model, current.loaded, !text.utf8.elementsEqual(current.text.utf8) else { return }
        current.edit(text)
        model = current
        if isLoading {
            // Reload consent applied only to the draft visible at confirmation.
            loadTask?.cancel()
            isLoading = false
            textView.isEditable = true
            refreshControls()
        }
        if !isSaving { statusNote = nil }
        if notice != nil {
            notice = nil
            updateBanner()
        }
        syncDirty()
        lineNumbers.refresh()
        updateStatus()
        scheduleHighlight()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !suppressTextChanges, !isApplyingHighlight else { return }
        updateStatus()
    }

    // MARK: - Syntax highlighting

    private func scheduleHighlight(immediate: Bool = false) {
        highlightTask?.cancel()
        highlightGeneration += 1
        let token = highlightGeneration
        let text = textView.string
        let language = self.language
        guard text.utf16.count <= PrismFileLimits.maxHighlightCharacters else { return }
        guard !textView.hasMarkedText() else { return }
        highlightTask = Task { @MainActor [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled else { return }
            }
            let spans = await Task.detached(priority: .utility) {
                PrismSyntaxHighlighter.spans(in: text, language: language)
            }.value
            guard let self, !Task.isCancelled, self.highlightGeneration == token,
                  self.textView.string.utf8.elementsEqual(text.utf8), !self.textView.hasMarkedText() else { return }
            self.applyHighlight(spans)
        }
    }

    private func applyHighlight(_ spans: [PrismSyntaxSpan]) {
        guard let storage = textView.textStorage, !textView.hasMarkedText() else { return }
        let length = storage.length
        guard length == (textView.string as NSString).length else { return }
        let full = NSRange(location: 0, length: length)
        let undo = textView.undoManager
        undo?.disableUndoRegistration()
        isApplyingHighlight = true
        storage.beginEditing()
        if length > 0 {
            storage.setAttributes(baseAttributes, range: full)
            for span in spans where span.range.location >= 0 && NSMaxRange(span.range) <= length {
                storage.addAttributes(highlightAttributes(span.kind), range: span.range)
            }
        }
        storage.endEditing()
        isApplyingHighlight = false
        undo?.enableUndoRegistration()
        textView.typingAttributes = baseAttributes
    }

    private func highlightAttributes(_ kind: PrismSyntaxKind) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .keyword:
            return [.font: NSFont.monospacedSystemFont(ofSize: codeSize, weight: .semibold), .foregroundColor: paint.text]
        case .type:
            return [.font: NSFont.monospacedSystemFont(ofSize: codeSize, weight: .medium),
                    .foregroundColor: paint.text.withAlphaComponent(0.95)]
        case .string:
            return [.font: codeFont, .foregroundColor: paint.text.withAlphaComponent(0.78)]
        case .number:
            return [.font: codeFont, .foregroundColor: paint.text.withAlphaComponent(0.88)]
        case .comment:
            return [.font: codeFont, .foregroundColor: paint.secondary.withAlphaComponent(0.78)]
        }
    }

    // MARK: - Actions

    private func focusFind() {
        guard model?.loaded == true else { return }
        findTool.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        window?.makeFirstResponder(textView)
        textView.performFindPanelAction(findTool)
    }

    @objc private func reloadPressed() {
        reloadFromDisk()
    }

    @objc private func overwritePressed() {
        guard conflict else {return}
        persist(force:true)
    }

    @objc private func retryPressed() {
        guard model?.loaded != true, !isLoading, backend != nil, setupError == nil else { return }
        loadDocument()
    }

    private func reloadFromDisk() {
        guard model?.loaded == true else {
            loadDocument()
            return
        }
        if isDirty {
            guard window != nil else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Загрузить файл с диска?", "Reload file from disk?")
            alert.informativeText = L("Несохранённые изменения в «\(path)» будут потеряны.", "Unsaved changes to “\(path)” will be lost.")
            alert.addButton(withTitle: L("Загрузить", "Reload"))
            alert.addButton(withTitle: L("Отмена", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        loadDocument()
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        if model?.loaded == true {
            return textView.window?.makeFirstResponder(textView) ?? false
        }
        return false
    }

    // MARK: - Setup and layout

    private func configureTextView() {
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true

        textView.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = paint.solid
        textView.textColor = paint.text
        textView.font = codeFont
        textView.insertionPointColor = paint.text
        textView.selectedTextAttributes = [.backgroundColor: paint.accent.withAlphaComponent(0.22)]
        textView.typingAttributes = baseAttributes
        textView.defaultParagraphStyle = baseAttributes[.paragraphStyle] as? NSParagraphStyle
        textView.textContainerInset = NSSize(width: 4, height: 8)
        textView.textContainer?.lineFragmentPadding = 6
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.delegate = self
        textView.setAccessibilityLabel(L("Текст файла: \(path)", "File text: \(path)"))

        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        let ruler = PrismLineNumberView(scrollView: scroll, orientation: .verticalRuler, paint: paint)
        lineNumbers = ruler
        scroll.verticalRulerView = ruler
        scroll.documentView = textView
        ruler.attach(to: scroll, textView: textView)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }
        let framed = superview is DeskToolFrame
        titleLabel.isHidden = framed
        subtitleLabel.isHidden = framed
        headerRule.isHidden = framed
        let headerHeight: CGFloat = framed ? 0 : 42
        if !framed {
            let labelWidth = max(10,width-82)
            titleLabel.frame = CGRect(x:12,y:5,width:labelWidth,height:18)
            subtitleLabel.frame = CGRect(x:12,y:22,width:labelWidth,height:16)
            findTool.frame = CGRect(x:width-64,y:7,width:28,height:28)
            saveTool.frame = CGRect(x:width-34,y:7,width:28,height:28)
            headerRule.frame = CGRect(x:0,y:headerHeight-1,width:width,height:1)
        }

        var y = headerHeight
        let bannerVisible = !banner.isHidden
        let stackedConflict = bannerVisible && conflict && conflictUsesStackedBanner(width: width)
        let wrappedConflict = stackedConflict && bannerTextWidth() > max(10, width - 20)
        let bannerHeight: CGFloat = !bannerVisible ? 0 : (wrappedConflict ? 72 : (stackedConflict ? 56 : 32))
        banner.frame = CGRect(x: 0, y: y, width: width, height: bannerHeight)
        if bannerVisible { layoutBanner(width: width, height: bannerHeight) }
        y += bannerHeight

        let statusHeight: CGFloat = 28
        let editorHeight = max(0, height - y - statusHeight)
        scroll.isHidden = editorHeight <= 0
        scroll.frame = CGRect(x: 0, y: y, width: width, height: editorHeight)
        if editorHeight > 0 {
            let contentWidth = scroll.contentSize.width
            if contentWidth > 0, abs(textView.frame.width - contentWidth) > 0.5 {
                textView.frame.size.width = contentWidth
            }
        }
        messageLabel.frame = CGRect(x: 16, y: y + max(8, (editorHeight - 52) / 2),
                                    width: max(10, width - 32), height: 46)
        retryButton.frame = CGRect(x: max(0, floor((width - 112) / 2)), y: y + max(8, (editorHeight + 18) / 2),
                                   width: 112, height: 28)
        footerRule.frame = CGRect(x: 0, y: height - statusHeight, width: width, height: 1)
        statusLabel.frame = CGRect(x: 14, y: height - statusHeight + 6, width: max(10, width - 28), height: 16)
    }

    private func bannerTextWidth() -> CGFloat {
        let font = bannerLabel.font ?? Prism.font(11.5, .medium)
        return ceil((bannerLabel.stringValue as NSString).size(withAttributes: [.font: font]).width)
    }

    private func conflictUsesStackedBanner(width: CGFloat) -> Bool {
        let oneRowLabel = width - 10 * 2 - 112 * 2 - 6 - 8
        return bannerTextWidth() > max(0, oneRowLabel)
    }

    private func layoutBanner(width: CGFloat, height: CGFloat) {
        let pad: CGFloat = 10
        if conflict {
            let buttonHeight: CGFloat = 28
            if conflictUsesStackedBanner(width: width) {
                let labelWidth = max(10, width - pad * 2)
                let wrap = bannerTextWidth() > labelWidth
                bannerLabel.maximumNumberOfLines = wrap ? 2 : 1
                bannerLabel.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
                bannerLabel.frame = CGRect(x: pad, y: 4, width: labelWidth, height: wrap ? 32 : 16)
                let available = max(60, width - pad * 2)
                let buttonWidth = min(112, max(1, floor((available - 6) / 2)))
                overwriteButton.frame = CGRect(x: width - pad - buttonWidth, y: height - buttonHeight - 4,
                                               width: buttonWidth, height: buttonHeight)
                reloadButton.frame = CGRect(x: width - pad - buttonWidth * 2 - 6, y: height - buttonHeight - 4,
                                            width: buttonWidth, height: buttonHeight)
            } else {
                bannerLabel.maximumNumberOfLines = 1
                bannerLabel.lineBreakMode = .byTruncatingTail
                let buttonWidth: CGFloat = 112
                overwriteButton.frame = CGRect(x: width - pad - buttonWidth, y: (height - buttonHeight) / 2,
                                               width: buttonWidth, height: buttonHeight)
                reloadButton.frame = CGRect(x: width - pad - buttonWidth * 2 - 6, y: (height - buttonHeight) / 2,
                                            width: buttonWidth, height: buttonHeight)
                let labelWidth = max(10, width - pad * 2 - buttonWidth * 2 - 6 - 8)
                bannerLabel.frame = CGRect(x: pad, y: (height - 16) / 2, width: labelWidth, height: 16)
            }
        } else {
            bannerLabel.maximumNumberOfLines = 1
            bannerLabel.lineBreakMode = .byTruncatingTail
            bannerLabel.frame = CGRect(x: pad, y: (height - 16) / 2, width: max(10, width - pad * 2), height: 16)
        }
    }
}

/// Line number gutter drawn as the scroll view's vertical ruler.
@MainActor
final class PrismLineNumberView: NSRulerView {
    private let paint: Paint
    private let numberFont: NSFont
    private(set) var index = PrismLineIndex()
    var currentLine: Int = 1 { didSet { if currentLine != oldValue { needsDisplay = true } } }
    var lineCount: Int { index.count }

    init(scrollView: NSScrollView, orientation: NSRulerView.Orientation, paint: Paint) {
        self.paint = paint
        numberFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        super.init(scrollView: scrollView, orientation: orientation)
        ruleThickness = 36
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        setAccessibilityLabel(L("Номера строк", "Line numbers"))
    }

    required init(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var isFlipped: Bool { true }

    func attach(to scrollView: NSScrollView, textView: NSTextView) {
        clientView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        refresh()
    }

    @objc private func clipBoundsChanged(_ notification: Notification) {
        needsDisplay = true
    }

    func refresh() {
        guard let storage = (clientView as? NSTextView)?.textStorage else { return }
        index.reset(storage.mutableString)
        currentLine = min(max(1, currentLine), lineCount)
        let digits = max(2, String(lineCount).count)
        let digitWidth = ("0" as NSString).size(withAttributes: [.font: numberFont]).width
        let needed = ceil(CGFloat(digits) * digitWidth + 20)
        if abs(ruleThickness - needed) > 0.5 {
            ruleThickness = needed
            scrollView?.tile()
        }
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        paint.solid.setFill()
        bounds.fill()
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return }
        let origin = textView.textContainerOrigin
        let clipBounds = scrollView?.contentView.bounds ?? textView.visibleRect
        let containerRect = clipBounds.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: container)
        if layoutManager.numberOfGlyphs == 0 {
            let y = convert(NSPoint(x: 0, y: origin.y), from: textView).y
            drawNumber(1, y: y, height: 16)
        } else {
            var glyphIndex = glyphRange.location
            let limit = min(NSMaxRange(glyphRange), layoutManager.numberOfGlyphs)
            while glyphIndex < limit {
                var effective = NSRange(location: 0, length: 0)
                let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &effective)
                let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
                if let number = index.numberAtLineStart(charIndex) {
                    let y = convert(NSPoint(x: 0, y: origin.y + lineRect.minY), from: textView).y
                    drawNumber(number, y: y, height: lineRect.height)
                }
                let next = NSMaxRange(effective)
                if next <= glyphIndex { break }
                glyphIndex = next
            }
        }
        PrismChrome.hair.setFill()
        NSRect(x: bounds.width - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
    }

    private func drawNumber(_ number: Int, y: CGFloat, height: CGFloat) {
        let label = "\(number)" as NSString
        let color = number == currentLine ? PrismChrome.secondary : PrismChrome.muted.withAlphaComponent(0.55)
        let attributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: color]
        let size = label.size(withAttributes: attributes)
        label.draw(at: NSPoint(x: bounds.width - size.width - 9, y: y + (height - size.height) / 2),
                   withAttributes: attributes)
    }
}
