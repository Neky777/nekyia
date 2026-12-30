import AppKit
import Testing
@testable import Desktop

@Test func deskSwipeReservesSystemAndVerticalScrolling() {
    var n = DeskNavigation()
    func send(_ dx:CGFloat,_ dy:CGFloat,_ phase:NSEvent.Phase,_ count:Int = 2,
              _ momentum:NSEvent.Phase = [],_ eligible:Bool = true) -> DeskNavigation.Result {
        n.scroll(dx:dx,dy:dy,phase:phase,momentum:momentum,precise:true,contacts:count,eligible:eligible,width:1000)
    }
    #expect(send(-150,2,.began,4) == .pass)
    #expect(send(-30,0,.changed) == .pass)
    #expect(send(-150,0,.began,3) == .pass)
    #expect(send(-150,2,.began,2,[],false) == .pass)
    #expect(send(0,12,.began) == .pass)
    #expect(send(-200,1,.changed) == .pass)
    #expect(send(-130,2,.began) == .track(-0.2))
    #expect(send(0,0,.ended,0) == .settle(1))
    #expect(send(-290,0,[],0,.changed) == .consume)
    #expect(send(130,2,.began) == .track(0.2))
    #expect(send(0,0,.ended,0) == .settle(-1))
    #expect(send(130,2,.began) == .track(0.2))
    #expect(send(0,0,.cancelled,0) == .settle(0))
    #expect(send(65,0,.began) == .track(0.1))
    #expect(send(0,0,.ended,0) == .settle(0))
    #expect(send(65,0,.began) == .track(0.1))
    #expect(send(90,0,.changed,4) == .settle(0))
    #expect(send(0,0,.ended,0) == .pass)
    func scale(_ d:CGFloat,phase:NSEvent.Phase,contacts:Int,showing:Bool) -> Bool {
        n.scale(d,phase:phase,contacts:contacts,showing:showing)
    }
    #expect(!scale(-0.3,phase:.began,contacts:4,showing:false))
    #expect(!scale(-0.08,phase:.began,contacts:2,showing:false))
    #expect(scale(-0.05,phase:.changed,contacts:2,showing:false))
    #expect(!scale(0.3,phase:.changed,contacts:2,showing:true))
    #expect(scale(0.3,phase:.began,contacts:2,showing:true))
}

@Test func restoringSplitGroupsKeepsBothSetsOfHiddenPanes() {
    let ids = (0..<5).map { _ in UUID() }
    var first = Board(Array(ids.prefix(2)))
    var second = Board(Array(ids.dropFirst(2)))
    first.hide(ids[1])
    second.hide(ids[3])
    second.hide(ids[4])
    first.join(second, along:.columns)
    #expect(first.validGrid)
    #expect(first.visible == [ids[0],ids[2]])
    #expect(first.hidden == [ids[1],ids[3],ids[4]])
    #expect(first.frames(CGSize(width:900,height:720)).map { $0.0 } == [ids[0],ids[2]])
    first.select(ids[4])
    #expect(first.focus == ids[4] && first.visible == [ids[0],ids[2],ids[4]] && first.validGrid)
    first.join(Board(),along:.columns)
    #expect(first.validGrid)
}

@Test func preservingDeskSequenceAndPins() throws {
    var w = Workspace()
    let p = Project(URL(fileURLWithPath:"/tmp/prism-desk-pin"),color:0)
    _ = w.include(p)
    let id = p.sessions[0].id
    w.pin(id)
    let a = w.desk.id
    w.newDesk("B",copy:false)
    let b = w.desk.id
    w.newDesk("C",copy:false)
    let c = w.desk.id
    w.switchDesk(a)
    w.switchDesk(b)
    #expect(w.orderedDesks.map(\.id) == [a,b,c])
    let ok = w.transferPin(id,from:a,to:c)
    #expect(ok && w.desk.id == b && w.pins.isEmpty)
    #expect(w.orderedDesks.map(\.pins) == [[],[],[id]])
    w.reorderDesk(c,to:a)
    let saved = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(w))
    #expect(saved.valid && saved.orderedDesks.map(\.id) == [c,a,b])
    #expect(saved.projects.first?.board == p.board)
}

@Test func migrateOldMixedGridAndKeepFocus() throws {
    let ids = (0..<6).map{_ in UUID()}
    let size = CGSize(width:1310,height:790)
    var board = Board(Array(ids.prefix(3)))
    board.place(ids[1],at:.top,of:ids[0])
    var group = CanvasTile(CGRect(origin:.zero,size:size),ids:board.order)
    group.board = board
    var space = CanvasSpace()
    space.tiles = [group]
    space.selection = [group.id]
    var doc = CanvasDocument(space)
    doc.gridID = group.id
    let desk = NamedDesk(id:UUID(),name:"Original",board:board,pins:board.order)
    doc.prepareGrid(desk,viewport:size)
    #expect(doc.space.tiles.first?.board == board && doc.valid)
    doc.space.tiles.append(CanvasTile(CGRect(x:1600,y:0,width:400,height:400),ids:[ids[3]]))
    doc.tools[ids[3]] = CanvasObject(kind:.web,project:UUID())
    doc.prepareGrid(desk,viewport:size)
    #expect(doc.valid && doc.space.tiles.count == 1 && doc.space.members.count == 4)
    doc.space.syncGrid(pins:Array(ids.prefix(4)),workers:[(ids[4],ids[0]),(ids[5],ids[0])])
    #expect(doc.valid && doc.space.tiles.first?.board.focus == ids[1])
    #expect(Set(doc.space.members) == Set(ids))
    let unchanged = doc
    doc.prepareGrid(desk,viewport:size)
    #expect(doc == unchanged)
}

@Test func toolsAndWorkersDoNotTruncateFullDesk() {
    let ids = (0..<34).map { _ in UUID() }
    var space = CanvasSpace()
    space.syncGrid(pins:Array(ids.prefix(20)),workers:[])
    space.syncGrid(pins:ids,workers:[])
    #expect(space.members.count == 34 && CanvasDocument(space).valid)
    #expect(space.tiles.first?.board.frames(CGSize(width:1400,height:880)).count == ids.count)
    space.syncGrid(pins:[ids[1]],workers:[])
    #expect(space.members == [ids[1]] && CanvasDocument(space).valid)
}

@Test func deskGestureSettingsRoundTrip() throws {
    let key = "art.nekyia.tests." + UUID().uuidString
    let settings = try #require(UserDefaults(suiteName:key))
    defer {settings.removePersistentDomain(forName:key)}
    var options = WorkspacePreferences.load(settings)
    #expect(options.deskOptionSwipe && options.deskBarSwipe && options.deskPinch && options.threeFingerMove)
    options.deskOptionSwipe = false
    options.deskBarSwipe = false
    options.deskPinch = false
    options.threeFingerMove = false
    options.save(settings)
    #expect(WorkspacePreferences.load(settings) == options)
}

@Test func restoreOptionalDeskCopy() throws {
    guard let path = ProcessInfo.processInfo.environment["PRISM41_LAYOUT_COPY"] else {return}
    var document = try JSONDecoder().decode(CanvasDocument.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
    let before = try #require(document.space.tiles.first?.board)
    let desk = NamedDesk(id:UUID(),name:"Migration",board:before,pins:before.order)
    document.prepareGrid(desk,viewport:CGSize(width:1320,height:800))
    document.space.syncGrid(pins:desk.pins,workers:[])
    let read = try JSONDecoder().decode(CanvasDocument.self,from:JSONEncoder().encode(document))
    #expect(read.valid && read.space.tiles.count == 1 && read.space.tiles[0].board == before)
}
