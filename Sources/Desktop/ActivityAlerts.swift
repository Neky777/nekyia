import AppKit
import UserNotifications

extension Host: UNUserNotificationCenterDelegate {
    var allowsAgentBanners: Bool { usesDashboard && !testing && options.agentBanners }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if usesDashboard && !testing { UNUserNotificationCenter.current().delegate = self }
    }

    func agentDidChange(_ pane:SessionView, from old:AgentActivity) {
        guard windows[pane.id] === pane else { return }
        root.refreshReplyDots(self)
        if pane.activity == .working || (pane.activity == .idle && old == .working) {
            suggestNames(for:pane.id)
        }
        if old == .waiting { clearAgentBanner(pane.id,state:.waiting) }
        if pane.activity == .waiting || pane.activity == .reply { mobile?.alert(session:pane.id) }
        if pane.activity == .waiting { agentBanner(pane.id,state:.waiting) }
    }

    func agentBanner(_ id:UUID, state:AgentActivity) {
        guard allowsAgentBanners, !examples, let p = workspace.owner(id),
              let s = workspace.session(id),
              AgentActivity.banner(for:state,leader:p.leaderID == id,enabled:options.agentBanners,
                                   background:!NSApp.isActive || window.isMiniaturized) else { return }
        let content = UNMutableNotificationContent()
        content.title = s.kind.title
        content.body = state == .waiting ? L("Нужен твой ответ","Waiting for your input") :
            L("Ответ оркестратора готов","Orchestrator reply ready")
        // No transcript, command text, task title, working directory or second sound.
        content.userInfo = ["session":id.uuidString]
        let request = UNNotificationRequest(identifier:bannerID(id,state),content:content,trigger:nil)
        UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
    }

    func teamBanners(_ events:[TeamAlert], in project:UUID) {
        guard !events.isEmpty, allowsAgentBanners, !examples, !stopped,
              !NSApp.isActive || window.isMiniaturized else { return }
        for event in events {
            let content = UNMutableNotificationContent()
            content.title = L("Команда NEKYIA","NEKYIA Team")
            content.body = event.kind.body
            content.userInfo = ["project":project.uuidString,"job":event.job,"event":event.kind.rawValue]
            let key = "prism.team.\(project.uuidString).\(event.job).\(event.kind.rawValue)"
            let request = UNNotificationRequest(identifier:key,content:content,trigger:nil)
            UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
        }
    }
    private func bannerID(_ id:UUID,_ state:AgentActivity) -> String {
        "prism.\(state.rawValue).\(id.uuidString)"
    }
    func clearAgentBanner(_ id:UUID,state:AgentActivity) {
        guard allowsAgentBanners else {return}
        let ids = [bannerID(id,state)]
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:ids)
        center.removeDeliveredNotifications(withIdentifiers:ids)
    }

    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,
        didReceive response:UNNotificationResponse,withCompletionHandler completionHandler:@escaping ()->Void) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let info = response.notification.request.content.userInfo as? [String:String]
        else { completionHandler(); return }
        DispatchQueue.main.async { [weak self] in
            defer { completionHandler() }
            if let session = info["session"], let id = UUID(uuidString:session) {
                self?.revealActivity(id)
            } else if let raw = info["project"], let id = UUID(uuidString:raw),
                      let job = info["job"], TeamAlert.validID(job),
                      let event = info["event"], let kind = TeamAlert.Kind(rawValue:event) {
                self?.revealTeamAlert(TeamAlert(job:job,kind:kind),in:id)
            }
        }
    }

    private func revealTeamAlert(_ event:TeamAlert, in id:UUID) {
        guard let window, window.attachedSheet == nil, !examples, !stopped,
              let project = workspace.project(id), project.validStation, project.leaderID != nil else {return}
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if let hint = event.kind.hint, let feed = feeds[id], feed.availability.phase == .current,
           feed.jobs.contains(where: { $0.id == event.job && $0.hint == hint && $0.inspectTerminal }) {
            navigate(to:.worker(id,event.job))
        } else if let section = event.kind.inboxSection {
            window.beginSheet(AgentInboxPanel(host:self,projectID:id,section:section))
        } else if project.station != nil {
            // Station team settings open the pool editor, not a report list.
            show(.project(id))
            if let feed = feeds[id], feed.jobs.contains(where:{ $0.id == event.job }) {
                root.workers.prefer(event.job)
                feed.setHidden(false,job:event.job)
            }
        } else {
            teamSettings(id)
            teamPanel?.showReports(job:event.job)
        }
    }

    func revealActivity(_ id:UUID) {
        guard let window, window.attachedSheet == nil, !examples,
              let project = workspace.owner(id) else {return}
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        show(.project(project.id),focus:id)
    }

    func nextActivity() {
        var items = [(UUID,AgentActivity)]()
        for p in workspace.projects {
            let running = feeds[p.id]?.jobs.contains(where:\.running) == true
            for session in p.sessions {
                let lead = p.leaderID == session.id
                let badge = AgentActivity.badge(windows[session.id]?.activity ?? .idle,
                    runningTeam:lead && running,unread:lead && unreadReplies.contains(session.id))
                if badge != .idle {items.append((session.id,badge))}
            }
        }
        if let id = AgentActivity.next(items,after:current.focus) { revealActivity(id) }
    }
}

extension SettingsPanel {
    func setAgentBanners(_ enabled:Bool, host:Host) {
        guard !host.testing, host.usesDashboard else { refreshOptions(); return }
        let center = UNUserNotificationCenter.current()
        if !enabled {
            host.options.agentBanners = false
            host.saveOptions()
            center.removeAllDeliveredNotifications()
            return
        }
        agentAlerts.isEnabled = false
        Task { @MainActor [weak self,weak host] in
            let ok = (try? await center.requestAuthorization(options:[.alert])) == true
            guard let host else {return}
            host.options.agentBanners = ok
            host.saveOptions()
            self?.agentAlerts.isEnabled = true
            if !ok && self?.isVisible == true {
                host.info(L("Разреши уведомления NEKYIA в системных настройках macOS.",
                            "Allow NEKYIA in System Settings → Notifications."))
            }
        }
    }
}
