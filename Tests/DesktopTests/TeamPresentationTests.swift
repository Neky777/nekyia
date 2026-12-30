import Foundation
import Testing
@testable import Desktop

@Test func teamTaskSelectionSurvivesRefreshAndMissingLinks() throws {
    let data = #"""
    [
      {"id":"old","profile":"pi","status":"done","blocker":"limit","replacement":"new","resourceAt":90},
      {"id":"new","profile":"codex","status":"running","title":"Fix tests"},
      {"id":"help","profile":"pi","status":"idle","title":"Review\nchanges","blocker":"access","resourceAt":91},
      {"id":"check","profile":"pi","status":"done","outcome":{"checks":[{"name":"test","status":"failed"}]}}
    ]
    """#
    let rows = try JSONDecoder().decode([TeamReport].self,from:Data(data.utf8))
    let tasks = rows.sorted { $0.taskRank < $1.taskRank }
    #expect(tasks.map(\.id) == ["help","new","old","check"])
    #expect(tasks[0].taskLabel.contains("Pi  ·  Review changes"))
    #expect(tasks[0].blockerRequest(now:100) == "resources")
    #expect(!tasks[2].needsHelp && tasks[2].blockerRequest(now:100) == nil)
    #expect(tasks[3].taskLabel.contains(L("Ошибка проверки", "Check failed")))
    #expect(TeamReport.taskIndex(in:tasks,requested:nil) == 0)
    #expect(TeamReport.taskIndex(in:tasks,requested:"new") == 1)
    #expect(TeamReport.taskIndex(in:tasks,requested:"missing") == nil)
    #expect(TeamReport.taskIndex(in:[],requested:nil) == nil)
}

@Test func teamPlanSeparatesBlockedStepsFromWaitingDependencies() {
    let plan = TeamPlan(revision:2,title:"Release",steps:[
        .init(id:"test",title:"Test",status:.pending,job:nil,checkpoints:0),
        .init(id:"build",title:"Build",status:.running,job:"new",checkpoints:1),
        .init(id:"sign",title:"Sign",status:.blocked,job:nil,checkpoints:1)
    ],ready:[],blocked:["test","sign"],running:["build"],interrupted:[],done:[])
    #expect(plan.waitingCount == 1 && plan.blockedCount == 1)
    #expect(plan.selection(nil)?.id == "sign")
    #expect(plan.selection("build")?.id == "build")
}

@Test func terminalHintsAreAdvisoryAndAlertsFollowTransitionsOnly() throws {
    let id = String(repeating:"a",count:24)
    func read(_ hint:String, _ status:String = "running") throws -> TeamReport {
        let data = Data(#"""
        {"id":"\#(id)","profile":"pi","status":"\#(status)","interactive":true,
         "terminal":"A16E0000-AAAA-AAAA-AAAA-AAAAAAAAAAAA","terminalHint":\#(hint),"hintAt":91,"started":80}
        """#.utf8)
        return try JSONDecoder().decode(TeamReport.self,from:data)
    }
    let login = try read("\"login\"")
    let setup = try read("\"setup\"")
    let quiet = try read("\"quiet\"")
    #expect(login.needsHelp && login.running && login.inspectTerminal && login.blocker == nil)
    #expect(login.blockerRequest(now:100) == nil)
    #expect(login.taskLabel.contains(WorkerHint.login.label))
    #expect(quiet.running && quiet.stateLabel == WorkerHint.quiet.label)
    for job in [try read("123"), try read("\"untrusted\""), try read("\"login\"","done")] {
        #expect(job.hint == nil && !job.needsHelp && !job.inspectTerminal)
    }
    var alerts = TeamAlerts()
    let blank = try read("null")
    #expect(alerts.observe([blank],baseline:true,now:90).isEmpty)
    #expect(alerts.observe([setup],baseline:false,now:91).map(\.kind) == [.setup])
    #expect(alerts.observe([login],baseline:false,now:92).map(\.kind) == [.login])
    #expect(alerts.observe([login],baseline:false,now:93).isEmpty)
    #expect(alerts.observe([blank],baseline:false,now:94).isEmpty)
    #expect(alerts.observe([quiet],baseline:false,now:400).map(\.kind) == [.quiet])
    #expect(alerts.observe([quiet],baseline:true,now:410).isEmpty)
}

@Test func oneRequestUsesTheHelpActionWithoutRepeatingItsBlockerOrCompletion() throws {
    let id = String(repeating:"b",count:24)
    func job(_ blocked:Bool, resource:Int = 102) throws -> TeamReport {
        var raw:[String:Any] = ["id":id,"profile":"agentastic","status":"idle","started":101,"helpAt":102,"repliedAt":102]
        if blocked { raw["blocker"] = "other"; raw["resourceAt"] = resource }
        return try JSONDecoder().decode(TeamReport.self,from:JSONSerialization.data(withJSONObject:raw))
    }
    let help = TeamAlert(job:id,kind:.help)
    for remote in [false,true] {
        for blocked in [false,true] {
            var alerts = TeamAlerts()
            _ = alerts.observe([],baseline:true,now:100,remote:remote)
            let first = try job(blocked)
            let notices = alerts.observe([first],baseline:false,now:102,help:remote ? [] : [help],remote:remote)
            #expect(notices == [help])
            #expect(alerts.observe([first],baseline:false,now:103,remote:remote).isEmpty)
            let later = try job(true,resource:104)
            #expect(alerts.observe([later],baseline:false,now:104,remote:remote).map(\.kind) == [.blocked])
        }
    }
}
