import AppKit
import WebKit

// Capture immutable inputs on the UI thread. Keep one builder for each
// dashboard so bursts cannot run several full sorts/encodes in parallel.
private actor OverviewEncoder {
    struct Source: Sendable {
        let project:OverviewData.ProjectInfo
        let jobs:[TeamReport]
        let availability:ReportAvailability
        let cards:[OverviewData.Art]
        let unavailable:Set<String>
        let seen:Set<String>
    }
    func encode(_ template:OverviewData, sources:[Source], receipts:[OverviewReceipts.Entry],
                unread:Set<UUID>, now:TimeInterval, previous:OverviewData?) -> (OverviewData,String)? {
        guard !Task.isCancelled else {return nil}
        var data = template
        let byLeader = Dictionary(grouping:receipts,by:\.leader)
        for source in sources {
            guard !Task.isCancelled else {return nil}
            let p = source.project
            let works = source.unavailable.isEmpty ? source.cards : source.cards.filter{!source.unavailable.contains($0.id)}
            data.append(p,jobs:source.jobs,
                        replies:p.leaderID.flatMap{byLeader[$0]} ?? [],
                        unread:p.leaderID.map{unread.contains($0)} ?? false,
                        works:works,seen:source.seen,now:now,availability:source.availability)
        }
        data.finish()
        guard !Task.isCancelled, data != previous, let bytes = try? JSONEncoder().encode(data) else {return nil}
        return (data,String(decoding:bytes,as:UTF8.self))
    }
}

/// The signed, self-contained document has no browsing or file privileges.
/// Only local presentation data enters WebKit. Actions are re-resolved in the current workspace.
@MainActor
final class PrismDashboard: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private weak var host:Host?
    let web:WKWebView
    private let source:String
    private var suspended = false
    private var ready = false
    private var loading = false
    private var current = [UUID:[OverviewData.Art]]()
    private var watchers = [UUID:ArtWatcher]()
    private var directoryWatcher:ArtWatcher?
    private var scan:Task<Void,Never>?
    private var pendingProjects = Set<UUID>()
    private var notification:Task<Void,Never>?
    private let encoder = OverviewEncoder()
    private var publication:Task<Void,Never>?
    private var needsPublication = false
    private var revision:UInt64 = 0
    private var previous:OverviewData?
    private(set) var projectIDs = [UUID]()
    private var visible:Bool { host?.location == .overview && host?.root.overview.dashboard === self }

    private var canRender:Bool { visible && host?.root.overview.canRender == true }

    init?(host:Host) {
        guard let url = Bundle.main.url(forResource:"Overview",withExtension:"html"),
              let html = try? String(contentsOf:url,encoding:.utf8) else {return nil}
        self.source = html
        self.host = host
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        self.web = WKWebView(frame:.zero,configuration:configuration)
        super.init()
        web.underPageBackgroundColor = Quartet.current.theme.screen
        web.setValue(false,forKey:"drawsBackground")
        web.navigationDelegate = self
        configuration.userContentController.add(self,name:"overview")
    }
    func start() {
        guard visible, let host else {return}
        guard canRender else { visibilityChanged(); return }
        if suspended {
            suspended = false
            previous = nil
            if ready { web.evaluateJavaScript("document.documentElement.classList.remove('paused')",completionHandler:nil) }
        }
        if !ready && !loading {
            loading = true
            web.loadHTMLString(source,baseURL:nil)
        }
        // A space change can reuse this same view. Retire the old encoder
        // before waiting for the new space's directories.
        let ids = host.navigationProjects.map(\.id)
        if projectIDs != ids || publication != nil {
            invalidatePublication()
            projectIDs = ids
        }
        scanArt()
    }
    private func cancelUpdates() {
        scan?.cancel()
        scan = nil
        pendingProjects.removeAll()
        invalidatePublication()
        notification?.cancel()
        notification = nil
        watchers.removeAll()
        directoryWatcher = nil
    }
    // No feed updates, directory watches or active bridge while off the desk.
    // An unfinished page cannot be parked because its ready message may be lost.
    func park() -> Bool {
        guard ready, !loading, host?.firstWelcome == false else {return false}
        suspended = true
        cancelUpdates()
        web.evaluateJavaScript("document.documentElement.classList.add('paused')",completionHandler:nil)
        web.configuration.userContentController.removeScriptMessageHandler(forName:"overview")
        web.removeFromSuperview()
        return true
    }
    func resume(for host:Host) -> Bool {
        guard self.host === host, ready, projectIDs == host.navigationProjects.map(\.id) else {return false}
        web.configuration.userContentController.add(self,name:"overview")
        return true
    }
    func stop() {
        cancelUpdates()
        web.configuration.userContentController.removeScriptMessageHandler(forName:"overview")
        web.navigationDelegate = nil
        web.stopLoading()
        web.removeFromSuperview()
    }
    func webView(_ webView:WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank" && !ready ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) {
        invalidatePublication()
        ready = false
        loading = false
        if visible { start() }
    }
    func visibilityChanged() {
        guard visible else { return }
        if canRender {
            if suspended { start() }
        } else if !suspended {
            suspended = true
            cancelUpdates()
            if ready { web.evaluateJavaScript("document.documentElement.classList.add('paused')",completionHandler:nil) }
        }
    }
    func schedule() {
        guard canRender, !suspended, scan == nil, notification == nil else {return}
        notification = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            self.notification = nil
            self.redraw()
        }
    }
    private func changed(_ project:UUID) {
        guard canRender, !suspended else { return }
        pendingProjects.insert(project)
        if scan == nil { scanArt(full:false) }
    }
    private func scanArt(full:Bool = true) {
        guard canRender, !suspended, let host else {return}
        // The scan completion renders the latest feed state too. Do not queue
        // a second pass for updates that arrive while the scan is in flight.
        notification?.cancel()
        notification = nil
        scan?.cancel()
        scan = nil
        guard host.art.available else { redraw(); return }
        let ids = Set(host.navigationProjects.lazy.filter{$0.remote == nil}.map(\.id))
        watchers = watchers.filter{ids.contains($0.key)}
        // A watch follows its inode across a rename. One shared parent
        // watch also catches stores created or replaced after a failed read.
        if ids.isEmpty { directoryWatcher = nil }
        else if directoryWatcher == nil || directoryWatcher?.displaced == true {
            directoryWatcher = try? ArtWatcher(root:host.art.storeDirectory) { [weak self] in
                guard let self, self.canRender, !self.suspended else { return }
                self.pendingProjects.formUnion(self.projectIDs)
                if self.scan == nil { self.scanArt(full:false) }
            }
        }
        // Retry projects without a directory watch, including newly created stores.
        let sources = ids.compactMap { id -> (UUID,ArtStore)? in
            guard full || pendingProjects.contains(id) || watchers[id] == nil || current[id] == nil else { return nil }
            return (id,host.art.store(id))
        }
        pendingProjects.removeAll(keepingCapacity:true)
        scan = Task.detached(priority:.utility) { [weak self] in
            var works = [UUID:ArtStore.OverviewListing]()
            for (id,store) in sources {
                guard !Task.isCancelled else { return }
                if let listing = try? store.overviewListing() { works[id] = listing }
            }
            await self?.finishScan(works,sources:sources,ids:ids)
        }
    }
    private func finishScan(_ works:[UUID:ArtStore.OverviewListing],sources:[(UUID,ArtStore)],ids:Set<UUID>) {
        guard !Task.isCancelled else {return}
        scan = nil
        guard canRender, !suspended else {return}
        for id in current.keys where !ids.contains(id) { current[id] = nil }
        for (id,store) in sources {
            current[id] = works[id]?.entries
            // A temporary access error clears the cards, but the existing
            // descriptor can still tell us when the directory becomes private
            // again. A later successful scan verifies its identity below.
            if watchers[id]?.displaced == true { watchers[id] = nil }
            guard let listing = works[id] else { continue }
            if watchers[id]?.watches(listing) != true {
                watchers[id] = try? ArtWatcher(root:store.root,after:listing) { [weak self] in self?.changed(id) }
            }
        }
        redraw()
        // Keep changes delivered while another directory was being read.
        if !pendingProjects.isEmpty { scanArt(full:false) }
    }
    func redraw() {
        publish(allowRetry:true)
    }
    private func publish(allowRetry:Bool) {
        guard canRender, !suspended, scan == nil, ready, let host else {return}
        // Allow the in-flight snapshot to finish even if updates arrive faster
        // than it can encode. Capture fresh inputs once for the entire burst.
        guard publication == nil else { needsPublication = true; return }
        let now = Date().timeIntervalSince1970
        web.underPageBackgroundColor = Quartet.current.theme.screen
        let data = OverviewData(name:host.overviewName,english:PrismLanguage.isEnglish,
                                motion:PrismMotion.enabled,mono:Prism.monospaced,welcome:host.firstWelcome,
                                theme:Quartet.current.theme.rawValue)
        let sources = host.navigationProjects.map { p in
            let feed = host.feeds[p.id]
            return OverviewEncoder.Source(project:.init(p),jobs:feed?.jobs ?? [],
                availability:feed?.availability ?? ReportAvailability(phase:.disconnected),
                cards:current[p.id] ?? [],unavailable:host.art.unavailable(p.id),seen:host.art.seenCards(p.id))
        }
        let receipts = host.overviewReceipts.history
        let unread = host.unreadReplies
        revision &+= 1
        publication = Task { [weak self,encoder,previous,revision] in
            guard !Task.isCancelled else {return}
            let result = await encoder.encode(data,sources:sources,receipts:receipts,unread:unread,now:now,previous:previous)
            guard !Task.isCancelled, let self, revision == self.revision else { return }
            guard let (snapshot,json) = result, self.ready, !self.suspended, self.canRender else {
                self.finishPublication()
                return
            }
            // Keep the slot occupied until WebKit actually consumes the
            // update. A slow page can retain at most one delivery at a time.
            self.web.callAsyncJavaScript("await window.updateOverview(JSON.parse(snapshot))",
                                         arguments:["snapshot":json],in:nil,in:.page) { [weak self] result in
                guard let self, revision == self.revision else {return}
                switch result {
                case .success:
                    self.previous = snapshot
                    self.finishPublication()
                case .failure:
                    self.previous = nil
                    self.finishPublication(retry:allowRetry)
                }
            }
        }
    }
    private func finishPublication(retry:Bool = false) {
        publication = nil
        let newer = needsPublication
        needsPublication = false
        if newer || retry { publish(allowRetry:newer) }
    }
    private func invalidatePublication() {
        publication?.cancel()
        publication = nil
        needsPublication = false
        revision &+= 1
        previous = nil
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let host,visible,message.webView === web,message.frameInfo.isMainFrame,
              let body = message.body as? [String:String],let action=body["action"] else {return}
        if action == "ready" && !ready {
            loading = false
            ready = true
            if suspended {
                web.evaluateJavaScript("document.documentElement.classList.add('paused')",completionHandler:nil)
            } else { redraw() }
            return
        }
        guard ready, canRender, !suspended, host.window.attachedSheet == nil else {return}
        if action == "name", let raw=body["value"],raw.utf8.count<512 {
            let name=OverviewData.clean(raw)
            host.overviewName=name
            host.firstWelcome=false
            if !host.testing {UserDefaults.standard.set(name,forKey:"Prism.displayName")}
            redraw()
            return
        }
        if action == "new" { host.newProject();return }
        if action == "openFolder" { host.openFolder();return }
        guard let key=body["id"],let id=UUID(uuidString:key),let p=host.workspace.project(id) else {return}
        switch action {
        case "reconnect":
            guard p.teamLeaderID != nil, !host.examples,
                  (host.feeds[id]?.availability.phase ?? .disconnected) == .disconnected else { return }
            host.connectReports(id)
        case "reports","messages","resources":
            guard p.station == nil, !host.examples, host.window.attachedSheet == nil, let key = body["job"],
                  let feed = host.feeds[id], feed.availability.phase == .current,
                  let job = feed.jobs.first(where: { $0.id == key }) else {return}
            if action == "reports" {
                if job.inspectTerminal {
                    host.navigate(to:.worker(id,key))
                    return
                }
                host.teamSettings(id)
                host.teamPanel?.showReports(job:key)
            } else {
                let messages = action == "messages"
                guard (messages ? (job.messageAt ?? job.helpAt) : job.resourceAt) != nil else {return}
                host.window.beginSheet(AgentInboxPanel(host:host, projectID:id, section:messages ? 2 : 1))
            }
        case "reply":
            guard let leader=p.leaderID,p.sessions.contains(where:{$0.id==leader}) else {return}
            host.show(.project(id),focus:leader)
        case "project": host.show(.project(id))
        case "art":
            guard host.art.available,p.remote == nil,let card=body["card"],ArtStore.validID(card),
                  current[id]?.contains(where:{$0.id==card}) == true else {return}
            let open = p.sessions.first{host.windows[$0.id]?.available == true}
            guard let target=open?.id ?? p.board.focus ?? p.sessions.first?.id else {return}
            host.show(.project(id),focus:target)
            if let pane=host.windows[target] { host.art.open(from:pane,id:card) }
        default: break
        }
    }
}
