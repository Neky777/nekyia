import AppKit
import LabTerm

extension Host {
    // Runs only in the separately signed settings preview against a temporary home.
    func checkSettings() {
        guard testing, isSettingsPreview, CommandLine.arguments.count == 3 else {return}
        Task { @MainActor in
            var code:Int32 = 0
            do {try await verifySettings();print("Settings OK")}
            catch {fputs("Settings failed \(error)\n",stderr); code=1}
            shutdown()
            try? await Task.sleep(for:.milliseconds(250))
            try? FileManager.default.removeItem(at:exampleRoot)
            exit(code)
        }
    }
    private func verifySettings() async throws {
        func expect(_ condition:Bool,_ message:String) throws {
            if !condition {throw ProjectCreation.Issue(message)}
        }
        func wait() async throws {try await Task.sleep(for:.milliseconds(140))}
        func send(_ item:NSControl) throws {
            try expect(item.sendAction(item.action,to:item.target),"action \(item)")
        }
        try await wait()
        preferences()
        guard let pane=settingsPanel,let content=pane.contentView else {throw ProjectCreation.Issue("no panel")}
        let initialFrame = pane.frame
        func checkRows(_ page:NSView?) throws {
            guard let page else { throw ProjectCreation.Issue("missing settings page") }
            let rows = page.subviews.filter { !$0.isHidden }
            for (index,row) in rows.enumerated() {
                try expect(page.bounds.contains(row.frame),"overflow in \(pane.section): \(row.frame)")
                for other in rows.prefix(index) {
                    try expect(row.frame.intersection(other.frame).isEmpty,
                               "overlap in \(pane.section): \(row.frame), \(other.frame)")
                }
            }
        }
        func select(_ section:SettingsSection) async throws {
            let navigation=content.subviews.flatMap { $0.subviews }.compactMap {$0 as? NSButton}
            guard let link=navigation.first(where:{$0.accessibilityLabel()==section.title}),
                  let rail = link.superview else {
                throw ProjectCreation.Issue(section.title)
            }
            try expect(rail.bounds.contains(link.frame) && !rail.subviews.contains(where:{
                $0 !== link && !$0.isHidden && !$0.frame.intersection(link.frame).isEmpty
            }),"sidebar fit " + section.title)
            let center=link.convert(CGPoint(x:link.bounds.midX,y:link.bounds.midY),to:content)
            try expect(content.hitTest(content.convert(center,to:content.superview)) === link,"sidebar hit")
            link.performClick(nil)
            try await wait()
            try expect(pane.section==section,"select "+section.title)
            try expect(pane.frame == initialFrame,"window moved or resized " + section.title)
            guard let page = content.subviews.first(where:{ $0 is Surface && $0 !== rail && !$0.isHidden }) else {
                throw ProjectCreation.Issue("missing page " + section.title)
            }
            try expect(content.bounds.contains(page.frame),"page fit " + section.title)
            try checkRows(page)
        }
        func find<T:NSControl>(_ root:NSView,_ label:String,_ kind:T.Type) -> T? {
            if root.isHidden { return nil }
            if let match = root as? T, match.accessibilityLabel() == label {return match}
            for child in root.subviews {
                if let match = find(child,label,kind) {return match}
            }
            return nil
        }
        func swatch(_ mode:ArtworkBackground) throws -> SkyChoice {
            func choices(_ view:NSView) -> [SkyChoice] {
                if let sky = view as? SkyChoice {return [sky]}
                return view.subviews.flatMap(choices)
            }
            let skies = choices(content)
            guard let choice=skies.first(where:{$0.mode==mode}) else {throw ProjectCreation.Issue("no swatch")}
            return choice
        }
        for section in SettingsSection.allCases {
            try await select(section)
            if section == .general {
                for (code,key,destination) in [(UInt16(125),"\u{F701}",SettingsSection.appearance),
                                               (UInt16(126),"\u{F700}",.general)] {
                    guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[.function,.numericPad],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:pane.windowNumber,context:nil,
                        characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)
                    else { throw ProjectCreation.Issue("sidebar arrow") }
                    pane.sendEvent(event)
                    try expect(pane.section == destination &&
                               (pane.firstResponder as? NSButton)?.accessibilityLabel() == destination.title,"sidebar focus")
                }
                try expect(pane.usage == nil,"lazy statistics")
                let originalOptions = options
                options.isolatedWorkers = true
                options.newLocalTab = true
                options.scrollback = 50000
                var expectedOptions = options
                expectedOptions.completionSound.toggle()
                pane.sound.state = expectedOptions.completionSound ? .on : .off
                try send(pane.sound)
                try expect(options == expectedOptions, "editing General preserves unopened pages")
                options = originalOptions
                pane.refreshOptions()
                let expected = PrismLanguage.isEnglish ? "Language" : "Язык интерфейса"
                try expect(pane.language.accessibilityLabel() == expected, "language control")
                let saved = UserDefaults.standard.string(forKey:PrismLanguage.key)
                let original = pane.language.selectedSegment
                pane.language.selectedSegment = PrismLanguage.isEnglish ? 1 : 2
                try send(pane.language)
                try expect(pane.frame == initialFrame && saved == UserDefaults.standard.string(forKey:PrismLanguage.key),
                           "isolated language change")
                pane.language.selectedSegment = original
                try send(pane.language)
                print("Settings language",PrismLanguage.current.rawValue)
            }
            if section == .agents {
                let server = ServerDestination(host:"fixture.invalid",name:"Server AI",paired:false)
                let savedChoice = pane.firstAgent.indexOfSelectedItem
                let previous = pane.firstAgent.itemArray.map(\.isEnabled)
                pane.previewAgentDevice(server)
                try expect(!pane.firstAgent.isEnabled,"no local choices during remote discovery")
                pane.previewAgentDevice(server,installed:[.agentastic,.zsh])
                pane.refreshOptions()
                try expect(pane.firstAgent.isEnabled && pane.firstAgent.indexOfSelectedItem == savedChoice,
                           "remote inspection changed the saved choice")
                for (index,kind) in AgentKind.allCases.enumerated() {
                    try expect(pane.firstAgent.item(at:index+1)?.isEnabled == (kind == .zsh || kind == .agentastic),
                               "remote first agent \(kind)")
                }
                pane.previewAgentDevice(nil)
                try expect(previous == pane.firstAgent.itemArray.map(\.isEnabled),"restore Mac first agent choices")
                // A successful vendor command alone cannot establish that the CLI is on PATH.
                for initial:Bool? in [false, nil, true] {
                    let available = initial == true
                    let panel = AgentInstallerPanel(title:"Agentastic · Server AI",hint:"Preview")
                    var checks = 0
                    var result:NSApplication.ModalResponse?
                    panel.verifyInstallation = {
                        checks += 1
                        if checks == 1 && initial == nil { throw SSHIssue() }
                        return available || checks > 1
                    }
                    pane.beginSheet(panel) { result = $0 }
                    panel.run(Launch(executable:"/usr/bin/true",arguments:[]),runtime:runtime)
                    let expected = initial == nil ? L("Не удалось проверить установку.", "Couldn't verify installation.") :
                        (available ? L("CLI найден.","Installed.") : L("CLI не найден.","CLI not found."))
                    let status = panel.contentView?.subviews.compactMap { $0 as? NSTextField }.first {
                        $0.accessibilityIdentifier() == "agent-setup-status"
                    }
                    for _ in 0..<25 {
                        if status?.stringValue.hasPrefix(expected) == true {break}
                        try await wait()
                    }
                    try expect(status?.stringValue.hasPrefix(expected) == true,"verify CLI after installer")
                    try expect(!panel.followUp.isHidden && checks == 1, "offer next step once")
                    if !available {
                        try expect(panel.followUp.title == L("Проверить ещё", "Check Again"),"agent discovery retry")
                        try send(panel.followUp)
                        try expect(panel.followUp.isHidden, "hide the retry button while checking")
                        for _ in 0..<25 {
                            if !panel.followUp.isHidden { break }
                            try await wait()
                        }
                        try expect(checks == 2 && !panel.followUp.isHidden, "recheck without reinstalling")
                    }
                    try expect(panel.followUp.title == L("Настроить", "Set Up") && result == nil,
                               "installation cannot sign in automatically")
                    if available { try send(panel.followUp) }
                    else { panel.cancelOperation(nil) }
                    for _ in 0..<25 {
                        if result != nil && pane.attachedSheet == nil { break }
                        try await wait()
                    }
                    try expect(result == (available ? .OK : .cancel) && pane.attachedSheet == nil,
                               "start setup only after an explicit click")
                }
                let failed = AgentInstallerPanel(title:"Agentastic · Server AI",hint:"Preview")
                var verifiedAfterFailure = false
                failed.verifyInstallation = { verifiedAfterFailure = true; return true }
                pane.beginSheet(failed,completionHandler:nil)
                failed.run(Launch(executable:"/usr/bin/false",arguments:[]),runtime:runtime)
                let failedStatus = failed.contentView?.subviews.compactMap { $0 as? NSTextField }.first {
                    $0.accessibilityIdentifier() == "agent-setup-status"
                }
                let failure = L("Команда завершилась с ошибкой.", "Command failed.")
                for _ in 0..<25 {
                    if failedStatus?.stringValue.hasPrefix(failure) == true { break }
                    try await wait()
                }
                try expect(failedStatus?.stringValue.hasPrefix(failure) == true && !verifiedAfterFailure && failed.followUp.isHidden,
                           "failed installer cannot report a successful install or start setup")
                failed.cancelOperation(nil)
                for _ in 0..<25 {
                    if pane.attachedSheet == nil { break }
                    try await wait()
                }
                try expect(pane.attachedSheet == nil, "failed installer closes")
            }
            if section == .servers {
                let demo = SavedServer(host:"dev@100.64.0.7",name:"Studio")
                servers[demo.host] = demo
                pane.refresh()
                try expect(serversMenu().items.contains(where:{$0.title=="Studio…"}),"saved server shortcut")
                addServer(from:pane)
                try await wait()
                guard let sheet = pane.attachedSheet as? ServerSheet, let form = sheet.contentView else {
                    throw ProjectCreation.Issue("missing server picker")
                }
                func click(_ text:String) throws {
                    func match(_ view:NSView) -> NSButton? {
                        if let b = view as? ServerButton, b.title.hasPrefix(text) { return b }
                        for v in view.subviews { if let b = match(v) { return b } }
                        return nil
                    }
                    guard let button = match(form), button.isEnabled else { throw ProjectCreation.Issue(text) }
                    try send(button)
                }
                try capture("servers-discover",from:form)
                try click(L("Ввести адрес SSH","Enter SSH Address"))
                try expect(find(form,L("Адрес SSH","SSH address"),NSTextField.self) != nil,"manual SSH")
                try click(L("Назад","Back"))
                try click("  studio-linux")
                try capture("servers-login",from:form)
                try click(L("Подключить","Connect"))
                try capture("servers-folders",from:form)
                try click("  Projects")
                try expect(find(form,L("Папка Linux","Linux folder"),NSTextField.self)?.stringValue == "/home/demo/Projects","folder descent")
                sheet.cancelOperation(nil)
                try await wait()
                try expect(pane.attachedSheet == nil && servers.saved == [demo],"dismiss server picker")
            }
            if section == .remote {
                guard let page = find(content,L("Все проекты","All projects"),NSTextField.self)?.superview,
                      let share = mobile else { throw ProjectCreation.Issue("missing Remote page") }
                let boxes = page.subviews.compactMap { $0 as? NSButton }.filter { $0.accessibilityRole() == .checkBox }
                try expect(section.title == "Remote" && !share.active &&
                           !page.subviews.contains { $0 is NSPopUpButton },"Remote starts off for all projects")
                try expect(boxes.count == 2 && boxes.allSatisfy { $0.state == .off },"Remote defaults")
                for box in boxes {
                    box.performClick(nil)
                    pane.refresh()
                    try expect(box.state == .on && boxes.filter { $0.state == .on }.count == 1 && !share.active,
                               "independent Remote permissions")
                    box.performClick(nil)
                }
            }
            try capture("settings-\(section)",from:content)
        }
        guard let usage = pane.usage else {throw ProjectCreation.Issue("no statistics")}
        guard let table = usage.subviews.compactMap({$0 as? Scroller}).first,
              let row = find(usage,"gpt-6.3-astra",NSButton.self) else {throw ProjectCreation.Issue("model disclosure")}
        let collapsedHeight = table.document.bounds.height
        row.performClick(nil)
        try await wait()
        try expect(table.document.bounds.height > collapsedHeight,"expanded usage")
        table.contentView.scroll(to:CGPoint(x:0,y:224))
        try capture("expanded-statistics",from:content)
        table.contentView.scroll(to:CGPoint(x:0,y:table.document.bounds.height-table.contentView.bounds.height))
        try capture("bottom-statistics",from:content)
        guard let filters = find(usage,L("Фильтры","Filters"),NSPopUpButton.self),
              let menu = filters.menu, let agents = menu.items.first(where:{$0.title==L("Агент","Agent")})?.submenu,
              agents.items.count > 1 else {throw ProjectCreation.Issue("secondary filter")}
        agents.performActionForItem(at:1)
        try await wait()
        try expect(filters.menu?.items.last?.title==L("Сбросить фильтры","Reset filters"),"agent selection")
        try capture("agent-filter",from:content)
        if let reset = filters.menu {reset.performActionForItem(at:reset.items.count-1)}
        try expect(filters.menu?.items.last?.title != L("Сбросить фильтры","Reset filters"),"reset filters")
        var big = UsageSnapshot.settingsExample()
        big.rows.append(UsageEntry(date:Date(),device:L("Этот Mac","This Mac"),project:"Demo",agent:.codex,
            model:"very-long-name-of-test-model-v1.2-2026",worker:false,
            meter:Meter(1_342_062_091,1_327_497_088,2_576_995,315.123)))
        usage.display(big)
        try await wait()
        try capture("large-statistics",from:content)
        usage.display(UsageSnapshot())
        try await wait()
        try capture("empty-statistics",from:content)
        try await select(.extensions)
        let locations = "motion · " + L("Папки · 2","2 locations")
        guard let search = find(content,L("Искать по имени или агенту","Search by name or agent"),NSSearchField.self),
              find(content,locations,NSButton.self) != nil else {throw ProjectCreation.Issue("grouped copies")}
        search.stringValue = "opencode"
        try send(search)
        try expect(find(content,locations,NSButton.self) != nil && find(content,L("Действия · better-ui","Actions · better-ui"),NSButton.self) == nil, "search skills by agent")
        search.stringValue = ""
        try send(search)
        guard let add = find(content,L("Добавить навык или MCP","Add skill or MCP"),NSButton.self) else {throw ProjectCreation.Issue("extension button")}
        add.performClick(nil)
        try await Task.sleep(for:.milliseconds(430))
        guard let sheet = pane.attachedSheet as? ExtensionAddPanel, let form = sheet.contentView,
              let kind = find(form,L("Тип расширения","Extension type"),NSSegmentedControl.self),
              let confirm = find(form,L("Проверить или добавить","Check or add"),NSButton.self)
        else {throw ProjectCreation.Issue("extension sheet")}
        try expect(!confirm.isEnabled,"demo cannot install")
        func checkClients(_ selected:Set<AgentKind>) throws {
            for agent in AgentKind.allCases {
                let box = find(form,agent.extensionTitle,NSButton.self)
                try expect((box != nil) == agent.supportsManagedExtensions,"extension target " + agent.rawValue)
                try expect((box?.state == .on) == selected.contains(agent),"extension default " + agent.rawValue)
            }
        }
        try checkClients(Set(ExtensionRules.supportedAgents))
        try capture("add-skill",from:form)
        let examples = ["design-system","component-docs","design-to-code","review-ui"].map { title in
            SkillReview(name:title,summary:"Review design principles with your team.",instructions:"Inspect the existing design before planning changes.",
                folder:"skills/\(title)/",files:[.init(path:"SKILL.md",mode:"100644",type:"blob",size:62)],bytes:62) {
                    throw SkillReview.missing
                }
        }
        sheet.showReviews(examples)
        try await wait()
        try capture("skill-collection",from:form)
        kind.selectedSegment = 1
        try send(kind)
        try await wait()
        guard let transport = find(form,L("Транспорт MCP","MCP transport"),NSSegmentedControl.self) else {throw ProjectCreation.Issue("transport")}
        try checkClients([.codex,.agy])
        try capture("add-mcp",from:form)
        transport.selectedSegment = 1
        try send(transport)
        try await wait()
        try expect(!confirm.isEnabled,"demo cannot install MCP")
        try capture("add-http",from:form)
        sheet.dismiss()
        try await Task.sleep(for:.milliseconds(440))
        try expect(pane.attachedSheet == nil,"dismiss extension sheet")
        guard let guideButton = find(content,"NEKYIA Skill",NSButton.self) else {throw ProjectCreation.Issue("guide button")}
        try checkRows(guideButton.superview)
        guideButton.performClick(nil)
        try await Task.sleep(for:.milliseconds(420))
        guard let guide = pane.attachedSheet as? AgentGuidePanel, let editor = guide.contentView else {
            throw ProjectCreation.Issue("guide editor")
        }
        try capture("guide",from:editor)
        guide.cancelOperation(nil)
        try await Task.sleep(for:.milliseconds(420))
        try await select(.general)
        let sound = options.completionSound
        (pane.sound as? NSButton)?.performClick(nil)
        try expect(options.completionSound != sound,"notification sound")
        try await select(.appearance)
        try expect(content.bounds.width==790,"return from statistics")
        guard let theme = find(content,"Midnight",ThemeSample.self),
              let dim = find(content,L("Затемнение фона","Dim inactive panes"),NSSlider.self) else {
            throw ProjectCreation.Issue("missing appearance controls")
        }
        theme.performClick(nil)
        dim.integerValue = 23
        try send(dim)
        try expect(Quartet.current.theme == .midnight && Quartet.current.dim == 23,"workspace appearance")
        try swatch(.grid).performClick(nil)
        try expect(options.artworkBackground == .grid && pane.comets.isHiddenOrHasHiddenAncestor,"grid")
        try swatch(.black).performClick(nil)
        try expect(options.artworkBackground == .black && pane.comets.isHiddenOrHasHiddenAncestor,"black")
        try swatch(.stars).performClick(nil)
        try expect(options.artworkBackground == .stars && !pane.comets.isHiddenOrHasHiddenAncestor,"stars")
        (pane.comets as? NSButton)?.performClick(nil)
        try expect(!options.comets,"toggle")
        pane.interfaceFont.selectedSegment=0
        pane.titleMode.selectedSegment=1
        try send(pane.interfaceFont)
        try await wait()
        try expect(options.monospacedUI && options.paneTitles == .always,"font and titles")
        try capture("mono",from:content)
        showMobile()
        try await wait()
        try expect(settingsPanel === pane && pane.section == .remote && mobile?.active == false,"File opens Remote")
        try capture("mono-remote",from:content)
        try await select(.statistics)
        usage.display(.settingsExample())
        try await wait()
        try capture("mono-statistics",from:content)
        try await select(.agents)
        try checkRows(pane.automaticWorkers.superview)
        try capture("mono-agents",from:content)
        (pane.automaticWorkers as? NSButton)?.performClick(nil)
        try expect(!options.automaticWorkers,"manual workers")
        try await select(.keys)
        pane.keyMode.selectedSegment=1
        try send(pane.keyMode)
        try await wait()
        try capture("gestures",from:content)
        (pane.deskPinch as? NSButton)?.performClick(nil)
        try expect(!options.deskPinch && options.deskBarSwipe,"pinch")
        try await select(.appearance)
        pane.restore()
        try expect(Quartet.current == Quartet(),"workspace appearance reset")
        try expect(!options.monospacedUI && options.comets && options.paneTitles == .command && !options.deskPinch && !options.automaticWorkers,"restore isolation")
        try await select(.browser)
        let originalOptions = options
        options.completionSound.toggle()
        saveOptions()
        var expectedOptions = options
        expectedOptions.newLocalTab.toggle()
        pane.newTab.state = expectedOptions.newLocalTab ? .on : .off
        try send(pane.newTab)
        try expect(options == expectedOptions, "editing Browser preserves external changes in General")
        pane.select(.general)
        try expect((pane.sound.state == .on) == options.completionSound, "reopened page shows external changes")
        options = originalOptions
        pane.select(.browser)
        for width in [25,80] {
            pane.widthControl.integerValue=width
            try send(pane.widthControl)
            try expect(options.browserWidth==CGFloat(width)/100,"browser width")
            try capture("browser-\(width)",from:content)
        }
        try await select(.terminal)
        guard let size=find(content,L("Размер шрифта","Font Size"),NSStepper.self),
              let history=find(content,L("Строк в новом терминале","Lines in New Terminals"),NSPopUpButton.self)
        else {throw ProjectCreation.Issue("terminal controls")}
        size.integerValue = 22
        try send(size)
        history.selectItem(at:4)
        try send(history)
        try await wait()
        try expect(style.fontSize == 22 && options.scrollback == 100000,"large font and history")
        try checkRows(size.superview)
        try expect(size.accessibilityValueDescription() == L("22 пт","22 pt"),"font size units")
        try capture("terminal-large",from:content)
        pane.modes.selectedSegment=0
        try send(pane.modes)
        try expect(style.motion == TerminalMotion.allCases[0],"motion")
        pane.restore()
        try expect(style.motion == DesktopStyle().motion,"motion reset")
        try expect(style.fontSize == DesktopStyle().fontSize && options.scrollback == WorkspacePreferences().scrollback && options.completionSound != sound,"terminal reset isolation")
        pane.cancelOperation(nil)
        try expect(pane.usage == nil && !pane.isVisible,"close")
    }
}

// Sample data is shared by the standalone preview and the native UI checks.
extension UsageSnapshot {
    static let settingsModels = ["gpt-6.3-astra","claude-opus-5-5","deepseek-v4.1-flash","gpt-6-luna"]
    static func settingsExample() -> UsageSnapshot {
        let models = settingsModels
        var fixture = UsageSnapshot()
        for (index,count) in [25,9,36,14,50,71,28].enumerated() {
            let date = Calendar.current.date(byAdding:.day,value:index-6,to:Date())!
            for i in 0..<count {
                let id = i % models.count
                fixture.rows.append(UsageEntry(date:date,device:L("Этот Mac","This Mac"),project:"Demo",
                    agent:[AgentKind.codex,.claude,.pi,.codex][id],model:models[id],worker:id == 2,
                    meter:Meter(180000/(id+1),128000/(id+1),1536)))
            }
        }
        return fixture.apiEstimates()
    }
}

extension ExtensionManagerView {
    static var examples:[ExtensionReceipt] {
        let managed = [("skill","better-ui",true),("mcp","OpenPencil",true),("skill","better-typography",false)]
            .map { kind,name,enabled in
                ExtensionReceipt(id:name,revision:"1",kind:kind,name:name,
                    agents:kind == "skill" ? [.codex,.claude] : [.codex],
                    root:nil,repo:nil,source:kind == "skill" ? name : nil,commit:nil,
                    enabled:enabled,intact:true)
            }
        let copies = [AgentKind.codex,.opencode].map { agent in
            ExtensionReceipt(id:"external:/preview/" + agent.extensionTitle + "/motion",revision:"",kind:"skill",
                name:"motion",agents:[agent],root:nil,repo:nil,source:nil,commit:nil,enabled:true,intact:true)
        }
        return managed + copies
    }
}
