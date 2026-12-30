import AppKit
import Testing
@testable import Desktop

struct QuartetTests {
    @Test @MainActor func fourWayCrossingAndHitBox() throws {
        let size = CGSize(width:1000,height:720)
        func grid(_ count:Int) -> Board { Board((0..<count).map {_ in UUID()}) }
        for n in 1...3 {
            #expect(PrismChrome.crossings(grid(n).dividers(size)).isEmpty)
        }
        let cuts = grid(4).dividers(size)
        let joints = PrismChrome.crossings(cuts)
        #expect(joints.count == 1)
        let joint = try #require(joints.first)
        let mark = PrismChrome.star(at:joint.center).bounds
        #expect(mark.size == CGSize(width:6,height:6))
        #expect(joint.hitBox.contains(mark))
        var shifted = grid(4)
        shifted.resizeJoint(joint,delta:CGPoint(x:23,y:41),size:size)
        let newJoint = try #require(PrismChrome.crossings(shifted.dividers(size)).first)
        #expect(newJoint.center.x > joint.center.x)
        #expect(newJoint.center.y > joint.center.y)
        #expect(!Board.joints(grid(3).dividers(size)).isEmpty)
    }

    @Test func numstatHandlesBinaryFilesAndOddNames() throws {
        let stats = try #require(QuartetGit.numstat(Data("2\t3\ta\tb\nc\0-\t-\timage\01\t4\tb\0".utf8)))
        #expect(stats.0 == 3)
        #expect(stats.1 == 7)
        #expect(QuartetGit.numstat(Data("1\t1\tincomplete".utf8)) == nil)
        #expect(QuartetGit.numstat(Data("-\t-\timage\0".utf8)) == nil)
        #expect(QuartetGit.numstat(Data("\(Int.max)\t0\ta\01\t0\tb\0".utf8)) == nil)
    }

    @Test func projectReviewReadsTrackedChangesWithoutMutatingIndex() throws {
        let url = try prismGitTempDirectory()
        defer {try? FileManager.default.removeItem(at:url)}
        try prismGitMakeRepo(url,branch:"quartet")
        let file = url.appendingPathComponent("a.txt")
        try prismGitWrite("one\ntwo\n",to:file)
        try prismGitRun(["add","a.txt"],in:url)
        try prismGitWrite("two\nthree\n",to:file)
        try prismGitWrite("pending\n",to:url.appendingPathComponent("new.txt"))
        let index = url.appendingPathComponent(".git/index")
        let before = try Data(contentsOf:index)
        let summary = try QuartetGit.read(url)
        #expect(summary.branch == "quartet")
        #expect(summary.files == 2)
        #expect(summary.totals?.added == 2)
        #expect(summary.totals?.removed == 1)
        let after = try Data(contentsOf:index)
        #expect(before == after)
    }

    @Test func persistedAppearance() throws {
        let value = Quartet(theme:.midnight,colors:false,dim:23,contrast:7,reduceMotion:true)
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(Quartet.self,from:data) == value)
        #expect(Quartet().theme.screenRGB == 0x0c0c0e)
        #expect(Quartet().contrast == 12)
    }
}
