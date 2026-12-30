import AppKit

extension Host {
    // Runs in an independently identified copy of Preview or Prism.
    // Exercise the normal save, application termination and launch paths.
    func checkLifecycle(_ directory: URL) {
        Task { @MainActor in
            do {
                let file = directory.appendingPathComponent("pid")
                let folder = directory.appendingPathComponent("Sample")
                let first = !FileManager.default.fileExists(atPath: file.path)
                if first {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    style.palette = .mocha
                    style.accent = 0xf59fce
                    style.fontSize = 14
                    style.windowTransparency = 97
                    style.sidebarTransparency = 67
                    style.terminalTransparency = 12
                    style.material = .clear
                    options.scrollback = 10000
                    options.newLocalTab = false
                    options.completionSound = false
                    saveOptions()
                    applyLook()
                    include(folder)
                } else {
                    guard !examples, workspace.projects.count == 1, let project = workspace.projects.first,
                          project.path == folder.resolvingSymlinksInPath().standardizedFileURL.path,
                          style.palette == .mocha, style.accent == 0xf59fce, style.fontSize == 14, style.windowTransparency == 97,
                          style.sidebarTransparency == 67,
                          style.terminalTransparency == 12, style.material == .clear,
                          options.scrollback == 10000, !options.newLocalTab, !options.completionSound else {
                        throw FailureAt("project or preferences")
                    }
                    if isStudioLifecycle {
                        guard location == .personal,let lab = window.canvas,lab.onDesk,
                              lab.space.members == workspace.pins,lab.space.tiles.count == 1,
                              lab.space.camera == CanvasCamera(center:CGPoint(x:112,y:207),scale:0.74),
                              lab.space.tiles[0].rect.origin == CGPoint(x:-134,y:51) else {
                            throw FailureAt("restored desk")
                        }
                        print("Canvas layout, desk and camera restored")
                    } else {show(.project(project.id))}
                }
                guard let id = current.focus, let pane = windows[id] else { throw FailureAt("no pane") }
                @MainActor func waitFor(_ text: String) async throws {
                    for _ in 0..<60 {
                        try await Task.sleep(for: .milliseconds(100))
#if ICHOR
                        if let native = pane.term.native {
                            if native.liveRows.contains(where: { $0.contains(text) }) { return }
                            continue
                        }
#endif
                        if pane.term.terminalStateSnapshot().visibleRows.contains(where: { $0.text.contains(text) }) { return }
                    }
                    throw FailureAt("missing " + text)
                }
                if first {
                    pane.term.send(txt: "token=running; print -- state-$token; (sleep 2; print -- offline-$token) &!\r")
                    try await waitFor("state-running")
                    pane.term.send(txt: "print -- unsent-$token")
                    try await waitFor("unsent-$token")
                    guard pane.shellPid > 0, !pane.reconnected else { throw FailureAt("first start") }
#if ICHOR
                    if isStudioLifecycle {
                        guard usesIchor, let display = pane.mirror, display.visible else { throw FailureAt("local renderer") }
                        guard !pane.term.isUsingMetalRenderer, !pane.term.isUsingRenderLoop else {
                            throw FailureAt("Redundant SwiftTerm renderer on ICHOR launch")
                        }
                        for _ in 0..<20 where !display.presentedFrame {
                            try await Task.sleep(for: .milliseconds(50))
                        }
                        display.mailbox.drain()
                        display.surface.selectAll(nil)
                        guard display.presentedFrame, display.surface.selectedText.contains("unsent-$token") else {
                            throw FailureAt("ICHOR frame or draft")
                        }
                        let responder = window.firstResponder, process = pane.shellPid
                        setIchor(false)
                        guard !display.visible, pane.term.isUsingMetalRenderer,
                              pane.term.agentFooterRows().joined().contains("unsent-$token") else { throw FailureAt("SwiftTerm switch") }
                        setIchor(true)
                        guard display.visible, display.surface.liveRows.joined().contains("unsent-$token"), pane.shellPid == process, window.firstResponder === responder else {
                            throw FailureAt("ICHOR switch")
                        }
                        print("Local ICHOR frame, draft, two switches, focus and PID verified")
                    }
#endif
                    if isStudioLifecycle {
                        guard let lab = window.canvas else {throw FailureAt("no canvas")}
                        workspace.pin(id)
                        show(.personal,focus:id,animate:false)
                        lab.halt()
                        guard lab.space.tiles.count == 1 else {throw FailureAt("missing terminal tile")}
                        lab.space.tiles[0].rect.origin = CGPoint(x:-134,y:51)
                        lab.space.camera = CanvasCamera(center:CGPoint(x:112,y:207),scale:0.74)
                        lab.displaySpace()
                        lab.checkpoint()
                        save()
                    }
                    try String(pane.shellPid).write(to: file, atomically: true, encoding: .utf8)
                    print("First launch ready \(pane.shellPid)")
                    if ProcessInfo.processInfo.environment["NEKYIA_QA_CRASH"] == "1",
                       Bundle.main.bundleIdentifier?.hasPrefix("art.nekyia.lifecycle.") == true {
                        // Bypass window closing, termination hooks and ARC.
                        guard UserDefaults.standard.synchronize() else { throw FailureAt("checkpoint flush") }
                        print("Abrupt exit without app cleanup")
                        fflush(stdout)
                        Darwin._exit(0)
                    }
                } else {
                    try await waitFor("offline-running")
                    let pid = try String(contentsOf: file,encoding: .utf8)
                    guard pane.reconnected, String(pane.shellPid) == pid else { throw FailureAt("wrong PID") }
#if ICHOR
                    if isStudioLifecycle {
                        guard pane.mirror?.visible == true, !pane.term.isUsingMetalRenderer,
                              !pane.term.isUsingRenderLoop else { throw FailureAt("reattached ICHOR") }
                    }
#endif
                    pane.term.send(txt: "-continued\r")
                    try await waitFor("unsent-running-continued")
                    try SessionSocket(id: id).stop()
                    for _ in 0..<50 {
                        if !SessionSocket(id: id).exists && !pane.available { break }
                        try await Task.sleep(for: .milliseconds(70))
                    }
                    guard !SessionSocket(id: id).exists && !pane.available else { throw FailureAt("cleanup") }
                    print("Lifetime verified. PID \(pid), background output, draft, theme, 97/67/12 transparency, stop OK")
                }
                NSApp.terminate(nil)
            } catch {
                fputs("Lifecycle failed \(error)\n",stderr)
                discard(Array(windows.keys))
                exit(1)
            }
        }
    }
}

private struct FailureAt: Error {
    var step: String
    init(_ step: String) { self.step = step }
}
