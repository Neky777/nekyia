import AppKit
import Network
import WebKit

extension Host {
    func exerciseObjects(_ lab:CanvasLab, project:UUID) async throws {
        guard testing && isStudioCheck && examples, let p = workspace.project(project),
              p.url.resolvingSymlinksInPath().path.hasPrefix(exampleRoot.resolvingSymlinksInPath().path+"/") else {
            throw ProjectCreation.Issue("fixture destination")
        }
        func require(_ value:Bool,_ name:String) throws {
            if !value {throw ProjectCreation.Issue(name)}
        }
        func until(_ name:String,_ condition:()->Bool) async throws {
            for _ in 0..<120 {
                root.layoutSubtreeIfNeeded()
                if condition() {return}
                try await Task.sleep(for:.milliseconds(70))
            }
            throw ProjectCreation.Issue(name)
        }
        func git(_ arguments:String...) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath:"/usr/bin/git")
            proc.currentDirectoryURL = p.url
            proc.environment = ["HOME":exampleRoot.path,"GIT_CONFIG_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":"/dev/null",
                                "PATH":"/usr/bin:/bin","LC_ALL":"C"]
            proc.arguments = ["-c","user.name=Fixture","-c","user.email=fixture@localhost"] + arguments
            proc.standardOutput = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
            try require(proc.terminationStatus == 0,"fixture git")
        }
        let name = "Prism.swift"
        let file = p.url.appendingPathComponent(name)
        try git("init","-q")
        let source = "import Foundation\n\nstruct Prism {\n    let version = 38\n}\n"
        try source.write(to:file,atomically:true,encoding:.utf8)
        try git("add","--",name)
        try git("commit","-q","-m","Initial version")
        let updated = source.replacingOccurrences(of:"38",with:"39")
        try updated.write(to:file,atomically:true,encoding:.utf8)
        guard let treeID = lab.openObject(.files,project:project),let tree = lab.panel(treeID) as? PrismFilesPanel else {
            throw ProjectCreation.Issue("file tree")
        }
        tree.onOpen?(name)
        guard let editorID = lab.editingTool,let editor = lab.panel(editorID) as? PrismEditorPanel else {
            throw ProjectCreation.Issue("open editor")
        }
        func textView(_ view:NSView) -> NSTextView? {
            if let t = view as? NSTextView,t.isEditable && t.string == updated {return t}
            for v in view.subviews {if let t = textView(v) {return t}}
            return nil
        }
        try await until("editor load") {textView(editor) != nil}
        guard let text = textView(editor) else {throw ProjectCreation.Issue("missing text")}
        _ = window.makeFirstResponder(text)
        let prefix = "// NEKYIA\n"
        text.insertText(prefix,replacementRange:NSRange(location:0,length:0))
        try await until("editor dirty") {editor.isDirty}
        guard let ruler = text.enclosingScrollView?.verticalRulerView as? PrismLineNumberView else {
            throw ProjectCreation.Issue("editor line ruler")
        }
        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
        try await until("editor last line") { ruler.lineCount == 7 && ruler.currentLine == 7 }
        text.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        try await until("editor first code line") { ruler.currentLine == 2 }
        show(.project(project),animate:false)
        show(.personal,animate:false)
        try require(lab.panel(editorID) === editor && text.string == prefix+updated && editor.isDirty,"detached editor draft")
        lab.selectTool(editorID)
        editor.saveDocument()
        try require(try String(contentsOf:file,encoding:.utf8) == prefix+updated && !editor.isDirty,"save to disk")
        guard let gitID = lab.openObject(.git,project:project),let gitView = lab.panel(gitID) as? PrismGitPanel else {
            throw ProjectCreation.Issue("git pane")
        }
        gitView.refresh()
        lab.halt()
        let ids = [treeID,editorID,gitID]
        let chosen = Set(ids.compactMap {lab.space.owner($0)?.id})
        lab.space.camera = lab.space.fitted(in:lab.bounds.size,only:chosen)
        lab.displaySpace()
        try await until("git diff") {
            gitView.displayedDiff.additions == 2 && gitView.displayedDiff.deletions == 1 && gitView.openPath == name
        }
        guard let commit = gitView.snapshot?.commits.first else {throw ProjectCreation.Issue("no commit")}
        gitView.selectCommit(hash:commit.hash)
        try await until("history") {gitView.displayedDiff.additions == 5 && gitView.displayedDiff.deletions == 0}
        gitView.selectFile(path:name)
        try await until("working changes") {gitView.displayedDiff.additions == 2}
        let review = gitView.review
        gitView.toggleViewedSelected()
        try require(gitView.review != review,"review")
        gitView.openSelectedInEditor()
        try require(lab.editingTool == editorID && lab.objects.count == 3,"same editor reused")
        lab.halt()
        lab.space.camera = lab.space.fitted(in:lab.bounds.size,only:chosen)
        lab.displaySpace()
        try await Task.sleep(for:.milliseconds(120))
        try captureDesk("03-tools")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let listener = try NWListener(using:parameters)
        let queue = DispatchQueue(label:"art.nekyia.studio-test")
        listener.newConnectionHandler = { connection in
            connection.start(queue:queue)
            connection.receive(minimumIncompleteLength:1,maximumLength:8192) { _,_,_,_ in
                let page = "<title>Prism 39</title><style>body{background:#101010;color:white}</style><h1>Prism</h1>"
                let answer = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n" + page
                connection.send(content:Data(answer.utf8),completion:.contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue:queue)
        defer {listener.cancel()}
        try await until("listener") {listener.port != nil}
        guard let web = lab.openBrowser(for:project),let webID = lab.editingTool,
              let port = listener.port,let url = URL(string:"http://127.0.0.1:\(port.rawValue)/") else {
            throw ProjectCreation.Issue("web panel")
        }
        web.canvasRoute?(url)
        try await until("web load") {web.web.title == "Prism 39" && !web.web.isLoading}
        let page = web.web
        web.newTab()
        try require(web.web !== page,"new tab")
        web.select(0)
        try require(web.web === page,"tab restore")
        lab.halt()
        lab.space.selection = chosen.union([lab.space.owner(webID)!.id,lab.space.owner(workspace.pins[0])!.id])
        if !lab.deskMode {lab.group()}
        try require(lab.space.tiles.count == 1 && lab.space.members.count == 7,"mixed group")
        lab.frameSelection()
        try await Task.sleep(for:.milliseconds(280))
        try require(lab.gridID != nil && lab.panel(webID) === web && web.web === page,"mixed native grid")
        let doc = lab.document
        let suite = "art.nekyia.StudioCheck.\(UUID())"
        guard let settings = UserDefaults(suiteName:suite) else {throw ProjectCreation.Issue("defaults")}
        defer {settings.removePersistentDomain(forName:suite)}
        doc.write("fixture",defaults:settings)
        try require(CanvasDocument.read("fixture",defaults:settings) == doc,"restore mixed group")
        show(.project(project),animate:false)
        show(.personal,animate:false)
        try require(lab.panel(webID) === web && web.web === page && lab.space.tiles.count == 1,"web remount")
        try require((lab.deskMode ? lab.gridID != nil : lab.gridID == doc.gridID) && lab.presentation.camera.scale == 1,"mixed grid remount")
        if lab.deskMode {
            let home = workspace.desk.id
            try require(workspace.newDesk("Tools",copy:false),"tools desk")
            let destination = workspace.desk.id
            show(.personal,animate:false)
            try require(lab.transfer(webID,from:home,to:destination),"browser transfer")
            try require(lab.panel(webID) === web && web.web === page && lab.space.members == [webID],"live browser transfer")
            try require(lab.transfer(webID,from:destination,to:home),"return browser")
            lab.goToDesk(home)
            try require(lab.panel(webID) === web && web.web === page,"same browser after round trip")
        } else {lab.leaveGrid(animated:false)}
        lab.undoLayout(forward:false)
        for id in Array(lab.objects.keys) {lab.closeObject(id)}
        try require(lab.objects.isEmpty && lab.space.members.count == 3,"tools cleanup")
        print("File tree, unsaved changes, editor save, Git, WebKit tabs, mixed group and restoration OK")
    }
}
