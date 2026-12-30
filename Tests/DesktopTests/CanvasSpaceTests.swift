import CoreGraphics
import Foundation
import Testing
@testable import Desktop

@Test func canvasZoomKeepsThePointUnderTheCursor() {
    let size = CGSize(width:1200,height:800)
    let mouse = CGPoint(x:174,y:380)
    let start = CanvasCamera(center:CGPoint(x:730,y:-1170),scale:0.21)
    let anchor = start.world(mouse,in:size)
    let end = start.zoom(to:0.77,around:mouse,in:size)
    for t:CGFloat in [0,0.1,0.4,0.79,1] {
        let p = start.towards(end,t).point(anchor,in:size)
        #expect(abs(p.x-mouse.x)<0.00001)
        #expect(abs(p.y-mouse.y)<0.00001)
    }
    #expect(start.zoom(to:.nan,around:mouse,in:size) == start)
    #expect(start.zoom(to:0,around:mouse,in:size).scale > 0)
    #expect(start.zoom(to:10,around:mouse,in:size).scale == 2)
}

@Test func canvasNeverShowsUnpinnedProjects() {
    let ids = (0..<3).map { _ in UUID() }
    var desk = CanvasSpace(pins:ids)
    let initial = desk.tiles
    let extra = UUID()
    desk.sync(pins:ids+[extra],workers:[])
    #expect(desk.tiles.starts(with:initial))
    #expect(desk.members == ids+[extra])
    desk.sync(pins:ids,workers:[])
    #expect(desk.tiles == initial)
    desk.sync(pins:[],workers:[])
    #expect(desk.tiles.isEmpty)
}

@Test func canvasMarqueeAndGroupingDoNotMutateProjects() {
    let a = Project(URL(fileURLWithPath:"/tmp/A"),color:0,sessions:[Session("a"),Session("b")])
    let b = Project(URL(fileURLWithPath:"/tmp/B"),color:1)
    let ids = a.board.order+b.board.order
    var desk = CanvasSpace(pins:ids)
    let size = CGSize(width:1312,height:748)
    desk.camera = desk.fitted(in:size,limit:0.7)
    #expect(desk.camera.scale == 0.7)
    desk.selection = desk.marquee(CGRect(origin:.zero,size:size),in:size)
    #expect(desk.selection.count == 3)
    let reverse = CGRect(x:size.width,y:size.height,width:-size.width,height:-size.height).standardized
    #expect(desk.marquee(reverse,in:size) == desk.selection)
    desk.group(focus:ids[1])
    #expect(desk.tiles.count == 1)
    #expect(desk.tiles.first?.board.focus == ids[1])
    let tile = desk.tiles[0]
    desk.edit(tile.id) { $0.board.place(ids[1],at:.bottom,of:ids[0]) }
    #expect(desk.tiles[0].board.validGrid)
    desk.pullOut(ids[1],at:.zero)
    #expect(desk.tiles.count == 2)
    desk.selection = Set(desk.tiles.map(\.id))
    desk.ungroup()
    #expect(desk.tiles.count == 3)
    #expect(Set(desk.members) == Set(ids))
    #expect(desk.members.count == ids.count)
    #expect(a.board.order == Array(ids.prefix(2)) && b.board.order == [ids[2]])
}

@Test func canvasOverlapResizeAndFrontToBackHitTests() {
    var desk = CanvasSpace(pins:[UUID(),UUID()])
    let size = CGSize(width:1320,height:748)
    let a = desk.tiles[0], b = desk.tiles[1]
    desk.selection = [b.id]
    desk.moveSelected(CGPoint(x:-800,y:0),snap:false)
    let p = desk.camera.point(CGPoint(x:300,y:170),in:size)
    #expect(desk.hit(p,in:size)?.id == b.id)
    desk.selection = [a.id]
    desk.raiseSelection()
    #expect(desk.hit(p,in:size)?.id == a.id)
    let edge:CanvasEdges = [.left,.top]
    let r = edge.resize(a.rect,delta:CGPoint(x:5000,y:5000),minimum:a.minimum)
    #expect(r.width >= a.minimum.width && r.height >= a.minimum.height)
    #expect(r.maxX == a.rect.maxX && r.maxY == a.rect.maxY)
}

@Test func canvasWorkerModeAndExplicitChoicesAreIndependentOfSlots() {
    let a = UUID(), b = UUID(), project = UUID(), first = UUID(), next = UUID()
    var choices = CanvasWorkers()
    #expect(!choices.includes(first,project:project,desk:a,automatic:true,leaderPinned:false))
    #expect(!choices.includes(first,project:project,desk:a,automatic:false,leaderPinned:true))
    #expect(choices.includes(first,project:project,desk:a,automatic:true,leaderPinned:true))
    choices.set(true,worker:first,project:project,desk:a)
    #expect(choices.includes(first,project:project,desk:a,automatic:false,leaderPinned:false))
    #expect(!choices.includes(first,project:project,desk:b,automatic:false,leaderPinned:false))
    choices.set(false,worker:first,project:project,desk:a)
    #expect(!choices.includes(first,project:project,desk:a,automatic:true,leaderPinned:true))
    #expect(choices.includes(next,project:project,desk:a,automatic:true,leaderPinned:true))
    choices.reconcile(project:project,live:[next])
    #expect(!choices.hasPin(project,desk:a))
}

@Test func canvasAutomaticWorkersAppearNextToLeaderWithoutReflow() {
    let leader = UUID(), worker = UUID(), peer = UUID()
    var desk = CanvasSpace(pins:[leader,peer])
    let saved = desk.tiles
    desk.sync(pins:[leader,peer],workers:[(worker,leader)])
    #expect(desk.tiles.starts(with:saved))
    let area = desk.owner(worker)!.rect
    #expect(!saved.contains { $0.rect.intersects(area) })
    desk.sync(pins:[leader,peer],workers:[])
    #expect(desk.tiles == saved)
}

@Test func deskCanContainOnlyManuallyPinnedWorkers() {
    let workers = [UUID(),UUID()]
    let combined = Board(displayed:Board(),workers:workers)
    #expect(combined.validGrid)
    #expect(combined.displayed == workers)
    #expect(combined.focus == workers.first)
}

@Test func canvasPolicyPreferencesRoundTrip() {
    let name = "art.nekyia.test.\(UUID())"
    let prefs = UserDefaults(suiteName:name)!
    defer { prefs.removePersistentDomain(forName:name) }
    #expect(WorkspacePreferences.load(prefs).automaticWorkers)
    var saved = WorkspacePreferences.load(prefs)
    saved.automaticWorkers = false
    saved.save(prefs)
    #expect(!WorkspacePreferences.load(prefs).automaticWorkers)
}
