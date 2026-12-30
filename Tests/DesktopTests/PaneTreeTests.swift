import CoreGraphics
import Foundation
import Testing
import WorkspaceKit
@testable import Desktop

private let viewport = CGSize(width:1240,height:820)

@Test func paneDragZonesAreRelativeAndFlipped() {
    let rect = CGRect(x:100,y:80,width:800,height:200)
    for (x,y,zone) in [(500,180,DropZone.center),(101,180,.left),(899,180,.right),
                       (500,81,.top),(500,279,.bottom),(200,81,.top),(899,265,.right)] {
        #expect(DropZone.at(CGPoint(x:x,y:y),in:rect) == zone)
    }
    #expect(DropZone.at(CGPoint(x:99,y:100),in:rect) == nil)
    #expect(DropZone.at(.zero,in:.zero) == nil)
}

@Test func paneDragMovesToEachSideAndSwapsJustSlots() throws {
    let a = UUID(), b = UUID()
    let original = Board([a,b])
    #expect(try JSONDecoder().decode(Board.self,from:JSONEncoder().encode(original)) == original)
    for side in DropZone.allCases {
        var board = original
        board.place(a,at:side,of:b)
        let slots = Dictionary(uniqueKeysWithValues:board.frames(viewport))
        let source = try #require(slots[a]), other = try #require(slots[b])
        #expect(board.valid && board.focus == a && !source.intersects(other))
        switch side {
        case .center: #expect(board.order == [b,a] && board.customTree == nil)
        case .top: #expect(source.maxY+8 == other.minY && source.width == viewport.width)
        case .bottom: #expect(source.minY == other.maxY+8 && other.width == viewport.width)
        case .left: #expect(source.maxX+8 == other.minX && source.height == viewport.height)
        case .right: #expect(source.minX == other.maxX+8 && other.height == viewport.height)
        }
        #expect(try JSONDecoder().decode(Board.self,from:JSONEncoder().encode(board)) == board)
    }
}

@Test func paneDragNestedCutIsLocalResizableAndPersistent() throws {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID(), hidden = UUID()
    var board = Board([a,hidden,b,c,d])
    board.hide(hidden)
    let dBefore = board.frames(viewport).last?.1
    board.place(b,at:.right,of:c)
    let slots = Dictionary(uniqueKeysWithValues:board.frames(viewport))
    #expect(board.order == [a,hidden,c,b,d] && board.valid)
    #expect(slots[a]?.height == viewport.height && slots[d] == dBefore)
    let bRect = try #require(slots[b]), cRect = try #require(slots[c])
    #expect(bRect.minX == cRect.maxX+8 && bRect.minY == cRect.minY)
    let (handle,gap) = try #require(board.dividers(viewport).first { $0.1.height == bRect.height && $0.1.width == 8 })
    board.resize(handle,point:CGPoint(x:gap.midX+31,y:gap.midY),size:viewport)
    let resized = Dictionary(uniqueKeysWithValues:board.frames(viewport))
    #expect(resized[c]?.width == cRect.width+31 && resized[d] == dBefore && resized[a] == slots[a])
    let tree = board.customTree
    board.place(b,at:.center,of:a)
    #expect(board.customTree == tree && board.frames(viewport).first?.0 == b)
    #expect(try JSONDecoder().decode(Board.self,from:JSONEncoder().encode(board)) == board)
    board.expand(b)
    let zoom = board
    board.place(b,at:.top,of:c)
    #expect(board == zoom)
    board.expand(b)
    let prior = board
    board.place(hidden,at:.top,of:a)
    board.place(a,at:.left,of:a)
    board.place(c,at:.top,of:UUID())
    #expect(board == prior)
    board.select(hidden)
    #expect(board.valid && board.frames(viewport).count == 5)
    board.remove(hidden)
    #expect(board.valid && board.customTree == tree)
    board.arrange([a,b,c,d])
    #expect(board.customTree == nil && board.geometry == Geometry(count:4))
}

@Test func paneDragEditsOnlyCurrentDeskAndTemporaryWorkerProjection() throws {
    var workspace = Workspace()
    let owner = workspace.include(Project(URL(fileURLWithPath:"/tmp/desk-placement"),color:0))
    let a = workspace.projects[0].sessions[0].id
    let added = workspace.addTerminal(owner)
    let b = try #require(added)
    workspace.pin(a)
    workspace.pin(b)
    let project = workspace.project(owner)?.board
    workspace.edit(.personal) { $0.place(a,at:.bottom,of:b) }
    let restored = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(workspace))
    #expect(restored.valid && restored.personal == workspace.personal)
    #expect(restored.project(owner)?.board == project)
    let desk = restored.personal
    let worker = UUID()
    var live = Board(displayed:desk,workers:[worker,UUID(),UUID()])
    #expect(live.validGrid && live.frames(viewport)[0].1.height < viewport.height)
    live.place(worker,at:.left,of:a)
    #expect(live.validGrid && live.focus == worker && live.order.count == 5)
    #expect(restored.personal == desk && !desk.order.contains(worker))
}

@Test func paneDragRepeatedSplitsHaveValidFramesAndHitAreas() {
    for count in [3,6,12,20] {
        let ids = (0..<count).map { _ in UUID() }
        var board = Board(ids)
        for i in 0..<(count*2) {
            let source = ids[i%count], target = ids[(i+count/2)%count]
            board.place(source,at:DropZone.allCases[i%5],of:target)
            let seams = board.dividers(viewport)
            #expect(seams.count == count-1 && board.valid && Set(board.order) == Set(ids))
            let seam = seams[i%seams.count]
            board.resize(seam.0,point:CGPoint(x:seam.1.midX-30,y:seam.1.midY+40),size:viewport)
            for size in [viewport, CGSize(width:680,height:535)] {
                let frames = board.frames(size).map(\.1)
                let bounds = CGRect(origin:.zero,size:size)
                #expect(frames.enumerated().allSatisfy { i,rect in
                    !rect.isEmpty && bounds.contains(rect) && !frames.prefix(i).contains { $0.intersects(rect) }
                })
            }
        }
    }
}

@Test func prismJointMovesBothRowsAndRejectsStaleHandles() throws {
    let ids = (0..<4).map { _ in UUID() }
    var board = Board(ids)
    let joints = Board.joints(board.dividers(viewport))
    let joint = try #require(joints.first)
    #expect(joints.count == 1 && joint.handles.count == 3)
    let before = board.frames(viewport).map { $0.1 }
    board.resizeJoint(joint,delta:CGPoint(x:45,y:-30),size:viewport)
    let after = board.frames(viewport).map { $0.1 }
    #expect(board.valid && board.order == ids)
    #expect(after[0].width == before[0].width+45 && after[2].width == before[2].width-45)
    #expect(after[0].height == before[0].height-30 && after[0].height == after[2].height)
    #expect(after[1].minY == after[3].minY && after[1].maxY == viewport.height)
    let resized = board
    board.resizeJoint(joint,delta:CGPoint(x:-9,y:13),size:viewport)
    #expect(board == resized)
}

@Test func prismJointInCustomTreePreservesTopologyAndZoom() throws {
    let a = UUID(), b = UUID(), c = UUID()
    var board = Board([a,b,c])
    board.place(c,at:.bottom,of:a)
    let joint = try #require(Board.joints(board.dividers(viewport)).first)
    #expect(board.customTree != nil && joint.handles.count == 2)
    let before = Dictionary(uniqueKeysWithValues:board.frames(viewport))
    board.resizeJoint(joint,delta:CGPoint(x:-27,y:19),size:viewport)
    let after = Dictionary(uniqueKeysWithValues:board.frames(viewport))
    let first = try #require(before[a])
    #expect(after[a]?.height == first.height+19 && after[a]?.width == first.width-27)
    #expect(after[b]?.height == viewport.height && board.valid)
    let moved = try #require(Board.joints(board.dividers(viewport)).first)
    board.expand(c)
    let expanded = board
    board.resizeJoint(moved,delta:CGPoint(x:33,y:20),size:viewport)
    #expect(board == expanded && Board.joints(board.dividers(viewport)).isEmpty)
}

@Test func prismSkyPreferencesRespectExistingChoices() throws {
    let suite = "Test.Sky." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let initial = WorkspacePreferences.load(defaults)
    #expect(initial.artworkBackground == .stars && initial.comets)
    defaults.set(true,forKey:"MonospacedUI")
    defaults.set(false,forKey:"Art.comets")
    for mode in ArtworkBackground.allCases {
        defaults.set(mode.rawValue,forKey:"Art.background")
        let restored = WorkspacePreferences.load(defaults)
        #expect(restored.artworkBackground == mode && !restored.comets && restored.monospacedUI)
    }
    defaults.set("unknown",forKey:"Art.background")
    #expect(WorkspacePreferences.load(defaults).artworkBackground == .stars)
}
