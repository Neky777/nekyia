import CoreGraphics
import Foundation
import Testing
import WorkspaceKit
@testable import Desktop

private let size = CGSize(width: 1280, height: 812)
private let bottom = CGPoint(x: 170, y: size.height - 1)

@Test func sevenPanesKeepWidthsOtherHeightsAndFocus() throws {
    let ids = (0..<7).map { _ in UUID() }
    var board = Board(ids)
    board.select(ids[1])
    board.resize(.column(1), point: CGPoint(x: 491, y: 0), size: size)
    board.resize(.row(2, 1), point: CGPoint(x: 0, y: 202), size: size)
    let before = board.geometry
    let edge = board.resize(.row(0, 1), point: bottom, size: size)
    #expect(edge == .bottom)
    #expect(board.geometry.rowsPerColumn == [1, 3, 3])
    #expect(board.geometry.x == before.x)
    #expect(board.geometry.y[2] == before.y[2])
    #expect(board.geometry.y[1] == Geometry.evenCuts(3))
    #expect(board.visible == [ids[0], ids[2], ids[3], ids[1], ids[4], ids[5], ids[6]])
    #expect(board.focus == ids[1])
    #expect(board.frames(size)[0].1.height == size.height)
    #expect(board.valid)
    let restored = try JSONDecoder().decode(Board.self, from: JSONEncoder().encode(board))
    #expect(restored == board && restored.valid)
    board.arrange(ids)
    #expect(board.order == ids && board.geometry == Geometry(count: 7))
}

@Test func topEdgeAndMultipleEvictedRows() {
    let ids = (0..<6).map { _ in UUID() }
    var board = Board(ids)
    board.resize(.row(0, 1), point: .zero, size: size)
    #expect(board.visible == [ids[1], ids[0], ids[2], ids[3], ids[4], ids[5]])
    #expect(board.geometry.rowsPerColumn == [1, 3, 2])
    #expect(board.valid)

    // Two windows displaced from the last column must both land on the left.
    var seven = Board(ids + [UUID()])
    let last = seven.visible[6]
    seven.resize(.row(2, 1), point: bottom, size: size)
    #expect(seven.geometry.rowsPerColumn == [3, 3, 1])
    #expect(seven.visible == [ids[0], ids[1], last, ids[2], ids[3], ids[5], ids[4]])
    #expect(seven.valid)
}

@Test func edgeBandAndHysteresis() {
    let original = Board((0..<7).map { _ in UUID() })
    for (distance, retaining, snapped) in [(90, true, false), (44, false, false), (44, true, true), (20, false, true)] {
        var board = original
        let edge = board.resize(.row(0, 1), point: CGPoint(x: 200, y: size.height - CGFloat(distance)),
                                size: size, retaining: retaining ? .bottom : nil)
        #expect((edge == .bottom) == snapped)
        #expect((board.order != original.order) == snapped)
        #expect(board.valid)
    }
    var narrow = original
    narrow.resize(.column(1), point: bottom, size: size)
    #expect(narrow.visible == original.visible && narrow.geometry.y == original.geometry.y)
}

@Test func onlyTheActiveBoardMoves() throws {
    var w = Workspace()
    let project = w.include(Project(URL(fileURLWithPath: "/tmp/desk-resize"), color: 0))
    for _ in 1..<8 { _ = w.addTerminal(project) }
    let source = w.projects[0].board
    for id in source.visible { w.pin(id) }
    let hidden = source.order[1]
    w.edit(.personal) { board in
        board.hide(hidden)
        board.resize(.row(0, 1), point: bottom, size: size)
    }
    #expect(w.personal.hidden == [hidden] && w.personal.order[1] == hidden)
    #expect(w.personal.geometry.rowsPerColumn == [1, 3, 3])
    #expect(w.project(project)?.board == source)
    #expect(w.valid)
    let saved = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(w))
    #expect(saved.valid && saved.personal == w.personal)
    w.edit(.personal) { board in
        board.expand(source.order[0])
        let expanded = board
        board.resize(.row(1, 1), point: bottom, size: size)
        #expect(board == expanded)
    }
}

@Test func allDividersKeepDisjointPanesAndValidGrids() {
    for count in 3...Board.capacity {
        let original = Board((0..<count).map { _ in UUID() })
        for viewport in [size, CGSize(width: 689, height: 530)] {
            for (handle, _) in original.geometry.dividers(size: viewport) {
                guard case .row = handle else { continue }
                for y in [-50, viewport.height + 50] {
                    var board = original
                    board.resize(handle, point: CGPoint(x: 10, y: y), size: viewport)
                    let frames = board.frames(viewport).map(\.1)
                    #expect(board.valid && Set(board.visible) == Set(original.visible))
                    #expect(frames.enumerated().allSatisfy { index, rect in
                        rect.height > 80 && CGRect(origin: .zero, size: viewport).contains(rect) &&
                            !frames.prefix(index).contains(where: { $0.intersects(rect) })
                    })
                }
            }
        }
    }
}
