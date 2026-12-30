import Foundation
import Testing
@testable import Desktop

private func cachedPlanFixture() -> GraphActivityPlan {
    let row = TeamPlan.Row(id:"build",title:"Build",status:.running,job:nil,checkpoints:1)
    let plan = TeamPlan(revision:7,title:"Release",steps:[row],ready:[],blocked:[],running:["build"],
                        interrupted:[],done:[])
    let detail = TeamPlan.Detail(revision:7,step:.init(id:"build",status:.running,deps:[],unmet:[],
                                                        checkpoints:[]))
    return GraphActivityPlan(plan:plan,details:["build":detail])
}

@Test @MainActor func unchangedLocalPlanSkipsRepeatedHelperLoads() throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("nekyia-plan-" + UUID().uuidString,
                                                                      isDirectory:true)
    try manager.createDirectory(at:directory,withIntermediateDirectories:true)
    defer { try? manager.removeItem(at:directory) }
    let file = directory.appendingPathComponent(".plan-v1")
    try Data("{}".utf8).write(to:file)
    try manager.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    let first = try #require(GraphActivity.PlanFileStamp.read(file))
    let project = UUID()
    let reader = GraphActivity.Reader()
    let plan = cachedPlanFixture()
    var loads = 0
    for _ in 0..<25 {
        if reader.shouldLoadPlan(project:project,stamp:first) {
            loads += 1
            reader.rememberPlan(plan,project:project,stamp:first)
        }
    }
    #expect(loads == 1)

    try Data("{\"changed\":true}".utf8).write(to:file,options:.atomic)
    let second = try #require(GraphActivity.PlanFileStamp.read(file))
    #expect(second != first)
    #expect(reader.shouldLoadPlan(project:project,stamp:second))
    reader.rememberPlan(plan,project:project,stamp:second)
    #expect(!reader.shouldLoadPlan(project:project,stamp:second))
    #expect(reader.shouldLoadPlan(project:UUID(),stamp:second))

    reader.forgetLocalPlan(project:project)
    #expect(reader.lastPlan == nil)
    #expect(reader.shouldLoadPlan(project:project,stamp:second))

    reader.rememberPlan(plan,project:project,stamp:nil)
    #expect(reader.shouldLoadPlan(project:project,stamp:nil))
}
