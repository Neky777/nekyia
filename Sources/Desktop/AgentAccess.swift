import Foundation

enum AgentAccess: String, CaseIterable, Sendable {
    case ask, workspace, full
    static let key = "AgentAccess.v1"
    static func load(_ prefs: UserDefaults) -> Self {
        prefs.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .ask
    }
    static func bootstrap(_ prefs: UserDefaults, returning: Bool) {
        guard prefs.object(forKey:key) == nil else { return }
        prefs.set((returning ? Self.full : .ask).rawValue, forKey:key)
    }
    static var current: Self {
        Bundle.main.bundleIdentifier == "art.nekyia.PrismStudio" ? load(.standard) : .full
    }
    var title: String {
        switch self {
        case .ask: return L("Запрашивать", "Ask")
        case .workspace: return L("Рабочая папка", "Workspace")
        case .full: return L("Полный доступ", "Full Access")
        }
    }
    func detail(_ kind: AgentKind) -> String {
        switch kind {
        case .codex, .agentastic:
            return self == .workspace ? L("Запись в проекте, за его пределами по запросу", "Write in the workspace, ask for more access")
                                      : L("Только чтение, расширение прав по запросу", "Read only, request additional permissions")
        case .daimon: return L("Astra · только чтение", "Astra · read only")
        case .pi: return L("Запрос перед командами и изменениями", "Confirm commands and changes")
        default: return L("По правилам доступа самого агента", "Uses the agent’s own permission rules")
        }
    }
    func arguments(_ kind: AgentKind) -> [String] {
        switch kind {
        case .codex, .agentastic: return self == .full ? ["--dangerously-bypass-approvals-and-sandbox"] :
            ["--sandbox", self == .workspace ? "workspace-write" : "read-only", "--ask-for-approval", "on-request"]
        case .claude: return self == .full ? ["--dangerously-skip-permissions"] : ["--permission-mode","default"]
        case .pi: return [self == .full ? "--approve" : "--no-approve"]
        case .agy: return self == .full ? ["--dangerously-skip-permissions"] : []
        case .opencode: return self == .full ? ["--auto"] : []
        case .cursor: return self == .full ? ["--force","--trust"] : []
        case .devin:
            return ["--process-model","in-process","--permission-mode",self == .full ? "smart" : "normal"]
        case .daimon: return ["--access", self == .full ? "full" : "read"]
        case .zsh: return []
        }
    }
}
