import Foundation

enum ArtworkBackground:String, CaseIterable {
    case stars, black, grid
}

enum TerminalLinkDestination: String, CaseIterable {
    case nekyia
    case macBrowser
}

struct WorkspacePreferences: Equatable {
    var artworkBackground = ArtworkBackground.stars
    var comets = true
    static let historySizes = [5000, 10000, 20000, 50000, 100000]
    var autoRepository = true
    var completionSound = true
    var agentBanners = false
    var paneTitles = PaneTitles.command
    var monospacedUI = isCanvasLab
    var firstAgent: AgentKind?
    var isolatedWorkers = true
    static let workerKey = "Canvas.automaticWorkers"
    var automaticWorkers = true
    var spreadToUngroup = true
    var deskBarSwipe = true
    var deskOptionSwipe = true
    var deskPinch = true
    var threeFingerMove = true
    var scrollback = 20000
    var browserWidth: CGFloat = 0.56
    var newLocalTab = true
    var localhostLinkDestination = TerminalLinkDestination.nekyia
    var externalLinkDestination = TerminalLinkDestination.macBrowser
    static let localhostLinkKey = "TerminalLinkDestination.localhost"
    static let externalLinkKey = "TerminalLinkDestination.external"

    static func load(_ defaults:UserDefaults) -> Self {
        var result = Self()
        result.autoRepository = defaults.object(forKey:"NewProjectGitHub") as? Bool ?? true
        result.agentBanners = defaults.bool(forKey:"Prism.agentBanners")
        result.completionSound = defaults.object(forKey:"CompletionSound") as? Bool ?? true
        result.paneTitles = PaneTitles(rawValue:defaults.string(forKey:"PaneTitles") ?? "") ?? (isPrism && !isCanvasLab ? .split : .command)
        result.monospacedUI = defaults.object(forKey:"MonospacedUI") as? Bool ?? result.monospacedUI
        result.artworkBackground = ArtworkBackground(rawValue:defaults.string(forKey:"Art.background") ?? "") ?? .stars
        result.comets = defaults.object(forKey:"Art.comets") as? Bool ?? true
        result.firstAgent = AgentKind(rawValue:defaults.string(forKey:"FirstAgent") ?? "")
        result.automaticWorkers = defaults.object(forKey:workerKey) as? Bool ?? true
        result.deskBarSwipe = defaults.object(forKey:"Desk.barSwipe") as? Bool ?? true
        result.deskOptionSwipe = defaults.object(forKey:"Desk.optionSwipe") as? Bool ?? true
        result.deskPinch = defaults.object(forKey:"Desk.pinch") as? Bool ?? true
        result.threeFingerMove = defaults.object(forKey:"Desk.threeFingerMove") as? Bool ?? true
        result.spreadToUngroup = defaults.object(forKey:"Canvas.spreadToUngroup") as? Bool ?? true
        result.isolatedWorkers = defaults.object(forKey:"NewTeamWorktrees") as? Bool ?? result.isolatedWorkers
        let lines = defaults.integer(forKey:"TerminalScrollback")
        if historySizes.contains(lines) { result.scrollback = lines }
        let width = defaults.double(forKey:"BrowserWidth")
        if (0.25...0.80).contains(width) { result.browserWidth = width }
        result.newLocalTab = defaults.object(forKey:"NewLocalTab") as? Bool ?? true
        result.localhostLinkDestination = TerminalLinkDestination(rawValue:defaults.string(forKey:localhostLinkKey) ?? "") ?? .nekyia
        result.externalLinkDestination = TerminalLinkDestination(rawValue:defaults.string(forKey:externalLinkKey) ?? "") ?? .macBrowser
        return result
    }

    func save(_ defaults:UserDefaults) {
        defaults.set(autoRepository,forKey:"NewProjectGitHub")
        defaults.set(completionSound,forKey:"CompletionSound")
        defaults.set(agentBanners,forKey:"Prism.agentBanners")
        defaults.set(automaticWorkers,forKey:Self.workerKey)
        defaults.set(deskBarSwipe,forKey:"Desk.barSwipe")
        defaults.set(deskOptionSwipe,forKey:"Desk.optionSwipe")
        defaults.set(deskPinch,forKey:"Desk.pinch")
        defaults.set(threeFingerMove,forKey:"Desk.threeFingerMove")
        if isPrism {
            defaults.set(spreadToUngroup,forKey:"Canvas.spreadToUngroup")
            defaults.set(paneTitles.rawValue,forKey:"PaneTitles")
            defaults.set(monospacedUI,forKey:"MonospacedUI")
            defaults.set(artworkBackground.rawValue,forKey:"Art.background")
            defaults.set(comets,forKey:"Art.comets")
        }
        defaults.set(firstAgent?.rawValue,forKey:"FirstAgent")
        defaults.set(isolatedWorkers,forKey:"NewTeamWorktrees")
        defaults.set(scrollback,forKey:"TerminalScrollback")
        defaults.set(Double(browserWidth),forKey:"BrowserWidth")
        defaults.set(newLocalTab,forKey:"NewLocalTab")
        defaults.set(localhostLinkDestination.rawValue,forKey:Self.localhostLinkKey)
        defaults.set(externalLinkDestination.rawValue,forKey:Self.externalLinkKey)
    }

    func linkDestination(for url:URL) -> TerminalLinkDestination {
        WebAddress.local(url) ? localhostLinkDestination : externalLinkDestination
    }
}

extension Host {
    func saveOptions() {
        if !testing { options.save(.standard) }
        soundMenuItem?.state = options.completionSound ? .on : .off
        settingsPanel?.refreshOptions()
    }
    func setBrowserWidth(_ width:CGFloat, apply:Bool) {
        options.browserWidth = min(0.8,max(0.25,width))
        if apply { browser?.resize(options.browserWidth,save:false) }
        if !testing { UserDefaults.standard.set(Double(options.browserWidth),forKey:"BrowserWidth") }
        settingsPanel?.refreshWidth()
    }
}
