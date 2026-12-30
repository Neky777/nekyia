import AppKit

@MainActor
final class TeamModelPicker: Surface {
    let model = NSPopUpButton()
    let effort = NSPopUpButton()
    private(set) var kind: AgentKind?
    private(set) var value = ModelChoice()
    private var catalog = [TeamModel]()
    private var manual = NSMenuItem()
    var onChange: (() -> Void)?
    var enabled = true { didSet { refreshEnabled() } }

    init(width:CGFloat, effortWidth:CGFloat) {
        super.init()
        frame.size = CGSize(width:width,height:32)
        model.frame = CGRect(x:0,y:1,width:width-effortWidth-8,height:30)
        effort.frame = CGRect(x:width-effortWidth,y:1,width:effortWidth,height:30)
        model.setAccessibilityLabel(L("Модель", "Model"))
        effort.setAccessibilityLabel(L("Уровень рассуждения", "Reasoning Level"))
        for button in [model,effort] {
            FlowInk.menu(button)
            if usesPrismSettings { button.font = Prism.font(13,.medium) }
            button.target = self
            button.action = #selector(selectValue(_:))
            button.cell?.lineBreakMode = .byTruncatingTail
            button.autoenablesItems = false
            addSubview(button)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ kind: AgentKind?, _ value: ModelChoice, models: [TeamModel]) {
        self.kind = kind
        self.value = value
        catalog = models
        model.removeAllItems()
        if kind != .agentastic { model.addItem(withTitle:L("Как в CLI", "Same as CLI")) }
        var choices = models
        if let id = value.model, !choices.contains(where:{ $0.id == id }) {
            choices.insert(TeamModel(id:id,levels:kind?.reasoningLevels ?? []),at:0)
        }
        if !choices.isEmpty && kind != .agentastic { model.menu?.addItem(.separator()) }
        for option in choices {
            let item = NSMenuItem(title:option.title,action:nil,keyEquivalent:"")
            item.representedObject = option.id
            item.toolTip = option.id == ModelChoice.particle ?
                L("Particle AI может сохранять код и использовать его для обучения.", "Particle AI may store code and use it for training.") : option.id
            model.menu?.addItem(item)
            if option.id == value.model { model.select(item) }
        }
        model.menu?.addItem(.separator())
        manual = NSMenuItem(title:L("Указать ID модели…", "Enter Model ID…"),action:nil,keyEquivalent:"")
        model.menu?.addItem(manual)
        updateEffort(reset:false)
    }

    private func updateEffort(reset:Bool) {
        let levels = catalog.first(where:{ $0.id == value.model })?.levels ?? kind?.reasoningLevels ?? []
        let allowed = kind == .opencode && value.model == nil ? [] : levels
        if reset, let old = value.effort, !allowed.contains(old) { value.effort = nil }
        effort.removeAllItems()
        effort.addItem(withTitle:allowed.isEmpty ? "—" : L("Как в CLI", "Same as CLI"))
        var choices = allowed
        if let saved = value.effort, !choices.contains(saved) { choices.append(saved) }
        for level in choices {
            let name = level == "xhigh" ? "XHigh" : level.capitalized
            effort.addItem(withTitle:name)
            effort.lastItem?.representedObject = level
            if level == value.effort { effort.selectItem(at:effort.numberOfItems-1) }
        }
        model.toolTip = value.model ?? L("Модель из настроек CLI", "Model from CLI settings")
        effort.toolTip = kind == .opencode && value.model == nil ? L("Сначала выбери модель OpenCode", "Choose an OpenCode model first") :
            allowed.isEmpty ? L("Отдельного уровня рассуждения нет", "No separate reasoning level") : L("Уровень рассуждения", "Reasoning level")
        refreshEnabled()
    }
    private func refreshEnabled() {
        model.isEnabled = enabled && kind != nil
        effort.isEnabled = model.isEnabled && effort.numberOfItems > 1
    }
    @objc private func selectValue(_ sender:NSPopUpButton) {
        if sender === effort {
            value.effort = effort.selectedItem?.representedObject as? String
        } else if model.selectedItem === manual {
            configure(kind,value,models:catalog)
            askForModel()
            return
        } else {
            value.model = model.selectedItem?.representedObject as? String
            updateEffort(reset:true)
        }
        onChange?()
    }
    private func askForModel() {
        guard let window, let kind else { return }
        if usesPrismSettings {
            let help = [.pi,.opencode].contains(kind)
                ? L("Формат провайдер/модель. Уровень выбери отдельно.", "Use provider/model format. Choose the reasoning level separately.")
                : L("Укажи ID модели, доступной в этом CLI.", "Enter a model ID available in this CLI.")
            let panel = FlowPrompt(L("Модель · ", "Model · ") + kind.title,value:value.model ?? "",action:L("Выбрать", "Choose"),
                                   placeholder:L("ID модели", "Model ID"),instruction:help) { id in
                ModelChoice.validID(id) ? nil : L("До 160 символов без пробелов и параметров команды.", "Up to 160 characters with no spaces or command arguments.")
            }
            panel.present(in:window) { [weak self] id in
                guard let self, self.kind == kind else {return}
                self.value.model = id
                self.configure(kind,self.value,models:self.catalog)
                self.updateEffort(reset:true)
                self.onChange?()
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = L("Модель \(kind.title)", "Model: \(kind.title)")
        alert.informativeText = [.pi,.opencode].contains(kind) ?
            L("Введи ID в формате провайдер/модель. Уровень выбери отдельно.", "Enter an ID in provider/model format. Choose the reasoning level separately.") :
            L("Введи ID модели, доступной в этом CLI.", "Enter a model ID available in this CLI.")
        let field = NSTextField(string:value.model ?? "")
        field.frame = CGRect(x:0,y:0,width:325,height:26)
        field.placeholderString = L("ID модели", "Model ID")
        alert.accessoryView = field
        alert.addButton(withTitle:L("Выбрать", "Choose"))
        alert.addButton(withTitle:L("Отмена", "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for:window) { [weak self] result in
            guard let self, result == .alertFirstButtonReturn else { return }
            let id = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            guard ModelChoice.validID(id) else {
                let error = NSAlert()
                error.messageText = L("Проверь ID модели", "Check the model ID")
                error.informativeText = L("Укажи до 160 символов без пробелов и параметров командной строки.", "Enter up to 160 characters with no spaces or command-line arguments.")
                error.beginSheetModal(for:window)
                return
            }
            self.value.model = id
            self.configure(kind,self.value,models:self.catalog)
            self.updateEffort(reset:true)
            self.onChange?()
        }
    }
}

@MainActor
final class TeamWorkerRow: Surface {
    let harness = NSPopUpButton()
    let picker = TeamModelPicker(width:458,effortWidth:140)
    let count = NSPopUpButton()
    let remove: Tool
    let available: Set<AgentKind>
    private let separator = Surface()
    var onChange: (() -> Void)?
    var onRemove: (() -> Void)?
    var onHarness: ((AgentKind) -> [TeamModel])?
    var slot: TeamSlot {
        TeamSlot(kind:picker.kind!,options:picker.value,quantity:count.indexOfSelectedItem+1)
    }
    var enabled = true {
        didSet {
            harness.isEnabled = enabled
            picker.enabled = enabled && available.contains(slot.kind)
            count.isEnabled = enabled
            remove.isEnabled = enabled
        }
    }

    init(_ slot: TeamSlot, models:[TeamModel], available:Set<AgentKind>, paint:Paint) {
        self.available = available
        remove = Tool("minus.circle",L("Удалить строку", "Remove row"),paint.secondary,size:16) {}
        super.init()
        frame.size = CGSize(width:733,height:40)
        separator.frame = CGRect(x:10,y:39,width:713,height:1)
        separator.layer?.backgroundColor = PrismChrome.hair.cgColor
        separator.isHidden = !usesPrismSettings
        harness.frame = CGRect(x:10,y:5,width:158,height:30)
        harness.autoenablesItems = false
        harness.setAccessibilityLabel(L("Агент", "Agent"))
        for kind in AgentKind.allCases where kind.supportsTeam {
            let title = available.contains(kind) ? kind.title : L("\(kind.title) · не найден", "\(kind.title) · not found")
            harness.addItem(withTitle:title)
            if usesPrismSettings {harness.lastItem?.image = glyph(kind.symbol,size:16)}
            harness.lastItem?.representedObject = kind.rawValue
            harness.lastItem?.isEnabled = available.contains(kind)
            if kind == slot.kind { harness.selectItem(at:harness.numberOfItems-1) }
        }
        harness.target = self
        harness.action = #selector(changeHarness)
        picker.frame.origin = CGPoint(x:175,y:4)
        picker.configure(slot.kind,slot.options,models:models)
        picker.onChange = { [weak self] in self?.onChange?() }
        count.setAccessibilityLabel(L("Количество исполнителей", "Number of Workers"))
        count.toolTip = L("Сколько таких исполнителей могут работать одновременно", "How many of these workers can run at once")
        count.frame = CGRect(x:641,y:5,width:59,height:30)
        count.addItems(withTitles:(1...TeamRoster.maximum).map(String.init))
        count.selectItem(at:slot.quantity-1)
        count.target = self
        count.action = #selector(changeCount)
        remove.frame = CGRect(x:702,y:5,width:30,height:30)
        remove.target = self
        remove.action = #selector(removeRow)
        if usesPrismSettings {
            FlowInk.menu(harness)
            FlowInk.menu(count)
            harness.font = Prism.font(13,.medium)
            count.font = Prism.font(13,.medium)
            remove.styleToolbar()
        }
        add(separator,harness,picker,count,remove)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changeCount() { onChange?() }
    @objc private func removeRow() { onRemove?() }
    @objc private func changeHarness() {
        guard let raw = harness.selectedItem?.representedObject as? String,let kind = AgentKind(rawValue:raw) else { return }
        let choice = ModelChoice.newWorker(kind)
        picker.configure(kind,choice,models:onHarness?(kind) ?? [])
        onChange?()
    }
}
