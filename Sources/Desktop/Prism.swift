import AppKit
import LabTerm

// The studio has its own identity and never opens Preview's preference domain.
let isCanvasLab = Bundle.main.bundleIdentifier == "art.nekyia.PrismCanvas2"
// scripts/check-lifecycle.sh signs a disposable copy with a new identifier.
let isStudioLifecycle = Bundle.main.bundleIdentifier?.hasPrefix("art.nekyia.lifecycle.") == true &&
    CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--check-lifecycle" &&
    Bundle.main.url(forResource:"Syzygy",withExtension:"ans") != nil
#if PRISM_OPTICS
let isBarLab = Bundle.main.bundleIdentifier == "art.nekyia.PrismOptics.Bar2"
let isOpticsLab = isBarLab || Bundle.main.bundleIdentifier == "art.nekyia.PrismOptics"
#else
let isBarLab = false
let isOpticsLab = false
#endif
let isFlowPreview = Bundle.main.bundleIdentifier == "art.nekyia.PrismFlows"
let isSettingsPreview = isFlowPreview || Bundle.main.bundleIdentifier == "art.nekyia.PrismSettings"
let isPrism = isSettingsPreview || isOpticsLab || isCanvasLab || isStudioLifecycle || Bundle.main.bundleIdentifier == "art.nekyia.PrismStudio"
let isStudioCheck = isPrism && ["--check-prism39","--check-prism40","--check-prism41","--check-art"].contains(CommandLine.arguments.dropFirst().first ?? "")
let buildName = isBarLab ? "Optics Bar 2" : isOpticsLab ? "Optics" : isCanvasLab ? "Canvas 2" : (isPrism ? "NEKYIA" : "Preview")
let productName = buildName == "NEKYIA" ? buildName : "NEKYIA " + buildName
let releaseName = Bundle.main.object(forInfoDictionaryKey:"NEKYIARelease") as? String ?? "2.0"
let appSupportID = isFlowPreview ? "art.nekyia.PrismFlows" : isSettingsPreview ? "art.nekyia.PrismSettings" : isBarLab ? "art.nekyia.PrismOptics.Bar2" : isOpticsLab ? "art.nekyia.PrismOptics" : isCanvasLab ? "art.nekyia.PrismCanvas2" : (isPrism ? "art.nekyia.PrismStudio" : "art.nekyia.DesktopPreview")

enum PaneTitles: String {
    case command, always, split
}

@MainActor
enum Prism {
    static var monospaced = isCanvasLab
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        monospaced ? .monospacedSystemFont(ofSize:size, weight:weight) : Quartet.font(size,weight)
    }

    // A paired station can only attach to its verified live process.
    static func canReattachDesk(_ workspace:Workspace) -> Bool {
        let ids = workspace.personal.displayed
        return !ids.isEmpty && ids.allSatisfy { id in
            guard let owner = workspace.owner(id) else { return false }
            if owner.station != nil {return owner.validStation}
            guard owner.remote == nil else {return false}
            return SessionSocket(id:id).exists
        }
    }

    static func workspace(in folder: URL) -> Workspace {
        var w = Workspace()
        var titles = ["zsh 1","zsh 2","zsh 3"]
#if PRISM_OPTICS
        if isOpticsLab {titles=OpticalDemo.titles}
#endif
        let a = Project(folder.appendingPathComponent("NEKYIA"), color:0,
                        sessions:[Session(titles[0]),Session(titles[1])])
        let b = Project(folder.appendingPathComponent("Orbit"), color:1,sessions:[Session(titles[2])])
        _ = w.include(a)
        _ = w.include(b)
        for session in a.sessions + b.sessions { w.pin(session.id) }
        w.edit(.personal) { $0.select(a.sessions[0].id) }
        if isOpticsLab {
            let desk = w.desk.id
            _ = w.newDesk("Дизайн",copy:true)
            _ = w.newDesk("Разработка",copy:true)
            _ = w.switchDesk(desk)
        }
        return w
    }

    static func greeting(_ name:String) -> String {
        let mark = Bundle.main.url(forResource:"Syzygy", withExtension:"ans")
            .flatMap { try? String(contentsOf:$0, encoding:.utf8) } ?? ""
#if PRISM_OPTICS
        if isOpticsLab {return OpticalDemo.welcome(name,mark:mark)}
#endif
        if isCanvasLab { return CanvasExamples.greeting(name, mark:mark) }
        let lines: String
        switch name {
        case "zsh 1":
            lines = mark + """

              \u{1b}[1mN E K Y I A\u{1b}[0m   \u{1b}[38;5;245m/   Alpha\u{1b}[0m

              \u{1b}[38;5;250m\(L("Три терминала из двух проектов.", "Three terminals from two projects."))\u{1b}[0m

              ⌘              \(L("Названия терминалов", "Terminal titles"))
              ⌘ B            \(L("Боковая панель", "Sidebar"))
              ⌘ ,            \(L("Настройки", "Settings"))
            """
        case "zsh 2":
            lines = """
            \u{1b}[38;5;245m//  Edge.metal\u{1b}[0m

            float profile(float x) {
                float u = saturate(x);
                return u * u * (3.0 - 2.0 * u);
            }
            """
        case "zsh 3":
            lines = """
            \u{1b}[1m\(L("Управление", "Shortcuts"))\u{1b}[0m

            ⌘ 1             \(L("Обзор", "Overview"))
            ⌘ 2             \(L("Мой стол", "My Desk"))
            ⌘ 0             \(L("Все столы", "All desks"))
            ⌥ ⌘ ←  →        \(L("Сменить стол", "Switch desks"))
            ⌘ ↩             \(L("Развернуть терминал", "Expand terminal"))
            \(L("⇧ + мышь        Перенести окно", "⇧ + drag        Move a pane"))

            \u{1b}[38;5;245m\(L("Можно перетащить окно тремя пальцами.", "You can also drag a pane with three fingers."))\u{1b}[0m
            """
        default: return ""
        }
        return ("\n" + lines + "\n\n").replacingOccurrences(of:"\n", with:"\r\n")
    }
}

extension Host {
    var persistentTitles: Bool {
        if options.paneTitles == .always { return true }
        guard options.paneTitles == .split else { return false }
        if let desk = window.canvas, desk.onDesk {return desk.expandedPane == nil && desk.space.members.count > 1}
        if root.stage.hasWorkers {return root.stage.board.displayed.count > 1}
        return current.displayed.count > 1 || !root.workers.isHidden
    }
    var titlesVisible: Bool { persistentTitles || window.showingTitles }
    func updatePaneTitles() {
        if let desk = window.canvas, desk.onDesk {
            for id in desk.space.members { windows[id]?.updateTitleVisibility() }
        } else {
            for id in current.displayed { windows[id]?.updateTitleVisibility() }
        }
        root.workers.updateTitleVisibility()
    }
    func personalize(titles:PaneTitles, mono:Bool) {
        let changed = mono != options.monospacedUI
        options.paneTitles = titles
        options.monospacedUI = mono
        Prism.monospaced = mono
        saveOptions()
        if changed {
            root.sidebar.load(self)
            if let view = settingsPanel?.contentView { refreshTypeface(in:view) }
            if !root.overview.isHidden { root.overview.load(self) }
            root.updateTypography()
            for view in windows.values { view.updateTitleVisibility() }
        }
        updatePaneTitles()
        settingsPanel?.refresh()
    }
}
