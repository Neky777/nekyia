import CoreGraphics
import Foundation
import WorkspaceKit
import Testing
@testable import Desktop

private let base = URL(fileURLWithPath: "/tmp/desk-fixture", isDirectory: true)

@Test func handleAndSessionStayIndependent() throws {
    var desk = Workspace.examples(in: base)
    let project = desk.projects[0]
    let id = project.sessions[0].id
    let original = project.board
    desk.pin(id)
    desk.pin(id)
    #expect(desk.personal.order.count == 3)
    let other = desk.pins[0]
    desk.edit(.personal) {
        $0.swap(id, other)
        $0.resize(.column(1), point: CGPoint(x: 300, y: 0), size: CGSize(width: 1200, height: 700))
        $0.hide(other)
        $0.expand(id)
    }
    #expect(desk.project(project.id)?.board == original)
    #expect(desk.personal.displayed == [id])
    #expect(desk.valid)
    desk.unpin(id)
    #expect(desk.session(id) != nil)
    #expect(desk.valid)
    desk.exclude(project.id)
    #expect(!desk.personal.order.contains(other))
    #expect(desk.projects.count == 2)
    #expect(desk.valid)
}

@Test func persistedGridRoundTrip() throws {
    var w = Workspace()
    let folder = w.include(Project(base, color: 0))
    #expect(w.include(Project(base, color: 3)) == folder)
    let which = Location.project(folder)
    let added = w.addTerminal(folder)
    let t = try #require(added)
    w.edit(which) { $0.resize(.column(1), point: CGPoint(x: 300, y: 120), size: CGSize(width: 1220, height: 630)) }
    let data = try JSONEncoder().encode(w)
    let restored = try JSONDecoder().decode(Workspace.self, from: data)
    #expect(restored.valid)
    #expect(restored.board(which) == w.board(which))
    #expect(restored.board(which)?.geometry.x[1] != 0.5)
    w.edit(which) { $0.hide(t) }
    let first = w.projects[0].sessions[0].id
    w.removeTerminal(first)
    #expect(w.board(which)?.visible == [t])
    #expect(w.valid)
}

@Test func capacityAndRemoval() {
    var w = Workspace()
    let p = w.include(Project(base, color: 1))
    for _ in 1..<Board.capacity { _ = w.addTerminal(p) }
    #expect(w.addTerminal(p) == nil)
    let ids = w.projects[0].board.order
    for t in ids {
        w.pin(t)
        w.edit(.project(p)) { $0.hide(t) }
        #expect(w.valid)
    }
    w.edit(.project(p)) { $0.arrange(ids) }
    #expect(w.projects[0].board.visible == ids)
    w.exclude(p)
    #expect(w.valid && w.pins.isEmpty)
}
