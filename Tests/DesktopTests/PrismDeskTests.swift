import Foundation
import Testing
import WorkspaceKit
@testable import Desktop

@Test func namedDesksShareOnlySessionIdentities() throws {
    let a=Project(URL(fileURLWithPath:"/tmp/a"),color:0,sessions:[Session("A"),Session("A2")])
    let b=Project(URL(fileURLWithPath:"/tmp/b"),color:1)
    let x=a.sessions[1].id, y=b.sessions[0].id
    var w=Workspace()
    _=w.include(a)
    _=w.include(b)
    w.pin(x)
    w.pin(y)
    w.edit(.personal) { board in
        board.swap(x,y)
        board.resize(.column(1),point:CGPoint(x:337,y:0),size:CGSize(width:1000,height:660))
    }
    let original=w.desk
    w=try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(w))
    #expect(w.desks == [original])
    let made=w.newDesk("Sprint",copy:true)
    #expect(made && w.desk.board == original.board)
    let copy=w.desk.id
    w.unpin(x)
    w.newDesk("Empty",copy:false)
    #expect(w.pins.isEmpty)
    let renamed=w.renameDesk(" sprint ")
    #expect(!renamed)
    w.toggleDeskPin(a.sessions[0].id,on:copy)
    w.switchDesk(original.id)
    #expect(w.desk == original)
    w.removeTerminal(x)
    w.exclude(b.id)
    let saved=try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(w))
    #expect(saved.valid)
    #expect(saved.desks.allSatisfy{ !$0.pins.contains(x) && !$0.pins.contains(y) })
    w.deleteDesk()
    w.deleteDesk()
    let final=w.deleteDesk()
    #expect(!final && w.session(a.sessions[0].id) != nil)
}

@Test func workerGridResizesBothAxesAndSwapsWithoutChangingTheProject() throws {
    let main=UUID(), pi=UUID(), pi2=UUID()
    let base=Board([main])
    var live=Board(displayed:base,workers:[pi,pi2])
    let size=CGSize(width:1340,height:801)
    #expect(live.validGrid && live.geometry.rowsPerColumn == [1,2])
    live.resize(.row(1,1),point:CGPoint(x:1090,y:275),size:size)
    live.resize(.column(1),point:CGPoint(x:585,y:411),size:size)
    let frames=live.frames(size)
    #expect(frames[1].1.height < frames[2].1.height && frames[0].1.width < frames[1].1.width)
    live.swap(pi,main)
    live.swap(pi2,main)
    #expect(live.order == [pi,pi2,main] && live.validGrid)
    #expect(base.order == [main] && base.valid)
    let loaded=try JSONDecoder().decode(Board.self,from:JSONEncoder().encode(live))
    #expect(loaded == live)
    let expanded=Board(displayed:base,workers:(0..<20).map{_ in UUID()})
    #expect(expanded.validGrid && !expanded.valid && expanded.order.count == 21)
}

@Test func pairedHandoffPreservesDesksAndRejectsStaleResponses() throws {
    let old=StationLink(target:"dev@work",project:"p_123",session:"s_456",path:"/repo",name:"demo",identity:"100")
    let next=StationLink(target:"dev@work",project:"p_123",session:"s_789",path:"/repo",name:"demo",identity:"101",mode:"develop")
    var w=Workspace()
    let project=old.makeProject(title:"Demo",color:0)
    _=w.include(project)
    let id=try #require(project.leaderID)
    w.pin(id)
    w.newDesk("Second",copy:true)
    var bad=next
    bad.mode="unknown"
    let invalid=w.replaceStation(old,with:bad)
    let first=w.replaceStation(old,with:next)
    let second=w.replaceStation(old,with:next)
    #expect(invalid == nil && first == project.id && second == nil)
    #expect(w.valid && w.desks.allSatisfy{ $0.pins == [id] })
    #expect(w.owner(id)?.station?.permission == .develop && old.permission == .coordinate)
}
