import Foundation
import Testing
@testable import Desktop

@Suite struct Prism54Tests {
    private func snapshot()->OverviewData {
        OverviewData(name:"Neky",english:true,motion:true,mono:false,welcome:false)
    }
    @Test func receiptsSurviveRestartAndDoNotRepeat() throws {
        let leader=UUID(), token=String(repeating:"a",count:24)
        var journal=OverviewReceipts()
        journal.observe(leader,token:token,baseline:true,at:1)
        #expect(journal.unread.isEmpty)
        journal.observe(leader,token:String(repeating:"b",count:24),baseline:false,at:2)
        #expect(journal.unread.contains(leader))
        journal.read(leader)
        let data=try JSONEncoder().encode(journal)
        var reopened=try JSONDecoder().decode(OverviewReceipts.self,from:data)
        reopened.observe(leader,token:String(repeating:"b",count:24),baseline:true,at:3)
        #expect(reopened.unread.isEmpty)
        reopened.observe(leader,token:token,baseline:true,at:4)
        #expect(reopened.unread == [leader])
        #expect(reopened.history.map(\.time) == [2,4])
        reopened.keep([])
        #expect(reopened == OverviewReceipts())
    }

    @Test func summariesUseOnlyConfirmedFacts() throws {
        let p=Project(URL(fileURLWithPath:"/tmp/Prism"),color:0)
        var data=snapshot()
        let records = #"[{"id":"1","profile":"codex","status":"done","started":200,"finished":250,"report":"private answer","preview":"private terminal"},{"id":"2","profile":"codex","status":"idle","started":300},{"id":"3","profile":"pi","status":"running","started":400},{"id":"4","profile":"pi","status":"done","started":410}]"#
        let jobs=try JSONDecoder().decode([TeamReport].self,from:Data(records.utf8))
        data.append(p,jobs:jobs,replies:[],unread:false,works:[.init(id:"a",time:440),.init(id:"b",time:430)],seen:["a"],now:500)
        data.finish()
        #expect(data.activity.filter(\.complete).count == 1)
        #expect(data.attention.map(\.card) == ["b"])
        #expect(data.activity.first?.card == "a")
        let payload=String(decoding:try JSONEncoder().encode(data),as:UTF8.self)
        #expect(!payload.contains("private"))
        #expect(!payload.contains("/tmp/"))
    }

    @Test func morningSummaryKeepsOnlyReportLinksAndVerifiedTotals() throws {
        let p = Project(URL(fileURLWithPath:"/tmp/Desk"),color:0)
        var data = snapshot()
        let records = #"""
        [
         {"id":"a","profile":"codex","status":"interrupted","started":200,"replacement":"b","report":"private old"},
         {"id":"b","profile":"codex","status":"idle","started":300,"repliedAt":465,"usage":{"input":35,"cached":12,"output":7},"report":"private answer"},
         {"id":"c","profile":"pi","status":"done","messageAt":392,"resourceAt":395,"finished":400,"started":310,"blocker":"limit","preview":"private terminal"},
         {"id":"d","profile":"pi","status":"running","started":410,"usage":{"input":10,"cached":15,"output":2}}
        ]
        """#
        let jobs = try JSONDecoder().decode([TeamReport].self,from:Data(records.utf8))
        data.append(p,jobs:jobs,replies:[],unread:false,works:[],seen:[],now:500)
        data.finish()
        #expect(data.activity.first?.job == "b")
        #expect(data.activity.first?.outcome == "returned")
        #expect(data.activity.compactMap(\.tokens) == [42])
        #expect(data.activity.filter { $0.outcome == "review" }.map(\.action) == ["reports","resources","messages"])
        #expect(data.activity.filter(\.complete).isEmpty)
        #expect(data.activity.first { $0.job == "a" }?.outcome == "other")
        #expect(data.activity.first { $0.job == "d" }?.outcome == "running")
        let json = String(decoding:try JSONEncoder().encode(data),as:UTF8.self)
        #expect(!json.contains("private"))
    }

    @Test func emptyWorkspaceAndProfile() {
        let data=snapshot()
        #expect(data.activity.isEmpty && data.projects.isEmpty && data.attention.isEmpty)
        #expect(OverviewData.clean("\n  Neky\t  ") == "Neky")
        #expect(OverviewData.clean("    ") == "")
        #expect(OverviewData.clean(String(repeating:"Я",count:50)).count == 32)
    }

    @Test func artworkMetadataCannotReadThroughLinks() throws {
        let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store=ArtStore(root:tmp)
        defer {try? FileManager.default.removeItem(at:tmp)}
        try store.prepare()
        let file=tmp.appendingPathComponent(String(repeating:"a",count:32)+".json")
        let link=tmp.appendingPathComponent(String(repeating:"b",count:32)+".json")
        try Data("test".utf8).write(to:file)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        #expect(try store.overviewEntries().map(\.id) == [String(repeating:"a",count:32)])
    }
}
