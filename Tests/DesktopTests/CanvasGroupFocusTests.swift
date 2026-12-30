import Foundation
import Testing
@testable import Desktop

@Test func wideGroupUsesNativeLayoutWithoutTouchingWorldGeometry() throws {
    let ids = (0..<4).map { _ in UUID() }
    let size = CGSize(width: 1280, height: 820)
    var space = CanvasSpace()
    let group = CanvasTile(CGRect(x: -580, y: 130, width: 2820, height: 1260), ids: Array(ids.prefix(3)))
    space.tiles = [group, CanvasTile(CGRect(x: 3000, y: 120, width: 800, height: 600), ids: [ids[3]])]
    space.camera = CanvasCamera(center: group.rect.centerPoint, scale: 0.49)
    space.selection = [group.id]
    let original = space
    #expect(space.shouldOpen(group.id, scale: 0.51, in: size))
    #expect(!space.shouldOpen(group.id, scale: 0.28, in: size))
    #expect(!space.shouldOpen(space.tiles[1].id, scale: 2, in: size))
    #expect(space.group(at: CGPoint(x: 500, y: 400), in: size) == group.id)
    let grid = space.presenting(group.id, in: size)
    #expect(grid.camera.scale == 1)
    #expect(grid.tiles.count == 1 && grid.members == group.board.order)
    #expect(grid.frame(grid.tiles[0], in: size) == CGRect(origin: .zero, size: size))
    #expect(grid.cellFrames(in: size) == Dictionary(uniqueKeysWithValues: group.board.frames(size)))
    #expect(space == original && space.presenting(nil, in: size) == original)
    var doc = CanvasDocument(space)
    doc.gridID = group.id
    let saved = try JSONDecoder().decode(CanvasDocument.self, from: JSONEncoder().encode(doc))
    #expect(saved.valid && saved == doc)
    doc.space.remove(ids[0])
    doc.space.remove(ids[1])
    #expect(!doc.valid)
    #expect(doc.space.presenting(group.id, in: size) == doc.space)
}

@Test func groupSpreadNeedsFiveDistinctContactsAndCleanRelease() {
    let fingers = (0..<6).map { _ in NSObject() }
    let group = UUID()
    func hand(_ radius: CGFloat, _ count: Int = 5) -> [NSObject: CGPoint] {
        Dictionary(uniqueKeysWithValues: (0..<count).map { i in
            let angle = CGFloat(i) * 2 * .pi / 5
            return (fingers[i], CGPoint(x: 0.5 + cos(angle)*radius, y: 0.5 + sin(angle)*radius))
        })
    }
    var spread = GroupSpread()
    for n in [2,3,4,5,6] {
        #expect(spread.update(hand(0.12,n), over: group, cancelled: false) == nil)
        #expect(spread.update(hand(0.25,n), over: group, cancelled: false) == nil)
        #expect(spread.update([:], over: nil, cancelled: false) == (n == 5 ? group : nil))
        #expect(!spread.tracking)
    }
    for cancelled in [true,false] {
        _ = spread.update(hand(0.12), over: group, cancelled: false)
        _ = spread.update(hand(cancelled ? 0.25 : 0.13), over: group, cancelled: false)
        #expect(spread.update([:], over: nil, cancelled: cancelled) == nil)
    }
}
