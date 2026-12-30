import AppKit

// A local fixture for trying both worker policies without configuring a
// model. The real team bridge, holder, report feed and worker view run here.
@MainActor
final class CanvasWorkerFixture {
    private var bridge:Process?
    private var pipe:Pipe?
    private var count = 0
    func spawn(_ lab:CanvasLab) throws {
        let host = lab.host
        guard isCanvasLab || isStudioCheck,host.testing,let helper = Host.teamHelper,
              let project = host.workspace.project(lab.testProject) else { throw SessionSocket.Issue.unavailable }
        let dir = host.runtime.reports(project.id)
        let fm = FileManager.default
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        if host.feeds[project.id] == nil { host.feeds[project.id] = WorkerFeed(project.id,host:host) }
        guard host.feeds[project.id] != nil else { throw SessionSocket.Issue.unavailable }
        if bridge?.isRunning != true {
            let tool = host.exampleRoot.appendingPathComponent("canvas-shell")
            let fixture = #"""
            #!/bin/sh
            printf '\n  Исполнитель  /  локальный zsh\n\n'
            export HISTFILE=/dev/null
            export PROMPT='  › '
            exec /bin/zsh -f
            """#
            try fixture.write(to:tool,atomically:true,encoding:.utf8)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:tool.path)
            let config:[String:Any] = ["state":dir.path,"root":project.path,"isolated":false,
                "profiles":["pi":tool.path],"roster":["lead":[:],"slots":[["kind":"pi","options":[:],"quantity":5]]]]
            let input = Pipe(), process = Process()
            process.executableURL = helper
            process.arguments = ["stdio",String(decoding:try JSONSerialization.data(withJSONObject:config),as:UTF8.self)]
            process.environment = host.runtime.environment
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            bridge = process
            pipe = input
        }
        guard (host.feeds[project.id]?.jobs.filter(\.live).count ?? 0) < 5 else {
            throw ProjectCreation.Issue("В примере можно открыть пять исполнителей одновременно.")
        }
        count += 1
        let request:[String:Any] = ["id":count,"method":"tools/call","params":["name":"spawn_agent",
            "arguments":["profile":"pi","title":"Исполнитель \(count) · zsh","task":"offline"]]]
        var data = try JSONSerialization.data(withJSONObject:request)
        data.append(10)
        try pipe?.fileHandleForWriting.write(contentsOf:data)
    }
    func stop(_ host:Host,project:UUID) {
        guard isCanvasLab || isStudioCheck,bridge != nil else { return }
        let dir = host.runtime.reports(project)
        for row in TeamReport.recent(dir) where row.live { try? row.stop(in:dir) }
        try? pipe?.fileHandleForWriting.close()
        pipe = nil
        bridge = nil
    }
}
