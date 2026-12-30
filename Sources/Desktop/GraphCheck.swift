import AppKit

// Runs exclusively in the isolated Flows preview, without terminal or project provisioning.
extension Host {
    func checkGraph(_ rootURL: URL) async throws {
        guard testing, isFlowPreview else { throw CocoaError(.userCancelled) }
        let start = ContinuousClock.now
        let map = try await Task.detached {
            try GraphMap(root:rootURL,index:GraphIndex.scan(root:rootURL))
        }.value
        let initial = start.duration(to:.now)
        let repeatStart = ContinuousClock.now
        let cached = try await Task.detached {
            try GraphIndex.scan(root:rootURL,previous:map.index)
        }.value
        print("Graph \(cached.files.count) files, first \(initial), warm \(repeatStart.duration(to:.now))")
        guard cached.files.count == map.entries.count, let folder = map.children[""]?.sorted(by: { $0 == "compiler" && $1 != "compiler" }).first(where:{ folder in
                  map.children[folder]?.contains(where: { !map.links($0).isEmpty }) == true
              }),
              let file = map.children[folder]?.first(where:{!map.links($0).isEmpty})
        else { throw ProjectCreation.Issue("Fixture needs a folder with locally linked sources") }
        var demo = Project(rootURL,color:0,sessions:[Session("Agentastic",agent:.agentastic)])
        demo.team = ProjectTeam(leader:demo.sessions[0].id,profiles:[.pi],isolated:false)
        let panel = ProjectGraph(host:self,project:demo,initial:map)
        window.setContentSize(CGSize(width:1080,height:750))
        window.contentView = panel
        window.center()
        func snapshot(_ name:String) async throws {
            panel.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(240))
            try capture(name,from:panel)
        }
        try await snapshot("graph")
        panel.choose(folder,drill:true)
        try await snapshot("module")
        panel.choose(file)
        try await snapshot("inspect")
        panel.choose(file,drill:true)
        try await snapshot("links")
        window.setContentSize(CGSize(width:540,height:560))
        try await snapshot("narrow")
        window.setContentSize(CGSize(width:1050,height:690))
        let plan = try JSONDecoder().decode(TeamPlan.self,from:Data(#"""
        {"title":"Sample","revision":1,"ready":[],"blocked":["check"],"interrupted":[],"running":["index","layout"],"done":["base"],
        "steps":[{"id":"base","title":"Baseline","status":"done","checkpoints":1},
        {"id":"index","title":"Source index","status":"running","checkpoints":1},
        {"id":"layout","title":"Layout","status":"running","checkpoints":1},
        {"id":"check","title":"Check build","status":"pending","checkpoints":0}]}
        """#.utf8))
        let details = Dictionary(uniqueKeysWithValues:plan.steps.map { step in
            let deps = step.id == "check" ? ["index","layout"] : (step.id == "base" ? [] : ["base"])
            return (step.id,TeamPlan.Detail(revision:1,step:.init(id:step.id,status:step.status,deps:deps,unmet:[],checkpoints:[])))
        })
        panel.display(GraphActivity.assemble(.init(project:demo,plan:.init(plan:plan,details:details),reports:[],swarm:nil)))
        panel.change(to:.tasks)
        try await snapshot("task-fixture")
        panel.change(to:.agents)
        try await snapshot("solo")
        panel.unmount(restoreFocus:false)

        window.setContentSize(CGSize(width:1450,height:780))
        let pane = try prepareGraphFixture(demo)
        let previous = pane.frame
        let input = pane.term
        menu()
        guard let team = root.extraTools.first(where:{$0.symbolName == "person.3.fill"}),
              team.title == L("Команда","Team"), !team.isHiddenOrHasHiddenAncestor,
              !root.extraTools.contains(where:{$0.symbolName == "arrange"}) else {
            throw ProjectCreation.Issue("Project tool labels")
        }
        try capture("project-tools",from:root)
        for fromMenu in [true,false] {
            if fromMenu {
                window.setContentSize(CGSize(width:590,height:670))
                root.layoutSubtreeIfNeeded()
                try capture("compact-tools",from:root)
                guard team.isHidden else {throw ProjectCreation.Issue("Compact toolbar")}
                let menu = root.moreMenu(self)
                guard let index = menu.items.firstIndex(where:{$0.title == team.toolTip}) else {
                    throw ProjectCreation.Issue("Team missing from menu")
                }
                menu.performActionForItem(at:index)
            } else {
                window.setContentSize(CGSize(width:1450,height:780))
                root.layoutSubtreeIfNeeded()
                guard !team.isHidden else {throw ProjectCreation.Issue("Restore Team label")}
                team.performClick(nil)
            }
            try await Task.sleep(for:.milliseconds(350))
            guard let editor = teamPanel, window.attachedSheet === editor else {
                throw ProjectCreation.Issue("Open Team editor")
            }
            window.endSheet(editor)
            try await Task.sleep(for:.milliseconds(350))
        }
        print("Team editor via menu and toolbar OK")
        func shortcut(_ letter:String, repeatKey:Bool = false) throws {
            guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[.command,.option],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,characters:letter,charactersIgnoringModifiers:letter,isARepeat:repeatKey,keyCode:5)
                else { throw ProjectCreation.Issue("Graph key event") }
            // Target this fixture, even when another app owns system focus.
            if letter == "g" {
                guard window.performKeyEquivalent(with:event) else {throw ProjectCreation.Issue("Graph key equivalent")}
            } else {window.sendEvent(event)}
        }
        for pass in 0..<2 {
            let key = pass == 0 ? "g" : "п"
            try shortcut(key)
            guard let mounted = root.graph, pane.superview is GraphLeadContainer,
                  root.stage.isHidden, !pane.started else {throw ProjectCreation.Issue("Mount lead \(key)")}
            for _ in 0..<100 where mounted.map == nil {try await Task.sleep(for:.milliseconds(40))}
            guard mounted.map != nil else {throw ProjectCreation.Issue("Load source map")}
            mounted.choose(folder,drill:true)
            if pass == 1 {mounted.choose(file)}
            root.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(250))
            if pass == 0 {
                // The preview renders measured index data, without a live agent.
                input.feed(text:"\u{1b}c\u{1b}[1;33m  NEKYIA  /  Graph\u{1b}[0m\r\n\r\n  " +
                    L("Локальная проверка", "Local check") + "\r\n\r\n  " +
                    L("Файлов", "Files") + "    \(map.entries.count)\r\n  " +
                    L("Связей", "Links") + "    \(map.entries.values.reduce(0) { $0 + $1.dependencies.count })\r\n")
                try await Task.sleep(for:.milliseconds(120))
                try capture("project-terminal",from:root)
            }
            try shortcut(key)
            root.layoutSubtreeIfNeeded()
            guard root.graph == nil, !root.stage.isHidden, !pane.isHidden,
                  pane.superview === root.stage, pane.frame == previous,
                  windows.count == 1, windows[pane.id] === pane, !pane.started,
                  window.firstResponder === input else {throw ProjectCreation.Issue("Restore terminal")}
        }
        print("Project shortcut EN/RU, mount, focus and restore OK")

        // Install the normal desk while empty so Host.show cannot launch even a test CLI.
        guard workspace.pins.isEmpty else {throw ProjectCreation.Issue("Expected isolated desk")}
        show(.personal,animate:false)
        let desk = CanvasLab(host:self)
        window.canvas = desk
        desk.install()
        workspace.pin(pane.id)
        desk.sync()
        desk.focus(pane.id)
        root.layoutSubtreeIfNeeded()
        let parent = pane.superview
        let frame = pane.frame
        guard desk.onDesk, pane.isDescendant(of:desk), window.firstResponder === input, !pane.started
            else {throw ProjectCreation.Issue("Desk focus")}
        for key in ["g","п"] {
            try shortcut(key)
            guard let graph = root.graph, graph.project.id == demo.id, pane.superview is GraphLeadContainer
                else {throw ProjectCreation.Issue("Desk graph shortcut \(key)")}
            try shortcut(key,repeatKey:true)
            desk.displaySpace()
            guard root.graph === graph, pane.superview is GraphLeadContainer
                else {throw ProjectCreation.Issue("Desk graph repeat and refresh")}
            try shortcut(key)
            root.layoutSubtreeIfNeeded()
            guard root.graph == nil, desk.onDesk, root.stage.isHidden, pane.superview === parent,
                  pane.frame == frame, !pane.isHiddenOrHasHiddenAncestor, window.firstResponder === input,
                  windows[pane.id] === pane, !pane.started else {throw ProjectCreation.Issue("Restore desk")}
        }
        print("Desk graph shortcut EN/RU, repeat, refresh and restore OK")
        let menu = root.moreMenu(self)
        guard let button = desk.bar.graphButton, !button.isHidden,
              let index = menu.items.firstIndex(where:{$0.title == button.toolTip}),
              quickResults().contains(where:{$0.target == .toolbar(button.symbolName)})
        else {throw ProjectCreation.Issue("Desk graph in More and search")}
        try capture("desk-graph-menu",from:root)
        menu.performActionForItem(at:index)
        guard root.graph?.project.id == demo.id, button.held else {throw ProjectCreation.Issue("Desk open button")}
        try shortcut("п")
        guard root.graph == nil, !button.held, window.firstResponder === input, !pane.started
            else {throw ProjectCreation.Issue("Desk button restore")}
        print("Desk graph in More and search OK")
    }
}
