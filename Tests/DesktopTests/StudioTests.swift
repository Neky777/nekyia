import Foundation
import Testing
@testable import Desktop

struct StudioTests {
    let frame = CGSize(width:1240,height:795)
    let ids = (0..<6).map { _ in UUID() }

    @Test func importUsesOnlyPinsAndPreservesGrid() {
        var board = Board(ids)
        board.place(ids[1],at:.bottom,of:ids[4])
        board.place(ids[5],at:.left,of:ids[0])
        let old = NamedDesk(id:UUID(),name:"Main",board:board,pins:ids)
        let doc = CanvasDocument.migrate(old,viewport:frame)
        #expect(doc.valid)
        #expect(doc.space.tiles.count == 1)
        #expect(doc.space.tiles[0].board == board)
        board.hide(ids[0])
        board.hide(ids[3])
        board.expand(ids[2])
        let zoomed = NamedDesk(id:UUID(),name:"Focus",board:board,pins:ids)
        let next = CanvasDocument.migrate(zoomed,viewport:frame)
        #expect(next.valid && next.space.tiles.count == 1)
        #expect(Set(next.space.members) == Set(ids))
        #expect(zoomed.board.hidden.count == 2 && zoomed.board.zoom == ids[2])
        let empty = NamedDesk(id:UUID(),name:"Empty",board:Board(),pins:[])
        #expect(CanvasDocument.migrate(empty,viewport:frame).space.tiles.isEmpty)
    }
    @Test func retainsGoodCopyAcrossCorruption() throws {
        let suite = "art.nekyia.desk.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName:suite))
        defer {defaults.removePersistentDomain(forName:suite)}
        var before = CanvasDocument(CanvasSpace(pins:ids))
        before.tools[ids[0]] = CanvasObject(kind:.editor,project:UUID(),path:"Sources/Studio.swift")
        before.tools[ids[1]] = CanvasObject(kind:.web,project:UUID())
        before.write("A",defaults:defaults)
        var after = before
        after.enabled = false
        after.space.camera = CanvasCamera(center:CGPoint(x:103.25,y:375),scale:0.44)
        after.write("A",defaults:defaults)
        #expect(CanvasDocument.read("A",defaults:defaults) == after)
        #expect(CanvasDocument.read("B",defaults:defaults) == nil)
        defaults.set(Data("bad data".utf8),forKey:"A")
        #expect(CanvasDocument.read("A",defaults:defaults) == before)
        var invalid = before
        invalid.space.tiles.append(invalid.space.tiles[0])
        invalid.write("A",defaults:defaults)
        #expect(CanvasDocument.read("A",defaults:defaults) == before)
    }
    @Test func filtersInvalidData() {
        let p = UUID()
        for path in ["", "a//b", ".", "a/../b", "/escape","\n", "script/./config"] {
            #expect(!CanvasObject(kind:.editor,project:p,path:path).valid)
        }
        var doc = CanvasDocument(CanvasSpace(pins:ids))
        doc.space.camera.scale = 0
        #expect(!doc.valid)
        doc.space.camera.scale = 1
        doc.tools[UUID()] = CanvasObject(kind:.git,project:p)
        #expect(!doc.valid)
        doc.tools = [:]
        doc.space.tiles[0].rect.origin.x = .infinity
        #expect(!doc.valid)
    }
    @Test func undoKeepsMembershipAndViewport() {
        var history = CanvasHistory()
        var space = CanvasSpace(pins:Array(ids.prefix(4)))
        space.selection = Set(space.tiles.map(\.id))
        let before = space
        space.group(focus:ids[1])
        history.record(before,space)
        space.sync(pins:Array(ids.dropFirst()),workers:[])
        space.camera.center.x = 400
        let undo = history.restore(&space,forward:false)
        #expect(undo && Set(space.members) == Set(ids.dropFirst()))
        #expect(space.tiles.count == 5 && space.camera.center.x == 400)
        let redo = history.restore(&space,forward:true)
        #expect(redo && Set(space.members) == Set(ids.dropFirst()))
        #expect(space.tiles.count == 3 && space.camera.center.x == 400)
        #expect(CanvasDocument(space).valid)
    }
    @Test func workersOutsideTheViewportHaveOneMarkerPerEdge() {
        var space = CanvasSpace(pins:[ids[0]])
        space.camera = space.fitted(in:frame)
        let baseline = space
        let workers = Array(ids.dropFirst())
        space.sync(pins:[ids[0]],workers:workers.map {($0,ids[0])})
        #expect(space.camera == baseline.camera && space.tiles.first == baseline.tiles.first)
        space.camera.center.x -= 5000
        let marks = space.edges(in:frame,workers:workers,new:[ids[2]])
        #expect(marks.count == 1 && marks.first?.target == ids[2])
        space.camera = space.fitted(in:frame)
        #expect(space.edges(in:frame,workers:workers,new:[]).isEmpty)
        space.sync(pins:[ids[0]],workers:[])
        #expect(space.tiles == baseline.tiles)
    }
    @Test func manyArrivalsKeepLiveWindowsAndSelection() {
        let pins = (0..<20).map { _ in UUID() }
        var space = CanvasSpace(pins:[pins[0]])
        space.selection = [space.tiles[0].id]
        let selected = space.selection
        for i in 1...20 {
            space.sync(pins:Array(pins.prefix(i)),workers:[])
            #expect(space.selection == selected && space.members.count == i)
            #expect(CanvasDocument(space).valid)
            let newest = space.tiles[i-1].rect
            #expect(space.tiles.dropLast().allSatisfy { !$0.rect.intersects(newest) })
        }
        space.selection = Set(space.tiles.map(\.id))
        space.group(focus:pins.last)
        #expect(CanvasDocument(space).valid && space.tiles.count == 1)
        space.ungroup()
        #expect(CanvasDocument(space).valid && space.tiles.count == 20)
    }
}
