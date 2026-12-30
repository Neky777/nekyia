#if PRISM_OPTICS
import AppKit
import LabTerm

enum OpticalDemo {
    static let titles = isBarLab ? ["Верхняя панель","Оптика стекла","Управление"] :
        ["Движение линзы","Преломление света","Звёздное поле"]

    static func welcome(_ name:String,mark:String)->String {
        if isBarLab {
            let header:String
            switch name {
            case titles[0]:
                header="""
                  float2 extent = size * 0.5;
                  float2 uv = (position + normal * distance) / resolution;
                  float3 light = source.sample(linearSampler, uv).rgb;

                """ + "\n" + mark + """

                  \u{1b}[1mN E K Y I A\u{1b}[0m   \u{1b}[38;5;245m/   Оптика\u{1b}[0m

                  ⌘ G    Сравнить с плоской панелью
                  ⌘ K    Открыть поиск
                """
            case titles[1]:
                header="""
                  float3 response(float w) {
                      float3 peak = float3(.853, .508, .215);
                      float3 width = float3(.184, .173, .190);
                      float3 q = (w - peak) / width;
                      return exp(-q * q);
                  }

                  float3 light = float3(0);
                  for (int k = 0; k < 12; k++) {
                      float w = (float(k) + .5) / 12.;
                      float index = 1.66 + .67 * (.5 - w);
                      float3 ray = refract(I, N, 1. / index);
                      light += response(w) * sampleRay(ray);
                  }
                """
            default:
                header="""
                  \u{1b}[1mОптика   /   Верхняя панель\u{1b}[0m

                  Попробуй в верхнем терминале

                  \u{1b}[38;5;250mfor i in {1..100}; do echo "NEKYIA  $i"; done\u{1b}[0m

                  Прокрути вывод под стеклом.
                """
            }
            return (header+"\n\n").replacingOccurrences(of:"\n",with:"\r\n")
        }
        let text:String
        switch name {
        case titles[0]:
            text=mark + """

              \u{1b}[1mN E K Y I A\u{1b}[0m   \u{1b}[38;5;245m/   Оптика\u{1b}[0m

              Переключайся между сеансами слева
              или нажми в любом терминале.

              ⌘ G    Сравнить со сплошным фоном
              ⌘ K    Открыть поиск
            """
        case titles[1]:
            text="""

              //  PrismLens.metal

              float3 response(float w) {
                  float3 q = (w - float3(.853, .508, .215))
                              / float3(.184, .173, .190);
                  return exp(-q * q);
              }

              float3 refracted = refract(incident, normal, 1.0 / index);
              float2 ray = depth * refracted.xy / -refracted.z;

              //  Резкость зависит от расстояния до края линзы.
              //  Чем ближе к центру, тем мягче становится фон.
            """
        default:
            text="""

              В окне поиска

              ⌘ 1       Поиск
              ⌘ 2       Рабочие столы
              ⌘ 3       Добавить инструмент

              Перетащи окно за точки внизу слева.
            """
        }
        return (text+"\n\n").replacingOccurrences(of:"\n",with:"\r\n")
    }
    @MainActor static func begin(_ host: Host) {
        guard isOpticsLab,host.testing,CommandLine.arguments.count==3,
              CommandLine.arguments[1]=="--check-optics" else {return}
        Task { @MainActor in await check(host) }
    }
    @MainActor static func check(_ host:Host) async {
        func require(_ test:Bool,_ message:String) throws {
            if !test {throw ProjectCreation.Issue(message)}
        }
        func tick(_ ms:Int=300) async {try? await Task.sleep(for:.milliseconds(ms))}
        func waitFor(_ name:String,_ ready:()->Bool) async throws {
            let end=CACurrentMediaTime()+8
            while !ready() {
                try require(CACurrentMediaTime()<end,"timeout: "+name)
                await tick(40)
            }
        }
        do {
            try await waitFor("three connected terminals") {
                host.windows.count==3 && host.windows.values.allSatisfy {$0.available && $0.shellPid>0}
            }
            // The desk can render before application activation has completed.
            if NSApp.isActive && host.window.isVisible {host.window.makeKey()}
            try await waitFor("main window focus") {host.window.isKeyWindow}
            if host.quickOpen == nil {host.openSearch()}
            try await waitFor("search field focus") {
                host.quickOpen?.isKeyWindow==true && host.quickOpen?.firstResponder is NSTextView
            }
            guard let p=host.quickOpen,let o=p.optics,let lens=o.lens,
                  let view=p.contentView,let field=p.firstResponder as? NSTextView,
                  let id=host.workspace.pins.first,let first=host.windows[id] else {throw ProjectCreation.Issue("setup")}
            let initial=host.windows.mapValues(\.shellPid)
            try await waitFor("composited terminal frames") {lens.received>0 && lens.rendered>0}
            print("Optic frames",lens.received,lens.rendered,"panes",host.windows.count)
            try require(o.glass && lens.received>0 && lens.rendered>0 && p.isKeyWindow,"no live plates")
            func snapshot(_ file:String) throws {
                try require(!o.glass || lens.image != nil,"Missing composited image")
                try host.capture(file,from:view)
            }
            try snapshot("01-search")
            o.compare();await tick()
            try require(!o.glass && lens.isHidden,"disable")
            try snapshot("02-matte")
            o.compare();await tick()
            field.insertText(titles[1],replacementRange:NSRange(location:0,length:0));await tick()
            try require(p.results.count==1 && p.results.first?.title==titles[1],"filter")
            try snapshot("03-short")
            func shortcut(_ code:UInt16,_ char:String) throws {
                guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:p.windowNumber,context:nil,
                    characters:char,charactersIgnoringModifiers:char,isARepeat:false,keyCode:code),
                    p.performKeyEquivalent(with:event) else {throw ProjectCreation.Issue("shortcut")}
            }
            try shortcut(19,"2");await tick()
            try require(p.results.contains(where:{$0.title=="Дизайн"}),"desk selection")
            try snapshot("04-desks")
            try shortcut(20,"3");await tick()
            try require(p.results.contains(where:{$0.title=="Браузер"}),"tools selection")
            try snapshot("05-add")
            if let more=p.results.first(where:{$0.title=="Другой проект"}),case .optical(let index)=more.target {
                o.invoke(index);await tick()
                try require(p.results.contains(where:{$0.title=="Orbit"}),"nested tool menu")
                o.invoke(-1);await tick()
            } else {throw ProjectCreation.Issue("nested menu missing")}
            try shortcut(18,"1");await tick()
            p.setFrameOrigin(CGPoint(x:host.window.frame.minX+245,y:host.window.frame.minY+116));await tick()
            try snapshot("06-drag")
            let count=lens.received
            first.term.send(txt:"print -- prism-optics-test\r")
            try await waitFor("shell output") {
                first.term.terminalStateSnapshot().visibleRows.contains {$0.text.contains("prism-optics-test")}
            }
            try await waitFor("Metal refresh after input") {lens.received>count}
            await tick(100)
            try snapshot("07-live")
            p.cancelOperation(nil);await tick()
            let closed=lens.received
            first.term.send(txt:"print -- prism-after\r")
            try await waitFor("shell output after dismissal") {
                first.term.terminalStateSnapshot().visibleRows.contains {$0.text.contains("prism-after")}
            }
            await tick(150)
            try require(lens.received==closed && host.quickOpen==nil && host.window.isKeyWindow,"panel lifetime")
            if isBarLab {try await checkToolbar(host)}
            else {try await checkSelection(host)}
            try require(initial==host.windows.mapValues(\.shellPid),"terminal identity")
            print("Optics OK: live Metal, matte, filter, desks, tools, move, detach, stable PTYs")
            host.shutdown()
            exit(0)
        }catch{
            fputs("Optics failed \(error)\n",stderr)
            host.shutdown()
            exit(1)
        }
    }
    @MainActor private static func checkToolbar(_ host:Host) async throws {
        let ids=host.workspace.pins
        guard let lab=host.window.canvas,let lens=host.root.toolbarLens,
              ids.count==3,let first=host.windows[ids[0]],let project=host.workspace.owner(ids[0]) else {
            throw ProjectCreation.Issue("missing toolbar")
        }
        func tick(_ ms:Int=300) async {try? await Task.sleep(for:.milliseconds(ms))}
        func require(_ value:Bool,_ why:String) throws {
            if !value {throw ProjectCreation.Issue("toolbar "+why)}
        }
        func y(_ term:InputTerminal)->CGFloat {
            term.convert(term.bounds,to:host.root).minY
        }
        func checkBarControls() throws {
            guard let frame=host.root.superview else {throw ProjectCreation.Issue("missing window frame")}
            let glass=lens.convert(lens.bounds,to:frame)
            let radius=glass.height/2
            let lights:[NSWindow.ButtonType]=[.closeButton,.miniaturizeButton,.zoomButton]
            let buttons=lights.compactMap {host.window.standardWindowButton($0)}
            try require(buttons.count==3 && radius>0,"missing native buttons")
            for (i,button) in buttons.enumerated() {
                let r=button.convert(button.bounds,to:frame)
                try require(abs(r.midY-glass.midY)<0.5,"button \(i) offset \(r.midY-glass.midY)")
                try require(frame.hitTest(CGPoint(x:r.midX,y:r.midY)) === button,"blocked window control")
            }
            let plus=CGPoint(x:glass.maxX-radius,y:glass.midY)
            guard let tool=frame.hitTest(plus) as? Tool else {throw ProjectCreation.Issue("blocked end control")}
            let r=tool.convert(tool.bounds,to:frame)
            try require(abs(r.midX-plus.x)<0.5 && abs(r.midY-plus.y)<0.5,"end control alignment")
            print("Bar controls",glass.width,"radius",radius,"top",frame.bounds.maxY-glass.midY)
        }
        func compare() throws {
            guard let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:host.window.windowNumber,context:nil,
                characters:"g",charactersIgnoringModifiers:"g",isARepeat:false,keyCode:5),
                host.window.performKeyEquivalent(with:event) else {throw ProjectCreation.Issue("compare shortcut")}
        }
        _=host.window.makeFirstResponder(first.term)
        await tick()
        let panes=ids.compactMap {host.windows[$0]?.term}
        let upper=panes.filter{y($0)<1}
        print("Toolbar",panes.map(y),"sources",lens.sourceCount,"frames",lens.rendered)
        try require(upper.count==2 && upper.contains(first.term),"terminal geometry")
        try require(host.root.sidebar.lens==nil && host.root.barFloats,"only bar floats")
        try require(lens.image != nil && lens.superview === lab.bar.base && lens.sourceCount==2,"bar feed")
        try checkBarControls()
        try host.capture("08-bar",from:lab.bar)
        let original=host.window.frame
        host.window.setFrame(original.insetBy(dx:100,dy:0),display:true)
        await tick()
        try checkBarControls()
        host.window.setFrame(original,display:true)
        await tick()
        try checkBarControls()
        try compare()
        await tick()
        try require(y(first.term)>=50 && lens.superview==nil && lens.sourceCount==0,"opaque mode")
        try host.capture("09-opaque",from:lab.bar)
        try compare()
        await tick()
        let count=lens.rendered
        let command="for i in {1..78}; do echo \"NEKYIA  $i   /   live terminal  /  optical test\"; done\r"
        first.term.send(txt:command)
        for _ in 0..<60 {
            if lens.rendered>count && first.term.terminalStateSnapshot().visibleRows.contains(where:{$0.text.contains("NEKYIA  78")}) {break}
            await tick(50)
        }
        await tick()
        try require(lens.rendered>count && y(first.term)<1 && lens.image != nil,"live after closing search")
        try require(first.term.terminalStateSnapshot().visibleRows.contains {$0.text.contains("NEKYIA  78")},"scroll output")
        try host.capture("10-code",from:lab.bar)
        host.show(.project(project.id),focus:first.id,animate:false)
        await tick()
        try require(!host.root.bar.isHidden && lens.isDescendant(of:host.root.bar) && y(first.term)<1,"project")
        try host.capture("11-project",from:host.root.bar)
        host.toggleSidebar()
        await tick()
        try require(host.root.navigation.isHidden && lens.sourceCount>0,"hide sidebar")
        try checkBarControls()
        try host.capture("12-hidden",from:host.root.bar)
        host.toggleSidebar()
        host.show(.personal,focus:first.id,animate:false)
        await tick()
        try require(lens.superview === lab.bar.base && lens.sourceCount==2 && host.window.firstResponder === first.term,"restore desk")
        print("Toolbar OK: live output, full height, flat rail, compare, project and desk")
    }

    @MainActor private static func checkSelection(_ host:Host) async throws {
        let sidebar=host.root.sidebar, ids=host.workspace.pins
        func require(_ condition:Bool,_ why:String) throws {
            if !condition {throw ProjectCreation.Issue("sidebar "+why)}
        }
        func tick(_ ms:Int=320) async {try? await Task.sleep(for:.milliseconds(ms))}
        guard ids.count==3,let lens=sidebar.lens,let project=host.workspace.owner(ids[0]) else {
            throw ProjectCreation.Issue("no sidebar lens")
        }
        func pick(_ index:Int) throws {
            let id=ids[index]
            guard let row=sidebar.sessionRow(id),let parent=row.superview else {throw ProjectCreation.Issue("missing row")}
            let center=CGPoint(x:row.frame.midX,y:row.frame.midY)
            try require(parent.hitTest(parent.convert(center,to:parent.superview)) === row,"intercepted click")
            _ = row.accessibilityPerformPress()
            try require(host.window.firstResponder === host.windows[id]?.term,"focus delayed")
        }
        func settled(_ index:Int) throws {
            guard let row=sidebar.sessionRow(ids[index]) else {throw ProjectCreation.Issue("missing selected row")}
            try require(row.active && row.lensSelected && !lens.isHidden && lens.image != nil &&
                        !lens.moving && row.frame==lens.frame,"wrong destination \(index)")
        }
        func compare() throws {
            guard let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:host.window.windowNumber,context:nil,
                characters:"g",charactersIgnoringModifiers:"g",isARepeat:false,keyCode:5),
                host.window.performKeyEquivalent(with:event) else {throw ProjectCreation.Issue("compare shortcut")}
        }
        try pick(0);await tick();try settled(0)
        try host.capture("08-sidebar",from:host.root.navigation)
        try compare();await tick(60)
        try require(lens.isHidden && sidebar.sessionRow(ids[0])?.lensSelected == false,"comparison")
        try host.capture("09-plain",from:host.root.navigation)
        try compare();await tick(80);try settled(0)
        try pick(2)
        var ys=[CGFloat]()
        let until=CACurrentMediaTime()+0.32
        while lens.moving && CACurrentMediaTime()<until {
            if ys.last != lens.frame.minY {
                ys.append(lens.frame.minY)
                try host.capture("travel-\(ys.count)",from:host.root.navigation)
            }
            await tick(12)
        }
        print("Selection travel",ys)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try require(ys.count>=3 && ys==ys.sorted(),"no smooth motion")
        }
        await tick(100);try settled(2)
        try host.capture("10-orbit",from:host.root.navigation)
        try pick(0);await tick(68)
        let before=lens.frame.minY
        try pick(2)
        try require(lens.frame.minY == before,"jump on reversal")
        await tick(32);try pick(1);await tick();try settled(1)
        try host.capture("11-neighbor",from:host.root.navigation)
        sidebar.projectRow(project.id)?.disclosure?()
        await tick(150)
        try require(lens.isHidden && sidebar.sessionRow(ids[1]) == nil,"stale after collapse")
        sidebar.projectRow(project.id)?.disclosure?()
        await tick();try settled(1)
        _ = host.window.makeFirstResponder(host.windows[ids[0]]?.term)
        await tick();try settled(0)
        print("Selection OK: hits, comparison, movement, retarget, disclosure, terminal focus")
    }
}
#endif
