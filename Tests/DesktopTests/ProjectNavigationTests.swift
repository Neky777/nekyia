import Foundation
import Testing
@testable import Desktop

private func projectList() -> Workspace {
    var result = Workspace()
    for name in ["Nekyia 10","Nekyia 2","Orbit","Atlas"] {
        _ = result.include(Project(URL(fileURLWithPath:"/tmp/\(name)"),color:0))
    }
    return result
}

@Test func existingListsSortWithoutChangingTerminalIdentity() throws {
    var desk = projectList()
    let persisted = try JSONEncoder().encode(desk)
    #expect(!String(decoding:persisted,as:UTF8.self).contains("lastOpened"))
    desk = try JSONDecoder().decode(Workspace.self,from:persisted)
    let keys = desk.projects.map(\.id)
    let projectBoards = desk.projects.map(\.board)
    let term = desk.projects[2].sessions[0].id
    desk.pin(term)
    let personal = desk.personal
    #expect(desk.orderedProjects.map(\.id) == keys)
    let time = Date(timeIntervalSinceReferenceDate:1000)
    desk.openedProject(keys[3],at:time)
    desk.openedProject(keys[2],at:time.addingTimeInterval(5))
    #expect(desk.orderedProjects.map(\.id) == [keys[2],keys[3],keys[0],keys[1]])
    desk.toggleProjectPin(keys[0],at:time)
    desk.toggleProjectPin(keys[1],at:time.addingTimeInterval(1))
    desk.openedProject(keys[0],at:time.addingTimeInterval(10))
    #expect(desk.orderedProjects.map(\.id) == [keys[1],keys[0],keys[2],keys[3]])
    desk.projectSort = .name
    let restored = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(desk))
    #expect(restored.orderedProjects.map(\.id) == [keys[1],keys[0],keys[3],keys[2]])
    #expect(restored.projectSort == .name)
    #expect(restored.projects.map(\.board) == projectBoards)
    #expect(restored.personal == personal && restored.pins == [term])
    desk.toggleProjectPin(keys[0])
    desk.toggleProjectPin(keys[1])
    #expect(desk.orderedProjects.map(\.id) == [keys[3],keys[1],keys[0],keys[2]])
    desk.projectSort = .newest
    #expect(desk.orderedProjects.map(\.id) == Array(keys.reversed()))
    desk.projectSort = .original
    #expect(desk.orderedProjects.map(\.id) == keys)
    desk.toggleProjectPin(keys[0])
    desk.exclude(keys[0])
    #expect(!desk.orderedProjects.contains { $0.id == keys[0] } && desk.valid)
}

@Test func equalPinDatesRespectTheSelectedOrderWithoutMovingProjects() {
    var desk = projectList()
    let keys = desk.projects.map(\.id)
    let stamp = Date(timeIntervalSinceReferenceDate: 2_000)
    for id in keys { desk.openedProject(id, at: stamp) }
    desk.toggleProjectPin(keys[3], at: stamp)
    desk.toggleProjectPin(keys[0], at: stamp)
    for sort: ProjectSort in [.newest, .name, .recent, .original] {
        desk.projectSort = sort
        let expected = sort == .newest ? [3, 0, 2, 1] : [0, 3, 1, 2]
        #expect(desk.orderedProjects.map(\.id) == expected.map { keys[$0] })
        #expect(desk.projects.map(\.id) == keys)
    }
}

@Test func searchMatchesAgentsPathsAndMultipleWordsWithoutDroppingDuplicates() {
    let a = UUID(), b = UUID(), c = UUID()
    let entries = [
        QuickResult(.project(a),"Orbit 2","~/Work/Orbit 2","pin"),
        QuickResult(.session(b),"Разработка","Codex · Orbit","terminal",extra:"оркестратор"),
        QuickResult(.session(c),"Разработка","Pi · Atlas","pi"),
        QuickResult(.project(c),"Orbit","~/Work/Orbit","chevron.right")
    ]
    #expect(QuickResult.matches("  ",in:entries).count == entries.count)
    #expect(QuickResult.matches("Orbit",in:entries).map(\.target) == [.project(c),.project(a),.session(b)])
    #expect(QuickResult.matches("ОРКЕстр",in:entries).map(\.target) == [.session(b)])
    #expect(QuickResult.matches(" разРАБ    pi ",in:entries).map(\.target) == [.session(c)])
    #expect(QuickResult.matches("разработка",in:entries).map(\.target) == [.session(b),.session(c)])
    #expect(QuickResult.matches("work/",in:entries).count == 2)
    #expect(QuickResult.matches("orbit Xyz",in:entries).isEmpty)
}

@Test func quickOpenPreservesUnicodeRankingAndAllWorkerTargets() {
    let id = UUID()
    let workers = (0..<400).map {
        QuickResult(.worker(id,String($0)),"Сборка","東京 · Cafe","terminal")
    }
    let entries = workers + [
        QuickResult(.openFolder,"Открыть Café","","folder"),
        QuickResult(.project(id),"Café 👩‍💻","","pin"),
        QuickResult(.session(id),"Cafe\u{301}","","terminal")
    ]
    let targets = workers.map(\.target)
    let ranked: [QuickResult.Target] = [.session(id),.project(id),.openFolder] + targets
    #expect(QuickResult.matches("CAFÉ",in:entries).map(\.target) == ranked)
    #expect(QuickResult.matches("👩‍💻",in:entries).map(\.target) == [.project(id)])
    #expect(QuickResult.matches("東京\tсборка",in:entries).map(\.target) == targets)
}

@Test func adaptiveWorkerLayoutKeepsAllFiveInViewAndScrollsAtTheLimit() {
    for size in [CGSize(width:694,height:538),CGSize(width:1094,height:748),CGSize(width:1286,height:822)] {
        for count in 1...5 {
            let width = round(WorkerGridLayout.suggestedWidth(count:count,desk:size))
            let grid = WorkerGridLayout(count:count,size:CGSize(width:width,height:size.height),live:true,prism:true)
            #expect(grid.rows * grid.columns >= count)
            #expect(CGFloat(grid.rows)*grid.pitch-8 <= size.height+0.01)
            #expect(grid.pitch >= 146 && size.width-width >= 230)
        }
    }
    let narrow = CGSize(width:265,height:550)
    let many = WorkerGridLayout(count:20,size:narrow,live:true,prism:true)
    #expect(many.columns == 1 && many.rows == 20 && many.pitch >= 146)
    let original = WorkerGridLayout(count:5,size:narrow,live:true,prism:false)
    #expect(original.pitch == 296)
}

@Test @MainActor func commandsStaySearchableWithManyProjectsAndBothInputLanguages() {
    let projects = (0..<80).map { _ in QuickResult(.project(UUID()), "install login", "Folder", "folder") }
    let commands = SettingsSection.allCases.map(\.paletteEntry)
    let all = projects + commands
    #expect(QuickResult.matches(">", in: all).map(\.target) == commands.map(\.target))
    #expect(QuickResult.matches("install login", in: all).first?.target == projects.first?.target)
    for (query, section) in [(" > install login ", SettingsSection.agents),
                             (">установить агента", .agents), ("MCP skills", .extensions),
                             ("клавиш", .keys), ("keyboard shortcuts", .keys),
                             ("theme", .appearance), ("SSH host", .servers),
                             ("remote phone", .remote), ("browser links", .browser),
                             ("лимиты", .statistics), ("terminal font", .terminal)] {
        #expect(QuickResult.matches(query, in: all).first?.target == .settingsPage(section))
    }
    #expect(QuickResult.matches("> folder", in: all).isEmpty)
}
