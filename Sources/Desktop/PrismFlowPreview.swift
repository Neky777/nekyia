import AppKit

/// Isolated gallery. No startup restore, shell, provisioner or remote connection.
extension Host {
    func presentFlowPreview() {
        guard isFlowPreview, testing else {return}
        let session = Session("Codex",agent:.codex)
        var example = Project(exampleRoot.appendingPathComponent("Orbit"),color:0,
                              sessions:[session,Session(L("Ревью","Review"),agent:.claude)])
        example.team = ProjectTeam(leader:session.id, roster:TeamRoster(
            lead:ModelChoice(model:"gpt-6.3-astra",effort:"xhigh"),
            slots:[TeamSlot(kind:.opencode,options:ModelChoice(model:"opencode/deepseek-v4.1-flash",effort:"high"),quantity:2),
                   TeamSlot(kind:.pi)]), isolated:true)
        _ = workspace.include(example)
        window = MainWindow(contentRect:NSRect(x:0,y:0,width:920,height:680),
                            styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.title = "NEKYIA Flow"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .black
        window.appearance = NSAppearance(named:.darkAqua)
        window.delegate = self
        let body = Surface()
        window.contentView = body
        let note = caption(L("Предпросмотр   /   Изменения не сохраняются","Preview   /   Changes are not saved"),12,.regular,SettingsInk.secondary)
        note.frame = CGRect(x:20,y:637,width:880,height:24)
        note.alignment = .center
        let center = Surface()
        center.frame = CGRect(x:250,y:246,width:420,height:180)
        FlowInk.empty(center,host:self,overview:true,mark:NSImage(named:"Syzygy"))
        body.add(center,note)
        let title = caption("N E K Y I A",13,.bold,PrismChrome.text)
        title.frame = CGRect(x:97,y:18,width:110,height:26)
        body.add(title)
        for (i,name) in [L("Проект","Project"),L("Агент","Agent"),L("Команда","Team"),L("С нуля","Start Fresh"),L("Стол","Desk"),L("Меню","Menu")].enumerated() {
            let button = FlowButton(name)
            button.frame = CGRect(x:322+i*98,y:11,width:91,height:30)
            button.target = self
            button.tag = i
            button.action = #selector(flowChoice(_:))
            body.add(button)
        }
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(Item(L("Завершить NEKYIA Flow","Quit NEKYIA Flow"),key:"q") {NSApp.terminate(nil)})
        let appItem = NSMenuItem(); appItem.submenu = app; main.addItem(appItem)
        let edit = NSMenu(title:L("Правка","Edit"))
        for (title,key,selector) in [(L("Вырезать","Cut"),"x",#selector(NSText.cut(_:))),(L("Скопировать","Copy"),"c",#selector(NSText.copy(_:))),
                                     (L("Вставить","Paste"),"v",#selector(NSText.paste(_:))),(L("Выбрать всё","Select All"),"a",#selector(NSText.selectAll(_:)))] {
            edit.addItem(withTitle:title,action:selector,keyEquivalent:key)
        }
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)
        NSApp.mainMenu = main
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if CommandLine.arguments.dropFirst().first == "--check-flows" { checkFlows() }
        else { teamSettings(example.id) }
    }
    @objc private func flowChoice(_ button:NSButton) {
        guard isFlowPreview,let project = workspace.projects.first,window.attachedSheet == nil else {return}
        switch button.tag {
        case 0: newProject()
        case 1: addWindowMenu().popUp(positioning:nil,at:CGPoint(x:0,y:0),in:button)
        case 2: teamSettings(project.id)
        case 3:
            let solo = TeamPanel(host:self,project:Project(exampleRoot.appendingPathComponent("Studio"),color:0),prefer:nil)
            window.beginSheet(solo) {_ in solo.invalidate()}
        case 4: editDesk(copy:false)
        default:
            let menu = sessionMenu(project.sessions[0].id)
            menu.autoenablesItems = false
            for item in menu.items where !item.isSeparatorItem {
                item.target = self
                item.action = #selector(previewMenu(_:))
            }
            menu.popUp(positioning:nil,at:CGPoint(x:0,y:0),in:button)
        }
    }
    @objc private func previewMenu(_ item:NSMenuItem) {
        guard isFlowPreview,let project = workspace.projects.first else {return}
        if item.title == L("Переименовать…","Rename…") {
            FlowPrompt(L("Название терминала","Terminal name"),value:"Codex",action:L("Сохранить","Save"),placeholder:L("Название","Name")).present(in:window) {_ in}
        } else if item.title == L("Команда…","Team…") { teamSettings(project.id) }
    }
    private func checkFlows() {
        guard testing, isFlowPreview,CommandLine.arguments.count == 3 else {return}
        Task { @MainActor in
            var code:Int32 = 0
            do {
                if let input = ProcessInfo.processInfo.environment["NEKYIA_CHECK_GRAPH"] {
                    try await checkGraph(URL(fileURLWithPath:input,isDirectory:true))
                    print("Graph OK")
                } else {try await verifyFlows(); print("Flows OK")}
            }
            catch { fputs("Flows failed \(error)\n",stderr);code = 1 }
            shutdown()
            try? FileManager.default.removeItem(at:exampleRoot)
            exit(code)
        }
    }
    private func verifyFlows() async throws {
        func expect(_ value:Bool,_ error:String) throws {
            if !value {throw ProjectCreation.Issue(error)}
        }
        func wait() async throws {try await Task.sleep(for:.milliseconds(400))}
        func send(_ sender:NSControl) throws {
            try expect(sender.sendAction(sender.action,to:sender.target),"missing target")
        }
        guard let project = workspace.projects.first, let lead = project.team?.leader else {throw ProjectCreation.Issue("missing fixture")}
        // Reproduce a guard disappearing without a final write to its report.
        let jobs = exampleRoot.appendingPathComponent("workers",isDirectory:true)
        try FileManager.default.createDirectory(at:jobs,withIntermediateDirectories:true)
        let worker = String(repeating:"b",count:24)
        let lease = jobs.appendingPathComponent(".live-" + worker)
        let report = jobs.appendingPathComponent(worker + ".json")
        let record: [String:Any] = ["id":worker,"profile":"pi","started":1,"status":"idle",
                                    "interactive":true,"report":"OK","leader":lead.uuidString]
        let saved = try JSONSerialization.data(withJSONObject:record)
        try saved.write(to:report)
        let fd = open(lease.path,O_CREAT | O_EXCL | O_WRONLY,0o600)
        try expect(fd >= 0 && flock(fd,LOCK_EX | LOCK_NB) == 0,"worker guard")
        defer { close(fd) }
        try capture("start",from:window.contentView)
        newProject()
        try await wait()
        guard let form = sheet,let body = form.contentView,
              let create = body.subviews.compactMap({$0 as? NSButton}).first(where:{$0.title == L("Создать","Create")}) else {
            throw ProjectCreation.Issue("new project form")
        }
        try expect(!create.isEnabled,"blank project")
        try capture("create",from:body)
        form.setDraft("../bad",github:false,kind:.pi)
        try expect(!create.isEnabled,"invalid path")
        try capture("invalid",from:body)
        form.setDraft("Orbit",github:true,kind:.codex)
        try expect(create.isEnabled && form.selected == .codex,"valid project")
        try capture("filled",from:body)
        guard let device = body.subviews.compactMap({$0 as? NSPopUpButton}).first(where:{$0.itemTitles.contains("Server AI")}),
              let mode = body.subviews.compactMap({$0 as? NSSegmentedControl}).first else {
            throw ProjectCreation.Issue("project destination")
        }
        let privacy = body.subviews.compactMap({$0 as? NSButton}).filter {
            $0.title == L("Приватный репозиторий на GitHub", "Private repository on GitHub")
        }
        func switchTo(_ index: Int) async throws {
            device.selectItem(at:index)
            try send(device)
            try await wait()
        }
        try expect(privacy.filter { !$0.isHidden && $0.state == .on }.count == 1,"Mac publication intent")
        try await switchTo(1)
        guard let serverBox = privacy.first(where: { !$0.isHidden }) else { throw ProjectCreation.Issue("server privacy box") }
        try expect(serverBox.isEnabled && serverBox.state == .off && create.isEnabled,"server inherits no publication intent")
        try capture("server-folder",from:body)
        guard let picker = body.subviews.compactMap({$0 as? NSPopUpButton}).first(where:{$0 !== device}),
              let refresh = body.subviews.compactMap({$0 as? NSButton}).first(where:{$0.title == L("Обновить","Refresh")}) else {
            throw ProjectCreation.Issue("server refresh controls")
        }
        picker.selectItem(withTitle:AgentKind.pi.title)
        try send(picker)
        form.previewOffline = true
        try send(refresh)
        try await wait()
        try expect(!create.isEnabled,"no project creation while unavailable")
        form.previewOffline = false
        try send(refresh)
        try await wait()
        try expect(create.isEnabled && form.selected == .pi,"restore remote agent after a failed refresh")
        serverBox.performClick(nil)
        try expect(serverBox.state == .on && create.isEnabled,"server private project")
        try capture("server-private",from:body)
        try await switchTo(0)
        try expect(serverBox.isHidden && form.selected == .codex &&
                   privacy.contains { !$0.isHidden && $0.state == .on },"Mac project choices restored")
        try await switchTo(1)
        try expect(serverBox.state == .off,"no server opt-in on return")
        serverBox.performClick(nil)
        form.previewCreationError(confirmed:true)
        try expect(serverBox.isHidden && mode.selectedSegment == 1 && create.isEnabled &&
                   create.title == L("Клонировать","Clone") &&
                   body.subviews.contains { !$0.isHidden && ($0 as? NSTextField)?.stringValue == "studio/Orbit" },
                   "checkout recovery must not repeat publication")
        try capture("server-checkout",from:body)
        mode.selectedSegment = 0
        try send(mode)
        try expect(!serverBox.isHidden && serverBox.state == .off,"publication cleared after checkout")
        serverBox.performClick(nil)
        form.previewCreationError(confirmed:false)
        try expect(!create.isEnabled,"unconfirmed server creation")
        try await switchTo(0)
        try await switchTo(1)
        try expect(!create.isEnabled,"device switch should not replay a lost acknowledgement")
        guard let projectName = body.subviews.compactMap({$0 as? NSTextField}).first(where:{
            $0.isEditable && !$0.isHidden && $0.stringValue == "Orbit"
        }) else { throw ProjectCreation.Issue("project name input") }
        func renameDraft(_ name: String) {
            projectName.stringValue = name
            form.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:projectName))
        }
        renameDraft("Apollo")
        try expect(create.isEnabled,"a different folder remains available")
        serverBox.performClick(nil)
        try expect(create.isEnabled,"a different repository remains available")
        form.previewCreationError(confirmed:false)
        renameDraft("Orbit")
        try expect(!create.isEnabled,"a second lost acknowledgement must not unlock the first path")
        renameDraft("orbit")
        try expect(!create.isEnabled,"a case change must not replay a lost GitHub request")
        serverBox.performClick(nil)
        try expect(create.isEnabled,"the independent Linux folder is still available")
        renameDraft("Orbit")
        try expect(!create.isEnabled,"the first server folder still needs inspection")
        try await switchTo(0)
        try expect(create.isEnabled && form.selected == .codex,"Mac is independent of a server error")
        create.performClick(nil)
        try await wait()
        try expect(sheet == nil && !FileManager.default.fileExists(atPath:exampleRoot.appendingPathComponent("Orbit").path),"preview did not create project")
        openFolder()
        try await wait()
        guard let existing = sheet else {throw ProjectCreation.Issue("open existing")}
        try capture("folder",from:existing.contentView)
        window.endSheet(existing,returnCode:.cancel)
        try await wait()
        let add = addWindowMenu()
        try expect(add.items.filter{$0.subtitle != nil}.count == AgentKind.allCases.count - 1,"permission subtitles")
        for menu in [projectMenu(project.id),sessionMenu(project.sessions[0].id),add] {
            let items = menu.items
            try expect(items.first?.isSeparatorItem == false && items.last?.isSeparatorItem == false &&
                       !zip(items,items.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem },"menu sections")
        }
        teamSettings(project.id)
        try await wait()
        guard let panel = teamPanel,let content = panel.contentView else {throw ProjectCreation.Issue("team")}
        try expect(panel.rows.count == 2 && panel.roster.total == 3 && !panel.commit.isEnabled,"team init")
        let size = panel.frame
        try capture("team",from:content)
        panel.mode = .develop
        try send(panel.permissions)
        try expect(panel.mode == .develop && panel.commit.isEnabled,"role change")
        try capture("develop",from:content)
        try expect(panel.modeSwitch.selectedSegment == 0 && panel.modeSwitch.isEnabled, "team mode switch")
        try expect(canSwitchTeamMode(project) && panel.sheetParent === window && panel.attachedSheet == nil,"team mode available")
        panel.modeSwitch.selectedSegment = 1
        try send(panel.modeSwitch)
        try await wait()
        try await wait()
        guard let swarm = window.attachedSheet as? SwarmPanel, let swarmBody = swarm.contentView else {
            throw ProjectCreation.Issue("switch from Team to Swarm \(String(describing:window.attachedSheet)), team \(teamPanel != nil)")
        }
        guard let back = button(L("Команда","Team"),in:swarmBody), !back.isHidden else {
            throw ProjectCreation.Issue("back to Team button")
        }
        try expect(teamPanel == nil && editingTeam === panel && panel.hasDraft && workspace.project(project.id)?.team == project.team,"swarm keeps saved team")
        try capture("swarm",from:swarmBody)
        try expect(swarm.previewRunning(), "live swarm fixture")
        try await wait()
        try capture("swarm-live",from:swarmBody)
        try send(back)
        try await wait()
        try await wait()
        try expect(window.attachedSheet === panel && teamPanel === panel && panel.mode == .develop &&
                   panel.commit.isEnabled && panel.modeSwitch.selectedSegment == 0,"return to team with draft")
        let model = panel.rows[0].picker.model
        model.selectItem(at:model.numberOfItems-1)
        try send(model)
        try await wait()
        guard let edit = panel.attachedSheet as? FlowPrompt else {throw ProjectCreation.Issue("model id")}
        edit.input.stringValue = "--flag"
        edit.controlTextDidChange(Notification(name:NSText.didChangeNotification))
        try expect(!edit.submit.isEnabled,"invalid model")
        try capture("model-invalid",from:edit.contentView)
        let longID = "example/" + String(repeating:"abcdef1234",count:13)
        edit.input.stringValue = longID
        edit.controlTextDidChange(Notification(name:NSText.didChangeNotification))
        try expect(edit.submit.isEnabled,"valid model")
        edit.submit.performClick(nil)
        try await wait()
        try expect(panel.rows.first?.slot.options.model == longID,"custom model")
        try capture("long",from:content)
        for row in panel.rows {try send(row.remove)}
        try expect(panel.rows.isEmpty && panel.commit.isEnabled && panel.submittedChoice == .session(lead) && panel.mode == .develop,"keep the lead after the final worker")
        try capture("empty-team",from:content)
        let count = AgentKind.allCases.filter(\.supportsTeam).count
        for _ in 0..<count { try send(panel.addRow) }
        try expect(panel.rows.count == count && panel.commit.isEnabled && panel.submittedChoice != .off,"add rows")
        try expect(panel.rows.first(where: { $0.slot.kind == .devin })?.slot.options.model == "swe-2-1-max","Devin worker model")
        try expect(panel.rows.first(where: { $0.slot.kind == .agentastic })?.slot.options == .newWorker(.agentastic),"Particle-1 Max worker")
        try capture("many",from:content)
        try send(panel.addRow)
        try expect(!panel.commit.isEnabled,"duplicate row")
        panel.showReports()
        try await wait()
        try expect(panel.frame == size && panel.commit.isHidden,"stable reports")
        try capture("reports",from:content)
        // Three overlapping assignments, a gap and a separate failure.
        // The first worker stayed open after replying. Its sample is already in usage.
        let fixture = #"""
        [
          {"id":"a","profile":"pi","status":"done","started":1700000100,"repliedAt":1700000160,"finished":1700000215,
           "blocker":"access","replacement":"b","usage":{"input":100,"cached":60,"output":9},
           "samples":[{"time":1700000160,"usage":{"input":100,"cached":60,"output":9}}]},
          {"id":"b","profile":"codex","status":"done","started":1700000120,"finished":1700000180,"retryOf":"a",
           "usage":{"input":50,"cached":40,"output":11}},
          {"id":"c","profile":"pi","status":"idle","started":1700000130,"repliedAt":1700000140,
           "usage":{"input":2,"cached":3,"output":1}},
          {"id":"d","profile":"pi","status":"failed","started":1700000220,"finished":1700000240},
          {"id":"e","profile":"pi","status":"done","started":1700000200,"finished":1700000100},
          {"id":"f","profile":"pi","status":"done","finished":1700000200,"usage":{"input":20,"output":5}},
          {"id":"g","profile":"pi","status":"running","started":1700000250,"slot":"pi#high","effort":"high","model":"actual"},
          {"id":"h","profile":"codex","status":"running","started":1700000300}
        ]
        """#
        let tasks = try JSONDecoder().decode([TeamReport].self,from:Data(fixture.utf8))
        let stats = TeamEfficiency(tasks)
        try expect(stats.count == 8 && stats.dated == 7 && stats.running == 2 &&
                   stats.retries == 1 && stats.blockers == 1,"loaded assignments")
        let timing = stats.timing
        try expect(timing?.count == 4 && timing?.median == 40 && timing?.total == 150 &&
                   timing?.active == 100 && timing?.parallel == 40 && timing?.wall == 140,"assignment spans")
        try expect(stats.measured == 2 && stats.tokens == TokenUsage(input:150,cached:100,output:20),"measured counters")
        let unknown = TeamEfficiency(Array(tasks.suffix(4)))
        try expect(unknown.timing == nil && unknown.tokens == nil,"missing telemetry")
        let adjacent = TeamEfficiency.Timing([1.25...2.5,2.5...3.0])
        try expect(adjacent?.active == 1.75 && adjacent?.parallel == 0,"adjacent fractional seconds")
        let zero = #"{"id":"z","profile":"pi","status":"done","usage":{"input":0,"cached":0,"output":0}}"#
        let observed = TeamEfficiency([try JSONDecoder().decode(TeamReport.self,from:Data(zero.utf8))])
        try expect(observed.measured == 1 && observed.tokens?.input == 0 && observed.timing == nil,"measured zero")
        let high = TeamSlot(kind:.pi,options:ModelChoice(effort:"high"),quantity:2)
        let standard = TeamSlot(kind:.pi,quantity:4)
        let pool = TeamRoster(slots:[high,standard,TeamSlot(kind:.codex)],sharedLimit:4)
        let capacity = TeamCapacity(pool,reports:tasks)
        try expect(capacity.busy == 2 && capacity.load(high).busy == 1 && capacity.load(high).free == 1 &&
                   capacity.load(standard).busy == 0 && capacity.load(standard).free == 2,"shared profile capacity")
        guard let strip = content.subviews.flatMap({ $0.subviews }).compactMap({ $0 as? TeamEfficiencyView }).first else {
            throw ProjectCreation.Issue("team metrics")
        }
        try expect(strip.isHidden,"empty report metrics")
        panel.previewReports(tasks)
        try expect(!strip.isHidden && panel.frame == size,"populated report metrics")
        try capture("reports-measured",from:content)
        panel.previewReports([])
        try expect(strip.isHidden,"cleared report metrics")
        panel.showPlan()
        try await wait()
        try expect(panel.frame == size && panel.commit.isHidden,"stable plan")
        try capture("plan",from:content)
        guard let planView = content.subviews.flatMap({ $0.subviews }).compactMap({ $0 as? TeamPlanView }).first
        else { throw ProjectCreation.Issue("plan view") }
        planView.previewReplacedStep()
        guard let notes = button(L("Черновики заметок","Unsent Notes"),in:planView), !notes.isHidden, planView.hasDraft
        else { throw ProjectCreation.Issue("preserve orphaned notes") }
        try send(notes)
        try await wait()
        guard let unsent = panel.attachedSheet?.contentView, let keepNote = button(L("Оставить","Keep"),in:unsent)
        else { throw ProjectCreation.Issue("recover notes") }
        try capture("unsent-notes",from:unsent)
        keepNote.performClick(nil)
        try await wait()
        try expect(planView.hasDraft && !notes.isHidden, "keep orphaned note")
        try send(notes)
        try await wait()
        guard let review = panel.attachedSheet?.contentView,
              let removeNotes = button(L("Удалить показанные","Discard Shown Notes"),in:review)
        else { throw ProjectCreation.Issue("review orphaned notes") }
        removeNotes.performClick(nil)
        try await wait()
        try expect(!planView.hasDraft && notes.isHidden, "explicit discard of orphaned notes")
        guard let cached = TeamReport.recent(jobs).first else { throw ProjectCreation.Issue("worker report") }
        try expect(cached.live && cached.blocksToolRefresh(localDirectory:jobs),"locked idle worker")
        try expect(flock(fd,LOCK_UN) == 0,"release guard")
        let result = TeamReport.recent(jobs).first
        let unchanged = try Data(contentsOf:report)
        try expect(result?.status == "done" && result?.report == "OK" && unchanged == saved &&
                   !cached.blocksToolRefresh(localDirectory:jobs) && cached.blocksToolRefresh(localDirectory:nil),
                   "stale worker lease")
        try FileManager.default.removeItem(at:lease)
        try expect(cached.blocksToolRefresh(localDirectory:jobs),"unknown lease")
        func button(_ title:String, in view:NSView) -> NSButton? {
            if let item = view as? NSButton, item.title == title { return item }
            for child in view.subviews {
                if let match = button(title,in:child) { return match }
            }
            return nil
        }
        guard let refresh = button(L("Обновить инструменты…","Refresh Tools…"),in:content) else {
            throw ProjectCreation.Issue("refresh action")
        }
        let center = refresh.convert(NSPoint(x:refresh.bounds.midX,y:refresh.bounds.midY),to:content.superview)
        try expect(content.hitTest(center) === refresh,"refresh hit target")
        refresh.performClick(nil)
        try await wait()
        guard let dialog = panel.attachedSheet, dialog.isVisible, let prompt = dialog.contentView,
              button(L("Перезапустить CLI","Restart CLI"),in:prompt) != nil,
              let cancel = button(L("Отмена","Cancel"),in:prompt) else { throw ProjectCreation.Issue("refresh prompt") }
        cancel.performClick(nil)
        try await wait()
        try expect(panel.attachedSheet == nil && panel.isVisible,"refresh cancelled")
        // A saved report at launch and an idle worker closing must stay quiet.
        let job = String(repeating:"a",count:24)
        func sample(_ status: String, _ at: Int) throws -> TeamReport {
            let object: [String:Any] = ["id":job,"profile":"pi","started":1,"status":status,"helpAt":at,"repliedAt":2]
            return try JSONDecoder().decode(TeamReport.self, from:JSONSerialization.data(withJSONObject:object))
        }
        var alerts = TeamAlerts()
        let baseline = try sample("idle",1)
        let request = try sample("idle",3)
        let released = try sample("done",3)
        try expect(alerts.observe([baseline],baseline:true,now:2,remote:true).isEmpty,"quiet baseline")
        try expect(alerts.observe([request],baseline:false,now:3,remote:true) == [TeamAlert(job:job,kind:.help)],"help alert")
        try expect(alerts.observe([released],baseline:false,now:4,remote:true).isEmpty,"duplicate alert")
        // Tear down the intentionally invalid sample roster. The next fixture tests both exit paths.
        window.endSheet(panel)
        try await wait()
        try expect(teamPanel == nil && workspace.project(project.id)?.team == project.team,"team isolation")
        let previousIsolation = options.isolatedWorkers
        options.isolatedWorkers = false
        defer { options.isolatedWorkers = previousIsolation }
        let studio = Project(exampleRoot.appendingPathComponent("Studio"),color:0)
        let solo = TeamPanel(host:self,project:studio,prefer:nil)
        presentTeamSheet(solo,for:studio)
        try await wait()
        try expect(!solo.commit.isEnabled && !solo.addRow.isEnabled,"solo mode")
        try expect(editingTeam === solo && !solo.hasDraft && solo.allowTeamQuit(), "clean editor")
        try capture("solo",from:solo.contentView)
        guard let leader = solo.contentView?.subviews.flatMap({$0.subviews}).compactMap({$0 as? NSPopUpButton})
            .first(where:{$0.accessibilityLabel()==L("Оркестратор","Orchestrator")}) else {throw ProjectCreation.Issue("leader selection")}
        leader.selectItem(at:1)
        try send(leader)
        try expect(solo.addRow.isEnabled && !solo.addRow.isHidden && !solo.commit.isHidden,"new leader")
        try send(solo.addRow)
        try expect(solo.commit.isEnabled && solo.profiles.count == 1,"first worker")
        try capture("first-worker",from:solo.contentView)
        try expect(solo.pullRequests.state == .on && !solo.isolation.isEnabled && solo.isolation.state == .on,
                   "GitHub always isolates each task")
        solo.pullRequests.state = .off
        try send(solo.pullRequests)
        try expect(solo.isolation.isEnabled && solo.isolation.state == .off, "honor local worktree preference")
        for choice in [NSControl.StateValue.on, .off] {
            solo.isolation.state = choice
            try send(solo.isolation)
            solo.pullRequests.state = .on
            try send(solo.pullRequests)
            try expect(solo.isolation.state == .on && !solo.isolation.isEnabled, "GitHub overrides local choice")
            solo.pullRequests.state = .off
            try send(solo.pullRequests)
            try expect(solo.isolation.state == choice && solo.isolation.isEnabled, "local choice survives GitHub toggle")
        }
        try expect(!options.isolatedWorkers, "roster must not change the global preference")
        try send(solo.rows[0].remove)
        try expect(solo.commit.isEnabled && solo.rows.isEmpty && solo.mode == .develop,"allow a new lead without workers")
        try expect(solo.hasDraft, "new lead is a pending edit")
        solo.cancelOperation(nil)
        try await wait()
        try expect(solo.sheetParent === window && solo.hasDraft, "escape must preserve pending edits")
        guard let question = solo.attachedSheet?.contentView,
              let keep = button(L("Продолжить редактирование","Keep Editing"),in:question)
        else { throw ProjectCreation.Issue("confirm unsaved changes") }
        try expect(!allowQuit(), "quit cannot bypass the discard prompt")
        keep.performClick(nil)
        try await wait()
        try expect(solo.attachedSheet == nil && solo.sheetParent === window && solo.hasDraft &&
                   solo.commit.isEnabled && !options.isolatedWorkers, "retain draft without applying")
        solo.dismiss()
        try await wait()
        guard let retry = solo.attachedSheet?.contentView, let discard = button(L("Удалить","Discard"),in:retry)
        else { throw ProjectCreation.Issue("explicit discard") }
        discard.performClick(nil)
        try await wait()
        try expect(solo.sheetParent == nil && window.attachedSheet == nil && editingTeam == nil, "discard closes editor")
        editDesk(copy:true)
        try await wait()
        guard let desk = window.attachedSheet as? FlowPrompt else {throw ProjectCreation.Issue("duplicate desk")}
        desk.input.stringValue = L("Дизайн","Design")
        desk.controlTextDidChange(Notification(name:NSText.didChangeNotification))
        try expect(desk.submit.isEnabled,"new desk name")
        try capture("desk-copy",from:desk.contentView)
        desk.cancelOperation(nil)
        try await wait()
        let blank = Surface()
        blank.frame = CGRect(x:250,y:246,width:420,height:180)
        FlowInk.empty(blank,host:self,overview:false,mark:nil)
        window.contentView?.addSubview(blank)
        try capture("blank-desk",from:blank)
        blank.removeFromSuperview()
        try expect(windows.isEmpty && feeds.isEmpty,"no agents or workers")
    }
}
