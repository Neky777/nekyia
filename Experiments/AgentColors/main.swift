import AppKit
import LabTerm

let ink = NSColor(white: 0.93, alpha: 1)
let grey = NSColor(white: 0.61, alpha: 1)
let line = NSColor(white: 0.15, alpha: 1)
let ansi = [0x353540,0xff848e,0x99c69a,0xe6bf79,0x83abf4,0xd9a2ed,0x83ccd9,0xd4d5dc,
            0x878797,0xff969e,0xb5d9a9,0xffd88f,0xa3caff,0xffb7e7,0x9bdef4,0xf2f1f6]
    .map { LabTerm.Color(red8:UInt16($0 >> 16),green8:UInt16(($0 >> 8) & 255),blue8:UInt16($0 & 255)) }
func asset(_ file:String,_ ext:String) -> NSImage? {
    Bundle.main.url(forResource:file,withExtension:ext).flatMap { NSImage(contentsOf:$0) }
}
func label(_ s:String, _ size:CGFloat, _ tone:NSColor, _ weight:NSFont.Weight = .regular) -> NSTextField {
    let v=NSTextField(labelWithString:s)
    v.font = .systemFont(ofSize:size,weight:weight)
    v.textColor=tone
    v.lineBreakMode = .byTruncatingTail
    return v
}
class Sheet:NSView {
    override var isFlipped:Bool {true}
    func put(_ items:NSView...) { items.forEach{ addSubview($0) } }
    func rule(_ rect:NSRect) { line.setFill(); rect.fill() }
}
final class Pane:Sheet {
    let term=TerminalView(frame:NSRect(x:0,y:0,width:540,height:620))
    let logo=NSImageView()
    let name:NSTextField
    let key:NSTextField
    let transcript:String
    init(_ title:String,_ ordinal:Int,_ content:String) {
        transcript=content
        name=label(title,13,ink,.semibold)
        key=label("⌘\(ordinal)",11,grey)
        super.init(frame:.zero)
        logo.image=asset(title.lowercased(),"svg")
        logo.image?.isTemplate=true
        logo.contentTintColor=ink
        logo.imageScaling = .scaleProportionallyUpOrDown
        key.alignment = .right
        put(logo,name,key,term)
        term.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        term.nativeBackgroundColor = .black
        term.nativeForegroundColor=ink
        term.installColors(ansi)
        term.caretColor = .white
        term.selectedTextBackgroundColor=NSColor.white.withAlphaComponent(0.32)
        term.selectedTextForegroundColor = .white
        term.motionMode = .soft
    }
    required init?(coder:NSCoder){fatalError()}
    func begin() throws {
        try term.setUseMetal(true)
        term.feed(text:transcript)
        term.requestRedraw()
    }
    override func layout(){
        super.layout()
        logo.frame=NSRect(x:22,y:15,width:16,height:16)
        name.frame=NSRect(x:46,y:14,width:170,height:19)
        key.frame=NSRect(x:bounds.width-66,y:16,width:40,height:16)
        let r=NSRect(x:22,y:52,width:max(0,bounds.width-36),height:max(0,bounds.height-61))
        if term.frame != r {term.frame=r}
    }
}
final class Desk:Sheet {
    let mark=NSImageView()
    let brand=label("N E K Y I A",13,ink,.bold)
    let caption=label("Terminal colors",13,grey,.medium)
    let choice=NSSegmentedControl(labels:["Original","NEKYIA"],trackingMode:.selectOne,target:nil,action:nil)
    let help=label("Space   Switch colors       ⌘1 – 3   Focus pane       ⌘0   Grid",12,grey,.medium)
    let sample=label("Sample output  ·  Read only",12,grey)
    let panes=[Pane("Codex",1,Transcripts.codex),Pane("OpenCode",2,Transcripts.openCode),Pane("Pi",3,Transcripts.pi)]
    var focus:Int? = nil
    var unified=true
    init() {
        super.init(frame:.zero)
        wantsLayer=true
        layer?.backgroundColor=NSColor.black.cgColor
        mark.image=asset("Syzygy","png")
        mark.imageScaling = .scaleProportionallyUpOrDown
        sample.alignment = .right
        choice.segmentStyle = .rounded
        choice.setWidth(95,forSegment:0);choice.setWidth(95,forSegment:1)
        choice.selectedSegment=1
        choice.target=self
        choice.action = #selector(change)
        choice.setAccessibilityLabel("Terminal colors")
        put(mark,brand,caption,choice,help,sample)
        for p in panes {addSubview(p);p.term.usesAgentInk=true}
    }
    required init?(coder:NSCoder){fatalError()}
    @objc func change(){setMode(choice.selectedSegment==1)}
    func setMode(_ enabled:Bool) {
        unified=enabled
        choice.selectedSegment=enabled ? 1 : 0
        for p in panes {
            p.term.usesAgentInk=enabled
            p.term.requestRedraw()
        }
    }
    func select(_ index:Int?){
        focus=index
        for (i,p) in panes.enumerated(){p.isHidden=index != nil && index != i}
        needsLayout=true
        needsDisplay=true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(panes[index ?? 0].term)
    }
    override func layout(){
        super.layout()
        let w=bounds.width,h=bounds.height
        mark.frame=NSRect(x:92,y:12,width:32,height:32)
        brand.frame=NSRect(x:131,y:19,width:98,height:19)
        caption.frame=NSRect(x:239,y:19,width:180,height:20)
        choice.frame=NSRect(x:w-226,y:14,width:205,height:29)
        help.frame=NSRect(x:22,y:h-30,width:540,height:20)
        sample.frame=NSRect(x:w-285,y:h-30,width:262,height:20)
        let y:CGFloat=57, area=h-y-41
        let split=floor(w*0.52),mid=floor(area/2)
        if let focus {panes[focus].frame=NSRect(x:0,y:y,width:w,height:area)}
        else{
            panes[0].frame=NSRect(x:0,y:y,width:split,height:area)
            panes[1].frame=NSRect(x:split+1,y:y,width:w-split-1,height:mid)
            panes[2].frame=NSRect(x:split+1,y:y+mid+1,width:w-split-1,height:area-mid-1)
        }
        needsDisplay=true
    }
    override func draw(_ rect:NSRect){
        let w=bounds.width,h=bounds.height,x=floor(w*0.52),y=57+floor((h-98)/2)
        rule(NSRect(x:0,y:56,width:w,height:1));rule(NSRect(x:0,y:h-41,width:w,height:1))
        rule(NSRect(x:222,y:20,width:1,height:16))
        if focus==nil {
            rule(NSRect(x:x,y:57,width:1,height:h-98))
            rule(NSRect(x:x,y:y,width:w-x,height:1))
            let point=NSBezierPath()
            point.move(to:NSPoint(x:x+0.5,y:y-5))
            for i in 1...8 {
                let r:CGFloat = i%2==0 ? 5:1.12, θ=CGFloat(i)*CGFloat.pi/4
                point.line(to:NSPoint(x:x+0.5+sin(θ)*r,y:y+0.5-cos(θ)*r))
            }
            grey.setFill();point.fill()
        }
    }
}

final class CompareWindow:NSWindow {
    override func sendEvent(_ event:NSEvent){
        if event.type == .keyDown, let desk=contentView as? Desk {
            let mods=event.modifierFlags.intersection([.shift,.control,.command,.option])
            if mods.isEmpty, event.keyCode==49 {
                if !event.isARepeat {desk.setMode(!desk.unified)}
                return
            }
            if mods.isEmpty,event.keyCode==53 {desk.select(nil);return}
            if mods == .command, let ch=event.charactersIgnoringModifiers, let n=Int(ch), (0...3).contains(n) {
                desk.select(n==0 ? nil : n-1);return
            }
        }
        super.sendEvent(event)
    }
}
final class Coordinator:NSObject, NSApplicationDelegate {
    var window:CompareWindow!
    func applicationDidFinishLaunching(_ note:Notification) {
        let menu=NSMenu()
        let main=NSMenu()
        menu.addItem(withTitle:"NEKYIA",action:nil,keyEquivalent:"").submenu=main
        main.addItem(withTitle:"Close",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        main.addItem(withTitle:"Quit",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit=NSMenu()
        menu.addItem(withTitle:"Edit",action:nil,keyEquivalent:"").submenu=edit
        edit.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        NSApp.mainMenu=menu
        let area=NSScreen.main!.visibleFrame
        let frame=NSRect(x:0,y:0,width:min(1340,area.width-44),height:min(850,area.height-46))
        let desk=Desk()
        window=CompareWindow(contentRect:frame,styleMask:[.titled,.resizable,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.title="NEKYIA · Terminal colors"
        window.titlebarAppearsTransparent=true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.minSize=NSSize(width:1040,height:620)
        window.backgroundColor = .black
        window.isReleasedWhenClosed=false
        window.contentView=desk
        window.center()
        window.makeKeyAndOrderFront(nil)
        desk.needsLayout=true
        desk.layoutSubtreeIfNeeded()
        do {for pane in desk.panes {try pane.begin()}} catch {fputs("Metal setup failed: \(error)\n",stderr);exit(1)}
        window.makeFirstResponder(desk.panes[0].term)
        if CommandLine.arguments.contains("--check") {
            Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(350))
                let state=desk.panes.map{$0.term.terminalContentSnapshot(region:.all)}
                guard state.allSatisfy({$0 != nil}),desk.panes.allSatisfy({$0.term.isUsingMetalRenderer}) else {exit(1)}
                for mode in [false,true,false,true] {
                    desk.setMode(mode)
                    try? await Task.sleep(for:.milliseconds(100))
                    guard desk.panes.map({$0.term.terminalContentSnapshot(region:.all)}) == state else {exit(2)}
                }
                print("Three Metal terminals, four toggles, identical content and cursor positions")
                desk.select(2);desk.select(nil)
                NSApp.terminate(nil)
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
}
let coordinator=Coordinator()
let app=NSApplication.shared
app.appearance=NSAppearance(named:.darkAqua)
app.setActivationPolicy(.regular)
app.delegate=coordinator
app.run()
