import AppKit
import LabTerm
import WebKit

extension Host {
    // Runs only inside the --check-art session with disposable real shells.
    func exerciseArt(_ lab:CanvasLab) async throws {
        guard testing, examples, isStudioCheck, art.available, let id = workspace.pins.first,
              let pane = windows[id], let project = workspace.owner(id),let cli = ArtHub.binary else {
            throw ProjectCreation.Issue("art fixture")
        }
        func check(_ ok:Bool,_ what:String) throws {
            if !ok {throw ProjectCreation.Issue(what)}
        }
        func until(_ what:String,_ predicate:()->Bool) async throws {
            for _ in 0..<100 {
                root.layoutSubtreeIfNeeded()
                if predicate() {return}
                try await Task.sleep(for:.milliseconds(80))
            }
            if let panel = art.panel {
                let state = try? await panel.web.evaluateJavaScript("""
                JSON.stringify({visible:document.visibilityState, cards:document.querySelectorAll('figure').length,
                  waiting:document.querySelectorAll('[data-art-thumb]').length,
                  images:document.querySelectorAll('figure .art img').length})
                """)
                print("Art check \(what), key \(window.isKeyWindow), delivered \(panel.delivered.count), viewed \(panel.shown.count), \(state as? String ?? "shell unavailable")")
            }
            throw ProjectCreation.Issue(art.panel?.lastError ?? what)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try await until("The native canvas input fixture needs a key window"){window.isKeyWindow}
        let pids = windows.mapValues(\.shellPid)
        let grids = workspace.projects.map(\.board)
        let desk = workspace.desk.board
        lab.focus(id)
        let store = art.store(project.id)
        var env = [String:String]()
        art.configure(project,&env)
        try check(env["NEKYIA_CANVAS_DIR"] == store.root.path,"missing canvas environment")
        pane.term.send(txt:"print -- draft42 ")
        func draft() -> Bool {pane.checkShows("draft42")}
        try await until("draft before canvas"){draft()}
        let publish = Process(), input = Pipe(),output = Pipe()
        publish.executableURL = cli
        publish.arguments = ["publish"]
        publish.environment = env
        publish.standardInput = input
        publish.standardOutput = output
        let html = """
        <style>body{background:#141421;color:white;font:32px -apple-system;padding:48px}h1{font-weight:400;letter-spacing:-4px;margin:12px 0}small{color:#a7a7c1;font:18px monospace}</style>
        <small>NEKYIA  /  01</small><h1>Орбита</h1><div>Первый эскиз</div>
        <script>try{parent.document.body.remove()}catch(e){}
        addEventListener('keydown',e=>parent.postMessage({qaKey:e.key},'*'))
        window.webkit?.messageHandlers.prismArt.postMessage({op:'zoom',value:9999})</script>
        """
        let data = try JSONSerialization.data(withJSONObject:["kind":"html","content":html,"title":"Орбита","width":720,"height":380])
        try publish.run()
        input.fileHandleForWriting.write(data)
        try input.fileHandleForWriting.close()
        let response = output.fileHandleForReading.readDataToEndOfFile()
        guard let receipt = try JSONSerialization.jsonObject(with:response) as? [String:Any],
              let link = receipt["link"] as? String, let key = ArtLink.target(link) else {throw ProjectCreation.Issue("CLI receipt")}
        try await until("unread badge"){art.unread}
        try check(art.panel == nil && draft(),"background publish changed the desk")
        let other = art.store(UUID())
        try other.prepare()
        try check(try other.cards().isEmpty,"project isolation")
        pane.requestOpenLink(source:pane.term,request:TerminalLinkRequest(link:link,params:[:],isExplicit:true))
        guard let panel = art.panel else {throw ProjectCreation.Issue("terminal link")}
        try await until("WebKit did not render CLI publication"){panel.shown == [key] && !art.unread}
        try check(pane.term.superview === panel && draft(),"lost draft on open")
        let shellLanguage = try await panel.web.evaluateJavaScript("document.documentElement.lang")
        try check(shellLanguage as? String == PrismLanguage.current.rawValue,"canvas language")
        let responder = window.firstResponder
        toggleSidebar()
        toggleSidebar()
        try check(art.panel === panel && pane.term.superview === panel &&
                  window.firstResponder === responder && draft(),"rail interrupted live canvas")
        let sky = try await panel.web.evaluateJavaScript("""
        (()=>{
          const sky=document.querySelector('#night'), field=document.querySelector('#stars')
          const ok=()=>document.body.dataset.sky==='stars' && getComputedStyle(sky).pointerEvents==='none' &&
            getComputedStyle(document.body).backgroundColor==='rgb(0, 0, 0)' && field.width>0
          if(!ok())return false
          night.configure('black',false)
          if(!sky.hidden||field.width!==0)return false
          night.configure('grid',false)
          if(!getComputedStyle(document.body).backgroundImage.includes('radial-gradient'))return false
          night.configure('stars',true)
          return ok()
        })()
        """)
        try check(sky as? Bool == true,"sky composition and background choices")
        func click(_ view:NSView, _ point:CGPoint) async throws {
            try check(window.isKeyWindow,"Canvas fixture lost keyboard focus before pointer dispatch")
            let location = view.convert(point,to:nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let e = NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:0,clickCount:1,pressure:1) else {throw ProjectCreation.Issue("mouse fixture")}
                window.sendEvent(e)
            }
            try await Task.sleep(for:.milliseconds(180))
        }
        func typeKey(_ text:String,code:UInt16) async throws {
            try check(window.isKeyWindow,"Canvas fixture lost keyboard focus before key dispatch")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let e = NSEvent.keyEvent(with:type,location:.zero,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)
                    else {throw ProjectCreation.Issue("key fixture")}
                window.sendEvent(e)
            }
            try await Task.sleep(for:.milliseconds(220))
        }
        func hasText(_ text:String)->Bool {
            pane.checkShows(text)
        }
        try await Task.sleep(for:.milliseconds(200))
        try await typeKey("a",code:0)
        try check(hasText("draft42 a"),"typing on open")
        // Native WebKit mouse dispatch requires a key window. Run this
        // fixture in the foreground with its own disposable PTYs.
        try check(window.isKeyWindow,"--check-art needs a foreground window for native preview input")
        try await click(panel.web,CGPoint(x:20,y:42))
        // WKWebView takes keyboard focus after mouse interaction. Reproduce
        // deterministically even for an inactive, background QA window.
        try check(window.makeFirstResponder(panel.web),"board focus")
        try await typeKey("b",code:11)
        try check(hasText("draft42 ab"),"typing after canvas click")
        try check(window.makeFirstResponder(panel.web),"board refocus")
        try await click(pane.term,CGPoint(x:25,y:80))
        try check(window.firstResponder === pane.term,"Metal click did not return keyboard focus")
        try await typeKey("c",code:8)

        try check(hasText("draft42 abc"),"typing after opening, using the canvas and clicking terminal")
        // Click the HTML itself, not its play button. Assert delivery inside
        // the sandbox, not merely the identity of the AppKit first responder.
        func clickHTML(_ selector:String) async throws {
            let rect = try await panel.web.evaluateJavaScript("""
            (()=>{ const r=document.querySelector('\(selector)').getBoundingClientRect()
              return [r.left+r.width/2,r.top+r.height/2] })()
            """)
            guard let xy = rect as? [Double], xy.count == 2 else {throw ProjectCreation.Issue("HTML hit point")}
            try await click(panel.web,CGPoint(x:xy[0],y:panel.web.isFlipped ? xy[1]:panel.web.bounds.height-xy[1]))
        }
        func previewKey(_ value:String,_ code:UInt16,_ expected:String) async throws {
            try await typeKey(value,code:code)
            let result = try await panel.web.evaluateJavaScript("window.qaKeys")
            try check(result as? String == expected && window.firstResponder !== pane.term && !hasText("draft42 abc"+value),
                      "HTML keyboard routing, expected \(expected), got \(String(describing:result)), terminal focused: \(window.firstResponder === pane.term)")
        }
        _ = try await panel.web.evaluateJavaScript("""
        window.qaKeys=''
        addEventListener('message',e=>{
          if(e.source===document.querySelector('figure.live iframe,#room .sheet.play iframe')?.contentWindow &&
             typeof e.data?.qaKey==='string')window.qaKeys+=e.data.qaKey
        })
        true
        """)
        let still = try await panel.web.evaluateJavaScript("document.querySelectorAll('figure iframe').length===0 && !!document.querySelector('figure .art img')?.naturalWidth")
        try check(still as? Bool == true,"expected a static HTML snapshot before activation")
        try await clickHTML("figure")
        try await until("click did not activate HTML"){panel.interactive}
        let sandbox = try await panel.web.evaluateJavaScript("document.querySelector('figure.live iframe')?.getAttribute('sandbox')")
        try check(sandbox as? String == "allow-scripts","live sandbox")
        let quiet = try await panel.web.evaluateJavaScript("document.querySelector('#night').classList.contains('quiet')")
        try check(quiet as? Bool == true,"sky while using a preview")
        try await previewKey("m",46,"m")
        try await previewKey("1",18,"m1")
        try await previewKey(" ",49,"m1 ")
        try await click(pane.term,CGPoint(x:35,y:100))
        try check(window.firstResponder === pane.term,"return from HTML")
        try await clickHTML("figure.live iframe")
        try await previewKey("d",2,"m1 d")
        try await typeKey("\u{1b}",code:53)
        try await until("end preview"){!panel.interactive && window.firstResponder === pane.term}
        _ = try await panel.web.evaluateJavaScript("studio.open(cards.get('\(key)'));true")
        try await Task.sleep(for:.milliseconds(320))
        try await clickHTML("#room .sheet.play iframe")
        try await previewKey("2",19,"m1 d2")
        try await click(pane.term,CGPoint(x:35,y:100))
        try await clickHTML("#room .sheet.play iframe")
        try await previewKey("3",20,"m1 d23")
        try await clickHTML("#room footer button:nth-child(2)")
        try await previewKey("m",46,"m1 d23m")
        _ = try await panel.web.evaluateJavaScript("studio.escape();true")
        try await until("leave studio"){!panel.interactive}
        print("Prism 51 sky, background choices and focus dimming OK")
        print("Prism 50 HTML click, Space, numbers, terminal return and studio refocus OK")
        // A live HTML frame owns keyboard input until focus is explicitly returned.
        _ = try await panel.web.evaluateJavaScript("activate(cards.get('\(key)'));true")
        try await until("live preview"){panel.interactive}
        try check(window.makeFirstResponder(panel.web),"preview focus")
        try await typeKey("d",code:2)
        try check(window.firstResponder !== pane.term && !hasText("abcd"),"preview keys leaked to terminal")
        try await click(pane.term,CGPoint(x:35,y:100))
        try await typeKey("e",code:14)
        try check(hasText("draft42 abce"),"typing after live preview")
        try check(window.makeFirstResponder(panel.web),"refocus preview")
        try await typeKey("\u{1b}",code:53)
        try await until("escape back to terminal"){!panel.interactive && window.firstResponder === pane.term && art.panel === panel}
        try await typeKey("f",code:3)
        try check(hasText("draft42 abcef"),"typing after escape")
        print("AppKit keys on open, canvas, terminal, live preview and Escape OK")
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 720 380"><rect width="720" height="380" fill="#15151a"/><g transform="translate(360,190)" fill="none" stroke="white" stroke-width="2"><circle r="82" fill="#fafafa"/><ellipse rx="260" ry="42" transform="rotate(-22)"/><ellipse rx="229" ry="34" transform="rotate(-22)"/></g></svg>
        """
        let revision = try store.publish(title:"Другой вариант",kind:"svg",content:svg,width:720,height:380,parent:key)
        try await until("live update"){panel.delivered.contains(revision.id)}
        let offscreen = try await panel.web.evaluateJavaScript("library.visible(cards.get('\(key)')) && cards.size===2")
        try check(offscreen as? Bool == true,"incoming work displaced focused card")
        art.open(from:pane,id:revision.id)
        try await until("revision opened"){panel.shown.contains(revision.id) && !art.unread}
        _ = try await panel.web.evaluateJavaScript("fit(); true")
        try await Task.sleep(for:.milliseconds(600))
        let frames = try await panel.web.evaluateJavaScript("document.querySelectorAll('iframe[sandbox]').length")
        try check(frames as? Int == 0,"hidden live preview kept running")
        let shot = try await panel.web.takeSnapshot(configuration:nil)
        let webImage = NSImageView(frame:panel.web.frame)
        let termImage = NSImageView(frame:pane.term.frame)
        webImage.image = shot
        termImage.image = thumbnail(pane,paint)
        for view in [webImage,termImage] {
            view.imageScaling = .scaleProportionallyUpOrDown
            panel.addSubview(view)
        }
        try capture("02-art")
        webImage.removeFromSuperview()
        termImage.removeFromSuperview()
        _ = try await panel.web.evaluateJavaScript("send('crop',{id:'\(key)',x:20,y:70,w:140,h:120}); true")
        try await until("select PNG"){panel.clip != nil}
        try check(draft(),"crop changed terminal input")
        guard let png = panel.clip,let clipImage = NSImage(data:png) else {throw ProjectCreation.Issue("PNG data")}
        panel.attach()
        try await until("attachment missing"){pane.checkShows(".png")}
        panel.addReference(clipImage,title:"Референс")
        try await until("reference publication"){panel.delivered.count == 3}
        try check(try store.cards().last?.kind == "image","reference type")
        if CommandLine.arguments.count == 3 {
            let sample = URL(fileURLWithPath:CommandLine.arguments[2]).appendingPathComponent("sample.html")
            if FileManager.default.fileExists(atPath:sample.path) {
                let file = try String(contentsOf:sample,encoding:.utf8)
                let card = try store.publish(title:"NEKYIA  /  Оптика",kind:"html",content:file,width:1350,height:810)
                art.open(from:pane,id:card.id)
                try await until("sample"){panel.shown.contains(card.id)}
                try await Task.sleep(for:.milliseconds(1500))
                let sampleShot = try await panel.web.takeSnapshot(configuration:nil)
                guard let tiff = sampleShot.tiffRepresentation,let png = NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:]) else {
                    throw ProjectCreation.Issue("sample snapshot")
                }
                try png.write(to:sample.deletingLastPathComponent().appendingPathComponent("03-sample.png"))
            }
        }
        try await exerciseStudio(panel,store)
        let expected = panel.delivered
        let read = art.seenCards(project.id)
        try check(!read.isEmpty && read.isSubset(of:expected),"invalid seen IDs")
        art.close()
        try await until("restore"){pane.term.superview === pane && draft() && art.unread == !expected.isSubset(of:read)}
        art.toggle()
        try await until("reopen"){art.panel?.delivered == expected && art.seenCards(project.id).isSuperset(of:read)}
        let lastView = art.panel?.web
        art.close()
        if let otherID = workspace.pins.first(where:{workspace.owner($0)?.id != project.id}),
           let next = windows[otherID], let owner = workspace.owner(otherID) {
            let storage = art.store(owner.id)
            try storage.prepare()
            let sample = try storage.publish(title:"Second project",kind:"text",content:"Test",width:420,height:280)
            lab.focus(otherID)
            art.open(from:next,id:sample.id)
            try await until("isolated switch"){art.panel?.delivered == [sample.id]}
            try check(art.panel?.web !== lastView,"WebKit crossed a project boundary")
            art.close()
            lab.focus(id)
        }
        try check(windows.mapValues(\.shellPid) == pids && workspace.projects.map(\.board) == grids && workspace.desk.board == desk,"workspace changed")
        print("Offscreen publish, badge, terminal deep link, sandbox, variant, PNG draft, reopen and PTYs OK")
    }
}

extension Host {
    func exerciseStudio(_ panel:ArtPanel,_ store:ArtStore) async throws {
        let folder = URL(fileURLWithPath:CommandLine.arguments[2])
        func execute(_ script:String) async throws {
            let ok = try await panel.web.evaluateJavaScript(script)
            if (ok as? Bool) != true {throw ProjectCreation.Issue("Studio assertion " + String(script.prefix(64)))}
        }
        func shot(_ name:String) async throws {
            try await Task.sleep(for:.milliseconds(name.hasSuffix("optics") || name.hasSuffix("spectrum") ? 2000 : 475))
            let image = try await panel.web.takeSnapshot(configuration:nil)
            guard let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:]) else {
                throw ProjectCreation.Issue("missing studio snapshot")
            }
            try png.write(to:folder.appendingPathComponent(name+".png"))
        }
        func published(_ n:Int) async throws -> ArtCard {
            for _ in 0..<65 {
                try await Task.sleep(for:.milliseconds(80))
                guard panel.delivered.count == n,let last = try store.cards().last else {continue}
                // A delivered batch has been queued in WebKit. Wait for both
                // its JS receipt and the editor's save acknowledgement.
                let ready = try await panel.web.evaluateJavaScript(
                    "receipts.has('\(last.id)') && !document.querySelector('#room').inert")
                if ready as? Bool == true {return last}
            }
            throw ProjectCreation.Issue(panel.lastError ?? "studio publication timed out")
        }
        let count = panel.delivered.count
        try await execute("""
        studio.open(null)
        studio.editor.add('path',{x:505,y:68,w:355,h:355})
        studio.editor.add('text',{id:'name',text:'PRISM',x:64,y:190,w:440,h:114,fontSize:108,weight:600,spacing:-5})
        studio.editor.s.controls.push({id:'size',label:'Кегль',min:30,max:130,value:108,layer:'name',property:'fontSize'})
        studio.editor.form.title='Призма'
        studio.editor.save()
        true
        """)
        let source = try await published(count+1)
        try await execute("""
        studio.open(cards.get('\(source.id)'))
        !!studio.editor && studio.editor.s.layers[1].text==='PRISM'
        """)
        try await shot("04-layers")
        try await execute("""
        (()=>{const knob=document.querySelector('#room aside input[type=range]')
        knob.value=92;knob.dispatchEvent(new Event('input'))
        const text=document.querySelector('#room textarea')
        text.value='OPTICS';text.dispatchEvent(new Event('input'))
        studio.editor.save()
        return true})()
        """)
        let child = try await published(count+2)
        guard child.parent == source.id, child.content.contains("OPTICS"),child.content.contains("\"value\":92"),
              try store.cards().contains(source) else {throw ProjectCreation.Issue("version or controls lost")}
        try await execute("""
        studio.gallery(true)
        !document.querySelector('#room .gallery').textContent.includes('Призма')
        """)
        try await shot("05-compare")
        try await execute("""
        (()=>{const t=document.querySelector('#room textarea')
        t.value='Проверен контраст'
        document.querySelector('#room aside .primary').click()
        return true})()
        """)
        let review = try await published(count+3)
        guard review.content.hasPrefix("NEKYIA-REVIEW/1"),review.parent != nil else {throw ProjectCreation.Issue("missing critique")}
        try await execute("""
        studio.escape()
        studio.gallery(false,true)
        document.querySelector('#room input')!==null
        """)
        try await shot("06-references")
        try await execute("studio.escape(); document.querySelector('#room').hidden")
        let fixture = folder.appendingPathComponent("pair.json")
        if FileManager.default.fileExists(atPath:fixture.path) {
            let samples = try JSONDecoder().decode([ArtCard].self,from:Data(contentsOf:fixture))
            var keys = [String]()
            for sample in samples {
                let card = try store.publish(title:sample.title,kind:sample.kind,content:sample.content,
                                             width:sample.width,height:sample.height)
                keys.append(card.id)
            }
            _ = try await published(count+3+samples.count)
            try await execute("studio.open(cards.get('\(keys[0])')); !!studio.editor")
            try await shot("07-optics")
            try await execute("""
            (()=>{ const input=document.querySelector('#room aside input[type=range]')
            input.value=30;input.dispatchEvent(new Event('input'))
            const other=document.querySelector('#room .versions button:not(.active)')
            const original=studio.editor
            if(!other||document.querySelectorAll('#room .versions button').length!==2)return false
            other.click()
            if(studio.editor!==original||original.s.controls[0].value!==30)return false
            other.click()
            return !!studio.editor && studio.editor!==original &&
              document.querySelector('#room .versions button.active')?.title===other.title })()
            """)
            try await shot("08-spectrum")
            try await execute("studio.escape(); document.querySelector('#room').hidden")
        }
        print("Prism 49 editable layers, parameters, fork, private critique and research panel OK")
    }
}
