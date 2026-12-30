import AppKit

private final class UsageMetricCard: Surface {
    private let titleLabel: NSTextField
    private let valueLabel: NSTextField
    init(_ title: String, paint: Paint) {
        titleLabel = caption(title,12,.regular,usesPrismSettings ? PrismChrome.secondary : paint.secondary)
        valueLabel = caption("—",17,.semibold,usesPrismSettings ? PrismChrome.text : paint.text)
        super.init()
        titleLabel.frame = CGRect(x:0,y:0,width:124,height:18)
        valueLabel.frame = CGRect(x:0,y:20,width:124,height:24)
        add(titleLabel,valueLabel)
    }
    required init?(coder:NSCoder) { fatalError() }

    func update(_ value: String, _ detail: String) {
        valueLabel.stringValue = value
        valueLabel.setAccessibilityLabel(value)
        valueLabel.toolTip = detail.isEmpty ? value : value + " · " + detail
        valueLabel.setAccessibilityHelp(detail)
        for size:CGFloat in [17,16,15,14,13,12,11] {
            valueLabel.font = .monospacedDigitSystemFont(ofSize:size,weight:.medium)
            if valueLabel.intrinsicContentSize.width <= valueLabel.frame.width {break}
        }
    }
}

final class UsageView: Surface {
    private let paint: Paint
    private var foreground:NSColor { usesPrismSettings ? PrismChrome.text : paint.text }
    private var secondary:NSColor { usesPrismSettings ? PrismChrome.secondary : paint.secondary }
    private let modelPicker = NSPopUpButton()
    private var metric = UsageMetric.tokens
    private var selectedModel: String?
    private let period = NSSegmentedControl(labels:UsagePeriod.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    private let projectPicker = NSPopUpButton()
    private let devicePicker = NSPopUpButton()
    private let agentPicker = NSPopUpButton()
    private let rolePicker = NSPopUpButton()
    private let grouping = NSPopUpButton()
    private let moreFilters = NSPopUpButton(frame:.zero,pullsDown:true)
    private var expandedGroups = Set<UsageKey>()
    private let remoteButton = NSButton(title:"",target:nil,action:nil)
    private let status = caption(L("Собираю счётчики…", "Collecting counters…"),12,.regular,.secondaryLabelColor)
    private let scroll = Scroller()
    private let footer = NSTextField(wrappingLabelWithString:"")
    private var cards = [UsageMetricCard]()

    private let projects: [Project]
    private let reader: UsageReader
    private var snapshot = UsageSnapshot()
    private var loading = true
    private var remoteLoading = false
    private var scan: Task<UsageSnapshot,Never>?
    private var remoteScan: Task<UsageSnapshot,Never>?
    private var selectedProjectID: UUID?
    private var selectedDevice: String?
    private var selectedAgent: AgentKind?
    private var selectedRole: UsageRole?

    init(_ host: Host, size:CGSize) {
        paint = host.paint
        let items = host.workspace.projects
        projects = items
        let dirs = Dictionary(uniqueKeysWithValues:items.filter { $0.remote == nil }.map { ($0.id,host.runtime.reports($0.id)) })
        let jobs = Dictionary(uniqueKeysWithValues:items.filter { $0.remote != nil }.map { ($0.id,host.feeds[$0.id]?.jobs ?? []) })
        reader = UsageReader(env:host.runtime.environment,projects:items,reports:dirs,remote:jobs)
        super.init()
        frame = CGRect(origin:.zero,size:size)
        layer?.backgroundColor = (usesPrismSettings ? PrismChrome.bar : paint.solid).cgColor
        configureControls()
        layoutChrome()
        if isSettingsPreview {
            display(.settingsExample())
            return
        }
        populateSources()
        refresh()
        let reader = self.reader
        let job = Task.detached(priority:.utility) { reader.snapshot().apiEstimates() }
        scan = job
        Task { @MainActor [weak self] in
            let value = await job.value
            guard !job.isCancelled else { return }
            self?.scan = nil
            self?.display(value)
        }
    }
    required init?(coder:NSCoder) { fatalError() }

    private func configureControls() {
        period.selectedSegment = 1
        period.segmentDistribution = .fillEqually
        period.selectedSegmentBezelColor = paint.accent.blended(withFraction:0.5,of:.black)
        period.setAccessibilityLabel(L("Период", "Period"))
        for picker in [projectPicker,devicePicker,agentPicker,rolePicker,modelPicker,grouping] {
            picker.target = self
            picker.action = #selector(filterChanged)
        }
        projectPicker.setAccessibilityLabel(L("Проект", "Project"))
        devicePicker.setAccessibilityLabel(L("Устройство", "Device"))
        agentPicker.setAccessibilityLabel(L("Агент", "Agent"))
        rolePicker.setAccessibilityLabel(L("Роль", "Role"))
        modelPicker.setAccessibilityLabel(L("Модель", "Model"))
        grouping.setAccessibilityLabel(L("Группировка", "Group by"))

        projectPicker.removeAllItems()
        projectPicker.addItem(withTitle:L("Все проекты", "All projects"))
        projectPicker.lastItem?.representedObject = nil
        for project in projects {
            projectPicker.addItem(withTitle:project.title)
            projectPicker.lastItem?.representedObject = project.id.uuidString
        }

        agentPicker.removeAllItems()
        agentPicker.addItem(withTitle:L("Все агенты", "All agents"))
        agentPicker.lastItem?.representedObject = nil
        for kind in AgentKind.allCases where kind != .zsh {
            agentPicker.addItem(withTitle:kind.title)
            agentPicker.lastItem?.representedObject = kind.rawValue
        }

        rolePicker.removeAllItems()
        rolePicker.addItem(withTitle:L("Все роли", "All roles"))
        rolePicker.lastItem?.representedObject = nil
        for role in [UsageRole.orchestrator,.worker,.solo] {
            rolePicker.addItem(withTitle:role.title)
            rolePicker.lastItem?.representedObject = role.rawValue
        }

        grouping.removeAllItems()
        for dimension in [UsageDimension.agent,.model,.project,.device,.role,.team,.roleModel] {
            grouping.addItem(withTitle:dimension.title)
        }
        grouping.selectItem(at:1)

        remoteButton.target = self
        remoteButton.action = #selector(loadRemote)
        remoteButton.bezelStyle = .rounded
        remoteButton.font = Prism.font(12,.medium)
        remoteButton.setAccessibilityLabel(L("Загрузить историю серверов", "Load server history"))
    }

    private func layoutChrome() {
        let heading = caption(L("Статистика", "Usage"),usesPrismSettings ? 17 : 20,.semibold,foreground)
        heading.frame = CGRect(x:0,y:usesPrismSettings ? 5 : 2,width:200,height:30)
        period.target = self
        period.action = #selector(filterChanged)
        period.frame = CGRect(x:217,y:usesPrismSettings ? 1 : 0,width:303,height:30)
        projectPicker.frame = CGRect(x:0,y:42,width:158,height:30)
        modelPicker.frame = CGRect(x:171,y:42,width:186,height:30)
        moreFilters.frame = CGRect(x:368,y:42,width:111,height:30)
        moreFilters.setAccessibilityLabel(L("Фильтры", "Filters"))
        remoteButton.frame = CGRect(x:488,y:42,width:32,height:30)
        remoteButton.isBordered = false
        remoteButton.image = glyph("arrow.clockwise",size:usesPrismSettings ? 16 : 14)
        remoteButton.imagePosition = .imageOnly
        remoteButton.contentTintColor = foreground
        if usesPrismSettings {
            status.textColor = secondary
            SettingsInk.segments(period)
            for picker in [projectPicker,modelPicker,moreFilters,grouping] {
                SettingsInk.menu(picker)
                picker.alignment = .left
            }
            SettingsInk.rule(self,y:82)
        }
        for title in [L("Вход", "Input"),L("Из кеша", "Cached"),L("Выход", "Output"),L("Оценка API", "API estimate")] {
            cards.append(UsageMetricCard(title,paint:paint))
        }
        scroll.frame = CGRect(x:0,y:84,width:bounds.width,height:bounds.height-84)
        add(heading,period,projectPicker,modelPicker,moreFilters,remoteButton,scroll)
        footer.font = Prism.font(usesPrismSettings ? 12 : 11)
        footer.textColor = secondary
        footer.maximumNumberOfLines = 0
        footer.lineBreakMode = .byWordWrapping
        footer.stringValue = L("Оценка в USD по тарифам API на \(APIPriceBook.edition). Подписки и бесплатный доступ не учитываются. Кеш входит во входные токены. Звёздочка означает неполные данные, прочерк — нет данных.",
                              "Estimated in USD using API rates as of \(APIPriceBook.edition). Subscriptions and free access are not included. Cache is included in input tokens. An asterisk marks partial data; a dash means no data.")
    }

    private func updateFilters() {
        let filters = [devicePicker,agentPicker,rolePicker]
        let active = filters.filter { $0.indexOfSelectedItem > 0 }
        let name = active.isEmpty ? L("Фильтры", "Filters") : L("Фильтры \(active.count)", "Filters \(active.count)")
        let menu = NSMenu()
        menu.addItem(withTitle:name,action:nil,keyEquivalent:"")
        for (picker,title) in zip(filters,[L("Устройство", "Device"),L("Агент", "Agent"),L("Роль", "Role")]) {
            let current = picker.indexOfSelectedItem
            let heading = current > 0 ? title + " · " + picker.title : title
            let parent = menu.addItem(withTitle:heading,action:nil,keyEquivalent:"")
            let choices = NSMenu()
            for (i,choice) in picker.itemArray.enumerated() {
                choices.addItem(Item(choice.title,selected:current == i) { [weak self,weak picker] in
                    picker?.selectItem(at:i)
                    self?.filterChanged()
                })
            }
            parent.submenu = choices
        }
        if !active.isEmpty || selectedProjectID != nil || selectedModel != nil {
            menu.addItem(.separator())
            menu.addItem(Item(L("Сбросить фильтры", "Reset filters")) { [weak self] in
                guard let self else {return}
                for p in [self.projectPicker,self.devicePicker,self.modelPicker,self.agentPicker,self.rolePicker] {
                    p.selectItem(at:0)
                }
                self.filterChanged()
            })
        }
        moreFilters.menu = menu
        moreFilters.toolTip = active.isEmpty ? L("Устройство, агент и роль", "Device, agent, and role") : active.map(\.title).joined(separator:" · ")
        projectPicker.toolTip = projectPicker.title
        modelPicker.toolTip = modelPicker.title
    }

    private func populateSources() {
        let ids = Set(snapshot.rows.map { $0.model ?? "—" })
        modelPicker.removeAllItems()
        modelPicker.addItem(withTitle:L("Все модели", "All models"))
        for id in ids.sorted() {
            let item = NSMenuItem(title:id == "—" ? L("Модель не указана", "Model not specified") : id,action:nil,keyEquivalent:"")
            item.representedObject = id
            modelPicker.menu?.addItem(item)
            if selectedModel == id { modelPicker.select(item) }
        }
        if let selectedModel, !ids.contains(selectedModel) { self.selectedModel = nil }
        let local = L("Этот Mac", "This Mac")
        var values = Set(projects.map { $0.remote?.host ?? local })
        values.formUnion(snapshot.rows.map(\.device))
        let devices = values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if let selectedDevice, !devices.contains(selectedDevice) { self.selectedDevice = nil }
        devicePicker.removeAllItems()
        devicePicker.addItem(withTitle:L("Все устройства", "All devices"))
        devicePicker.lastItem?.representedObject = nil
        for device in devices {
            devicePicker.addItem(withTitle:device)
            devicePicker.lastItem?.representedObject = device
        }
        if let selectedDevice,
           let index = devicePicker.itemArray.firstIndex(where: { ($0.representedObject as? String) == selectedDevice }) {
            devicePicker.selectItem(at:index)
        } else {
            devicePicker.selectItem(at:0)
        }
    }

    @objc private func filterChanged() {
        expandedGroups.removeAll()
        selectedModel = modelPicker.selectedItem?.representedObject as? String
        selectedProjectID = (projectPicker.selectedItem?.representedObject as? String).flatMap(UUID.init(uuidString:))
        selectedDevice = devicePicker.selectedItem?.representedObject as? String
        selectedAgent = (agentPicker.selectedItem?.representedObject as? String).flatMap(AgentKind.init(rawValue:))
        selectedRole = (rolePicker.selectedItem?.representedObject as? String).flatMap(UsageRole.init(rawValue:))
        refresh()
    }

    @objc private func loadRemote() {
        guard !isSettingsPreview, !loading, !remoteLoading else { return }
        remoteLoading = true
        refresh()
        let reader = self.reader
        let job = Task.detached(priority:.utility) { reader.includingRemoteHistory().apiEstimates() }
        remoteScan = job
        Task { @MainActor [weak self] in
            let value = await job.value
            guard !job.isCancelled else { return }
            guard let self else { return }
            self.remoteScan = nil
            self.remoteLoading = false
            var next = value
            if !value.unavailableHosts.isEmpty {
                // A failed request must not erase the last report already shown
                // for that host. Keep it while updating every reachable host.
                let failed = Set(value.unavailableHosts)
                let keptRows = self.snapshot.rows.filter { failed.contains($0.device) }
                next.rows.removeAll { failed.contains($0.device) }
                next.rows.append(contentsOf:keptRows)
                let keptLoads = self.snapshot.loads.filter { failed.contains($0.device) }
                next.loads.removeAll { failed.contains($0.device) }
                next.loads.append(contentsOf:keptLoads)
            }
            self.display(next)
        }
    }

    func display(_ value: UsageSnapshot) {
        loading = false
        snapshot = value
        populateSources()
        refresh()
    }

    private var currentFilter: UsageFilter {
        UsageFilter(period:UsagePeriod(rawValue:period.selectedSegment) ?? .week,
                    projectID:selectedProjectID,device:selectedDevice,agent:selectedAgent,role:selectedRole,model:selectedModel)
    }

    private var dimension: UsageDimension {
        switch grouping.indexOfSelectedItem {
        case 0: return .agent
        case 1: return .model
        case 2: return .project
        case 3: return .device
        case 4: return .role
        case 6: return .roleModel
        default: return .team
        }
    }

    private func refresh() {
        let now = Date()
        let calendar = Calendar.current
        let report = UsageReport(snapshot:snapshot,projects:projects,filter:currentFilter,now:now,calendar:calendar)
        updateFilters()
        updateCards(report)
        updateStatus(report)
        updateRemoteButton()
        rebuild(report,now:now,calendar:calendar)
    }

    private func updateRemoteButton() {
        let title:String
        let hint:String
        if isSettingsPreview {
            title = L("Пример данных", "Sample Data")
            hint = L("В тестовом окне показан пример статистики", "This preview shows sample statistics")
        } else if remoteLoading {
            title = L("Запрашиваю историю…", "Requesting history…")
            hint = L("Доступные данные остаются на экране.", "Available data stays on screen.")
        } else if projects.contains(where:{ $0.station != nil || $0.remote != nil }) {
            title = L("Загрузить историю серверов", "Load server history")
            hint = L("Запросить отчёты по SSH и Server AI. При открытии раздела сеть не используется.", "Fetch reports over SSH and Server AI. Opening this section does not use the network.")
        } else {
            title = L("Обновить счётчики", "Refresh counters")
            hint = L("Перечитать доступные локальные счётчики.", "Re-read available local counters.")
        }
        remoteButton.toolTip = title + "\n" + hint
        remoteButton.isEnabled = !isSettingsPreview && !loading && !remoteLoading
        remoteButton.setAccessibilityLabel(title)
    }

    private func updateCards(_ report: UsageReport) {
        guard cards.count == 4 else { return }
        let totals = report.totals
        let fields = totals.coverageFields
        if usesPrismSettings && totals.count == 0 {
            for card in cards {card.update("—","")}
            return
        }
        let loadingEmpty = loading && totals.count == 0
        let emptyDetail = loadingEmpty ? L("собираю…", "collecting…") : L("нет счётчиков", "no counters")
        cards[0].update(fields[0],totals.measured > 0 ? L("включая кеш", "including cache") : emptyDetail)
        if totals.measured == 0 {
            cards[1].update(fields[1],emptyDetail)
        } else if let share = totals.cacheShare {
            cards[1].update(fields[1],L("\(Int((share*100).rounded()))% от входа", "\(Int((share*100).rounded()))% of input"))
        } else {
            cards[1].update(fields[1],L("доля не определена", "share unknown"))
        }
        cards[2].update(fields[2],totals.measured > 0 ? L("измерено \(totals.measured) из \(totals.count)", "measured \(totals.measured) of \(totals.count)") : emptyDetail)
        cards[3].update(fields[3],costDetail(totals,loadingEmpty:loadingEmpty))
    }

    private func costDetail(_ totals: UsageTotals, loadingEmpty: Bool) -> String {
        if loadingEmpty { return L("собираю…", "collecting…") }
        if totals.count == 0 { return L("нет записей", "no records") }
        return L("\(totals.priced) из \(totals.count) записей", "\(totals.priced) of \(totals.count) records")
    }

    private func updateStatus(_ report: UsageReport) {
        var parts = [String]()
        if loading { parts.append(L("Собираю счётчики…", "Collecting counters…")) }
        else if remoteLoading { parts.append(L("Запрашиваю историю серверов…", "Requesting server history…")) }
        let totals = report.totals
        if !loading {
            if totals.count > 0 {
                parts.append(L("Записей: \(totals.count)", "Records: \(totals.count)"))
                parts.append(L("со счётчиками: \(totals.measured)", "with counters: \(totals.measured)"))
                if totals.missingPrices > 0 { parts.append(L("без цены: \(totals.missingPrices)", "without price: \(totals.missingPrices)")) }
            } else if snapshot.rows.isEmpty {
                parts.append(L("Доступных счётчиков нет", "No counters available"))
            } else if report.rows.isEmpty {
                parts.append(L("За выбранные фильтры записей нет", "No records match the selected filters"))
            }
        }
        if selectedModel == nil, report.coverage.sessions > 0 { parts.append(L("сессий: \(report.coverage.sessions)", "sessions: \(report.coverage.sessions)")) }
        if !report.unavailableHosts.isEmpty {
            let hosts = report.unavailableHosts.joined(separator:", ")
            parts.append(L("нет связи: \(hosts)", "unreachable: \(hosts)"))
        }
        if isSettingsPreview {parts.insert(L("Пример данных", "Sample Data"),at:0)}
        let text = parts.joined(separator:" · ")
        status.stringValue = text
        status.setAccessibilityLabel(text)
        status.toolTip = text
    }

    private func rebuild(_ report: UsageReport, now: Date, calendar: Calendar, offset:CGFloat = 0) {
        let document = scroll.document
        document.clear()
        let width = scroll.bounds.width
        var y: CGFloat = 15
        for (i,card) in cards.enumerated() {
            card.frame = CGRect(x:CGFloat(i)*132,y:y,width:124,height:46)
            document.add(card)
        }
        y += 60

        let locale = Locale(identifier: PrismLanguage.isEnglish ? "en_US" : "ru_RU")
        let dayFormatter = DateFormatter()
        dayFormatter.locale = locale
        dayFormatter.calendar = calendar
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.dateFormat = "d MMM, EEE"
        let yearFormatter = DateFormatter()
        yearFormatter.locale = locale
        yearFormatter.calendar = calendar
        yearFormatter.timeZone = calendar.timeZone
        yearFormatter.dateFormat = "d MMM yyyy"
        let resetFormatter = DateFormatter()
        resetFormatter.locale = locale
        resetFormatter.calendar = calendar
        resetFormatter.timeZone = calendar.timeZone
        resetFormatter.dateFormat = "d MMM, HH:mm"

        let inset:CGFloat = usesPrismSettings ? 0 : 12
        let contentWidth = width - 2*inset
        func heading(_ text: String) {
            let label = caption(text,usesPrismSettings ? 13 : 15,.semibold,foreground)
            label.frame = CGRect(x:usesPrismSettings ? 0 : 6,y:y,width:width-12,height:22)
            document.add(label)
            y += 27
        }
        func wrap(_ field:NSTextField) {
            field.maximumNumberOfLines = 0
            field.lineBreakMode = .byWordWrapping
            field.preferredMaxLayoutWidth = field.frame.width
            field.frame.size.height = max(18,ceil(field.intrinsicContentSize.height))
        }
        func emptyLine(_ text: String) {
            let label = caption(text,usesPrismSettings ? 12 : 12.5,.regular,secondary)
            label.frame = CGRect(x:usesPrismSettings ? 0 : 10,y:y,width:width-20,height:19)
            label.toolTip = text
            wrap(label)
            document.add(label)
            y += label.frame.height + 5
        }
        func textCell(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
                      size: CGFloat = usesPrismSettings ? 12 : 12.5, weight: NSFont.Weight = .regular,
                      color: NSColor? = nil) -> NSTextField {
            let label = caption(text,size,weight,color ?? foreground)
            label.frame = CGRect(x:x,y:y,width:width,height:19)
            label.toolTip = text
            return label
        }
        func numberCell(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
                        size: CGFloat = usesPrismSettings ? 12 : 12.5, weight: NSFont.Weight = .regular,
                        color: NSColor? = nil) -> NSTextField {
            let label = textCell(text,x:x,y:y,width:width,size:size,weight:weight,color:color)
            label.alignment = .right
            for pointSize in [size,11.5,11,10.5] where pointSize <= size {
                label.font = .monospacedDigitSystemFont(ofSize:pointSize,weight:weight)
                if label.intrinsicContentSize.width <= width { break }
            }
            return label
        }
        func dayTitle(_ date: Date) -> String {
            if calendar.isDate(date,inSameDayAs:now) { return L("Сегодня", "Today") }
            if let yesterday = calendar.date(byAdding:.day,value:-1,to:calendar.startOfDay(for:now)),
               calendar.isDate(date,inSameDayAs:yesterday) { return L("Вчера", "Yesterday") }
            return calendar.component(.year,from:date) == calendar.component(.year,from:now)
                ? dayFormatter.string(from:date) : yearFormatter.string(from:date)
        }

        if usesPrismSettings && report.rows.isEmpty && report.quotas.isEmpty &&
            report.activities.isEmpty && report.loads.isEmpty && report.coverage.sessions == 0 {
            let label = caption(loading ? L("Собираю статистику…", "Collecting statistics…") : snapshot.rows.isEmpty ?
                L("Данных об использовании пока нет", "No usage data yet") : L("Нет записей за выбранный период с этими фильтрами", "No records for the selected period and filters"),
                13,.medium,secondary)
            label.alignment = .center
            label.frame = CGRect(x:0,y:170,width:width,height:22)
            let rates = rateMenu(report)
            rates.frame = CGRect(x:width-151,y:y,width:151,height:30)
            status.frame = CGRect(x:0,y:y+7,width:width-160,height:19)
            wrap(status)
            status.frame.size.height = min(status.frame.height,label.frame.minY-status.frame.minY-8)
            document.add(label,rates,status)
            document.frame = CGRect(origin:.zero,size:scroll.bounds.size)
            scroll.contentView.scroll(to:.zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            return
        }
        let chart = UsageChart(UsageTrend(rows:report.rows,period:report.filter.period,now:now,calendar:calendar),
                               metric:metric,paint:paint,calendar:calendar)
        chart.frame = CGRect(x:0,y:y,width:width,height:166)
        chart.onMetric = { [weak self] in self?.metric = $0 }
        document.add(chart)
        y += 178

        let currentDimension = dimension
        let groups = report.grouped(by:currentDimension).sorted { left,right in
            let lhs = left.value.tokens, rhs = right.value.tokens
            if lhs != rhs { return lhs > rhs }
            let a = groupLabel(left.key,currentDimension), b = groupLabel(right.key,currentDimension)
            if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
            return (left.key.identity?.uuidString ?? "") < (right.key.identity?.uuidString ?? "")
        }
        let rates = rateMenu(report)
        grouping.frame = CGRect(x:0,y:y,width:170,height:30)
        rates.frame = CGRect(x:width-151,y:y,width:151,height:30)
        document.add(grouping,rates)
        y += 32
        if groups.isEmpty {
            emptyLine(loading ? L("Собираю счётчики…", "Collecting counters…") : L("Нет записей для разбивки.", "No records to break down."))
        } else {
            document.add(numberCell(L("Доля", "Share"),x:202,y:y,width:60,size:12,color:secondary))
            document.add(numberCell(L("Токены", "Tokens"),x:264,y:y,width:126,size:12,color:secondary))
            document.add(numberCell(L("Оценка API", "API estimate"),x:394,y:y,width:119,size:12,color:secondary))
            y += 19
            for (key,totals) in groups {
                let open = expandedGroups.contains(key)
                let title = groupLabel(key,currentDimension)
                let row = Surface()
                row.frame = CGRect(x:0,y:y,width:width,height:open ? 91 : 34)
                let share = totals.share(of:report.totals)
                let percent = share.map { $0 > 0 && $0 < 0.001 ? "<0.1%" : percentText($0*100) } ?? "—"
                let fields = totals.coverageFields
                let tokens = totals.measured == 0 ? "—" : UsageMetric.tokens.detail(totals)
                let rowEnd = y + 91
                let button = UsageDisclosure(title,open:open,paint:paint) { [weak self] in
                    guard let self else {return}
                    if open {self.expandedGroups.remove(key)} else {self.expandedGroups.insert(key)}
                    let origin = self.scroll.contentView.bounds.minY
                    let target = open ? origin : max(origin,rowEnd-self.scroll.contentView.bounds.height)
                    self.rebuild(report,now:now,calendar:calendar,offset:target)
                }
                button.frame = CGRect(x:0,y:1,width:201,height:32)
                var help = title
                if currentDimension == .model {
                    let rate = APIPriceBook.rates[key.label]?.description
                    help += "\n" + (rate.map { L("USD за 1 млн токенов, вход / кеш / выход\n\($0)", "USD per 1M tokens, input / cache / output\n\($0)") } ?? L("Тариф не подтверждён", "Rate not confirmed"))
                    if key.label == "minimax-m3.1-flash-free" {help += "\n" + L("Бесплатный доступ. Указан тариф MiniMax API для сравнения.", "Free access. The MiniMax API rate is shown for comparison.")}
                    if totals.priced < totals.count {help += "\n" + L("Часть записей без цены.", "Some records have no price.")}
                }
                button.toolTip = help
                let price = numberCell(fields[3],x:394,y:9,width:119)
                price.toolTip = fields[3] + "\n" + help
                row.add(button,numberCell(percent,x:202,y:9,width:60,color:secondary),
                        numberCell(tokens,x:264,y:9,width:126),price)
                if open {
                    for (i,title) in [L("Записи", "Records"),L("Вход", "Input"),L("Из кеша", "Cached"),L("Выход", "Output")].enumerated() {
                        let x = CGFloat(i)*128
                        row.add(numberCell(title,x:x,y:38,width:124,size:12,color:secondary),
                                numberCell(i == 0 ? totals.count.formatted() : fields[i-1],x:x,y:56,width:124,size:12))
                    }
                }
                SettingsInk.rule(row,y:row.bounds.height-1,width:width)
                document.add(row)
                y += row.bounds.height
            }
            y += 17
        }

        if !report.quotas.isEmpty {
            heading(L("Квоты", "Quotas"))
            for (index,quota) in report.quotas.enumerated() {
                let row = Surface(usesPrismSettings ? 0 : 8)
                row.frame = CGRect(x:0,y:y,width:width,height:28)
                if !usesPrismSettings && index % 2 == 0 { row.layer?.backgroundColor = foreground.withAlphaComponent(0.035).cgColor }
                let limit = quota.limit == "codex" ? "Codex" : quota.limit
                let windowName: String
                switch quota.period {
                case "primary": windowName = L("Основное окно", "Primary window")
                case "secondary": windowName = L("Дополнительное окно", "Secondary window")
                default: windowName = quota.period
                }
                var parts = ["\(limit) · \(windowName)",
                             L("осталось \(percentText(quota.remainingPercent))", "remaining \(percentText(quota.remainingPercent))"),
                             L("использовано \(percentText(quota.usedPercent))", "used \(percentText(quota.usedPercent))")]
                if let minutes = quota.windowMinutes { parts.append(L("окно \(windowText(minutes))", "window \(windowText(minutes))")) }
                if let resets = quota.resets { parts.append(L("сброс \(resetFormatter.string(from:resets))", "resets \(resetFormatter.string(from:resets))")) }
                let text = parts.joined(separator:" · ")
                let label = textCell(text,x:inset,y:5,width:contentWidth,size:12,weight:.medium)
                wrap(label)
                row.frame.size.height = label.frame.maxY+6
                row.add(label)
                if usesPrismSettings {SettingsInk.rule(row,y:row.frame.height-1,width:width)}
                document.add(row)
                y += row.frame.height+2
            }
            y += 4
        }

        if !usesPrismSettings || !report.activities.isEmpty {heading(L("Активность по дням", "Daily Activity"))}
        if report.activities.isEmpty {
            if !usesPrismSettings {emptyLine(loading ? L("Собираю счётчики…", "Collecting counters…") : L("За выбранный период нет дней со счётчиками.", "No days with counters in the selected period."))}
        } else {
            let shown = Array(report.activities.suffix(30))
            if report.activities.count > shown.count {
                emptyLine(L("Показаны последние 30 дней с активностью из \(report.activities.count). Дни без счётчиков не показаны.",
                            "Showing the last 30 active days out of \(report.activities.count). Days without counters are hidden."))
            } else {
                emptyLine(L("Дни без счётчиков не показаны.", "Days without counters are hidden."))
            }
            let columnWidth:CGFloat = 102
            document.add(textCell(L("День", "Day"),x:3,y:y,width:102,size:12,color:secondary))
            for (i,label) in [L("Вход", "Input"),L("Из кеша", "Cached"),L("Выход", "Output"),L("Цена API", "API Cost")].enumerated() {
                document.add(numberCell(label,x:106+CGFloat(i)*columnWidth,y:y,width:columnWidth,
                                        size:12,color:secondary))
            }
            y += 23
            for activity in shown.reversed() {
                let label = textCell(dayTitle(activity.date),x:3,y:y,width:102,size:12)
                document.add(label)
                for (i,field) in activity.totals.coverageFields.enumerated() {
                    let cell = numberCell(field,x:106+CGFloat(i)*columnWidth,y:y,width:columnWidth,size:12)
                    document.add(cell)
                }
                y += 27
            }
            y += 12
        }

        if !report.loads.isEmpty {
            heading(L("Нагрузка агентов", "Agent Load"))
            for (index,load) in report.loads.enumerated() {
                let row = Surface(usesPrismSettings ? 0 : 8)
                row.frame = CGRect(x:0,y:y,width:width,height:44)
                if !usesPrismSettings {
                    row.layer?.backgroundColor = foreground.withAlphaComponent(index % 2 == 0 ? 0.035 : 0.018).cgColor
                }
                let title = load.projectTitle.contains(load.device)
                    ? load.projectTitle : "\(load.projectTitle)  ·  \(load.device)"
                row.add(textCell(title,x:inset,y:5,width:contentWidth,size:13,weight:.medium))
                var line: String
                if let free = load.free, let capacity = load.capacity {
                    line = L("Работают \(load.running) · простаивают \(load.idle) · свободно \(free) из \(capacity)",
                             "Running \(load.running) · idle \(load.idle) · \(free) of \(capacity) free")
                } else {
                    line = L("Работают \(load.running) · простаивают \(load.idle) · свободных мест: нет данных",
                             "Running \(load.running) · idle \(load.idle) · free slots: no data")
                }
                let activeAgents = load.agents.filter { $0.running > 0 || $0.idle > 0 }
                if !activeAgents.isEmpty {
                    let detail = activeAgents.map { L("\($0.agent.title): \($0.running) работает, \($0.idle) простаивает", "\($0.agent.title): \($0.running) running, \($0.idle) idle") }
                    line += "  ·  " + detail.joined(separator:"; ")
                }
                let detailLabel = textCell(line,x:inset,y:23,width:contentWidth,size:12,weight:.medium,color:secondary)
                detailLabel.toolTip = line + (load.capacity == nil
                    ? L(" · Свободные места неизвестны: сервер не сообщил общий лимит.", " · Free slots unknown: the server did not report a total limit.")
                    : L(" · Простаивают — открытые исполнители без активного задания; они занимают место.", " · Idle means open workers without an active task; they still occupy a slot."))
                wrap(detailLabel)
                row.frame.size.height = detailLabel.frame.maxY+6
                row.add(detailLabel)
                row.toolTip = detailLabel.toolTip
                if usesPrismSettings {SettingsInk.rule(row,y:row.frame.height-1,width:width)}
                document.add(row)
                y += row.frame.height+2
            }
            if report.loads.contains(where: { $0.capacity == nil }) {
                emptyLine(L("Для части проектов лимит мест неизвестен.", "The slot limit is unknown for some projects."))
            }
            y += 2
        }

        heading(L("Покрытие", "Coverage"))
        let coverage = report.coverage
        var lines = [String]()
        if coverage.records == 0 {
            lines.append(L("За выбранные фильтры записей нет", "No records match the selected filters"))
        } else {
            lines.append(L("Записей: \(coverage.records) · со счётчиками: \(coverage.measured) · без счётчиков: \(coverage.unmeasured)",
                           "Records: \(coverage.records) · with counters: \(coverage.measured) · without counters: \(coverage.unmeasured)"))
        }
        switch coverage.costState {
        case .none:
            lines.append(L("Стоимость: нет записей", "Cost: no records"))
        case .unknown:
            lines.append(L("Стоимость: неизвестна — 0 из \(coverage.records) записей с ценой",
                           "Cost: unknown — no prices for \(coverage.records) \(coverage.records == 1 ? "record" : "records")"))
        case .partial:
            lines.append(L("Стоимость: известна частично — \(coverage.priced) из \(coverage.records), неизвестна для \(coverage.missingPrices)",
                           "Cost: partially known — \(coverage.priced) of \(coverage.records), unknown for \(coverage.missingPrices)"))
        case .complete:
            lines.append(L("Стоимость: известна для всех \(coverage.records) записей",
                           "Cost: known for all \(coverage.records) \(coverage.records == 1 ? "record" : "records")"))
        }
        if selectedModel == nil && coverage.sessions > 0 {
            lines.append(L("Сессии: со счётчиками \(coverage.sessionMeasured) · без счётчиков \(coverage.sessionMissing) · удалённые \(coverage.sessionRemote) · без считывателя \(coverage.sessionUnsupported)",
                           "Sessions: with counters \(coverage.sessionMeasured) · without counters \(coverage.sessionMissing) · remote \(coverage.sessionRemote) · no reader \(coverage.sessionUnsupported)"))
        } else if selectedModel == nil {
            lines.append(L("Сессии: данных о сессиях нет", "Sessions: no session data"))
        }
        if !report.unavailableHosts.isEmpty {
            let hosts = report.unavailableHosts.joined(separator:", ")
            lines.append(L("Нет связи: \(hosts)", "Unreachable: \(hosts)"))
        }
        for line in lines {
            let label = textCell(line,x:inset,y:y,width:contentWidth,size:12,weight:.regular,color:secondary)
            wrap(label)
            document.add(label)
            y += label.frame.height+3
        }

        y += 15
        SettingsInk.rule(document,y:y,width:width)
        status.frame = CGRect(x:0,y:y+15,width:width,height:19)
        wrap(status)
        footer.frame = CGRect(x:0,y:status.frame.maxY+6,width:width,height:65)
        wrap(footer)
        document.add(status,footer)
        document.frame = CGRect(x:0,y:0,width:width,height:max(footer.frame.maxY+10,scroll.bounds.height))
        let top = max(0,min(offset,document.frame.height-scroll.bounds.height))
        scroll.contentView.scroll(to:CGPoint(x:0,y:top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func rateMenu(_ report: UsageReport) -> NSPopUpButton {
        let picker = NSPopUpButton(frame:.zero,pullsDown:true)
        picker.addItem(withTitle:L("Тарифы API", "API Rates"))
        SettingsInk.menu(picker)
        picker.setAccessibilityLabel(L("Тарифы API и источники", "API rates and sources"))
        guard let menu = picker.menu else { return picker }
        menu.autoenablesItems = false
        func entry(_ title:String, _ url:String? = nil) {
            let item = NSMenuItem(title:title,action:url == nil ? nil : #selector(openRate(_:)),keyEquivalent:"")
            item.isEnabled = url != nil
            item.target = self
            item.representedObject = url
            menu.addItem(item)
        }
        entry(L("USD за 1 млн токенов  ·  вход / чтение кеша / выход", "USD per 1M tokens  ·  input / cache read / output"))
        for id in Set(report.rows.compactMap(\.model)).sorted() where id != "—" {
            entry(id + "    " + (APIPriceBook.rates[id]?.description ?? L("тариф не подтверждён", "rate not confirmed")),APIPriceBook.source(id))
        }
        menu.addItem(.separator())
        entry("OpenAI ↗",APIPriceBook.openAI)
        entry("Anthropic ↗",APIPriceBook.anthropic)
        entry("DeepSeek ↗",APIPriceBook.deepSeek)
        entry("MiniMax ↗",APIPriceBook.miniMax)
        return picker
    }

    @objc private func openRate(_ item:NSMenuItem) {
        guard let link = item.representedObject as? String, let url = URL(string:link) else { return }
        NSWorkspace.shared.open(url)
    }

    private func groupLabel(_ key: UsageKey, _ dimension: UsageDimension) -> String {
        switch dimension {
        case .agent: return AgentKind(rawValue:key.label)?.title ?? key.label
        case .role: return UsageRole(rawValue:key.label)?.title ?? key.label
        case .roleModel: return [key.role?.title,key.label].compactMap { $0 }.joined(separator:" · ")
        case .team: return key.label == "solo" ? L("Без команды", "No team") : key.label
        case .model: return key.label == "—" ? L("Модель не указана", "Model not specified") : key.label
        case .project,.device: return key.label
        }
    }

    private func percentText(_ value: Double) -> String {
        let rounded = value.rounded()
        if abs(value-rounded) < 0.05 { return "\(Int(rounded))%" }
        return String(format:"%.1f%%",value)
    }

    private func windowText(_ minutes: Int) -> String {
        if minutes % 60 == 0 { return L("\(minutes/60) ч", "\(minutes/60) h") }
        if minutes > 60 { return L("\(minutes/60) ч \(minutes%60) мин", "\(minutes/60) h \(minutes%60) min") }
        return L("\(minutes) мин", "\(minutes) min")
    }

    func cancel() {
        scan?.cancel()
        remoteScan?.cancel()
    }
    deinit {
        scan?.cancel()
        remoteScan?.cancel()
    }
}

extension Host {
    func usagePanel() {
        guard window.attachedSheet == nil else { return }
        if let settingsPanel { settingsPanel.select(.statistics) }
        else { settingsPanel = SettingsPanel(host:self, section:.statistics) }
        settingsPanel?.present()
    }
}


// Keep tooltips and numeric columns accessible while the name opens the full breakdown.
private final class UsageDisclosure:NSButton {
    private let toggle:() -> Void
    init(_ label:String,open:Bool,paint:Paint,toggle:@escaping () -> Void) {
        self.toggle = toggle
        super.init(frame:.zero)
        isBordered = false
        title = usesPrismSettings ? label : " " + label
        image = glyph(open ? "chevron.down" : "chevron.right",size:usesPrismSettings ? 16 : 10)
        imagePosition = .imageLeading
        contentTintColor = usesPrismSettings ? PrismChrome.primary : paint.text
        alignment = .left
        font = Prism.font(usesPrismSettings ? 13 : 12.5,.medium)
        cell?.lineBreakMode = usesPrismSettings ? .byTruncatingMiddle : .byTruncatingTail
        setAccessibilityLabel(label)
        setAccessibilityHelp(open ? L("Свернуть подробности", "Collapse details") : L("Показать записи, вход, кеш и выход", "Show records, input, cache, and output"))
        target = self
        action = #selector(activate)
    }
    @objc private func activate() {toggle()}
    required init?(coder:NSCoder) {fatalError()}
}
