import Foundation

// Only native CLI settings belong to the launch contract. A terminal with no
// assigned role runs with the ordinary development permissions and CLI defaults.
struct TeamChange {
    let previous: ProjectTeam?
    let choice: TeamChoice
    let mode: LeaderMode
    let lead: ModelChoice
    // A project without workers has no active team. Its selected orchestrator
    // is metadata and must not restart an unrelated running CLI.
    var active = true
    var sessions: [Session] = []

    func restartReason(for id: UUID) -> String? {
        let before = previous?.leader == id
        let after = active && choice == .session(id)
        if (before ? previous?.mode : .develop) != (after ? mode : .develop) {
            return L("Меняются права оркестратора.", "Orchestrator permissions are changing.")
        }
        let kind = sessions.first(where: { $0.id == id })?.kind
        if before != after && kind?.supportsStandby == false {
            return L("Для смены роли нужен новый сеанс CLI. История останется в исходной беседе.",
                     "Changing roles starts a new CLI session. History stays in the original conversation.")
        }
        let solo = ModelChoice.newLead(kind)
        if (before ? previous?.roster.lead : solo) != (after ? lead : solo) {
            return L("Меняется модель или уровень рассуждения оркестратора.", "The orchestrator's model or reasoning level is changing.")
        }
        return nil
    }

    var existing: [UUID] {
        var ids = previous.map { [$0.leader] } ?? []
        if active, case .session(let id) = choice, !ids.contains(id) { ids.append(id) }
        return ids
    }
}

struct TeamUnavailable: LocalizedError {
    let id: UUID
    var errorDescription: String? {
        L("Нет подключения к команде. Дождись запуска CLI и повтори попытку. Для старого сеанса нужен один перезапуск.", "Not connected to the team. Wait for the CLI to start, then try again. An existing session needs one restart.")
    }
}

extension AgentRuntime {
    // Only the desktop can submit a new pool. This command is not exposed as
    // an MCP tool. The helper verifies the active lease and immutable options.
    func updateTeam(_ project:Project, id:UUID, helper:URL?) throws -> Bool {
        guard let session = project.sessions.first(where: { $0.id == id }) else {
            throw ProjectCreation.Issue(L("Сеанс не найден.", "Session not found."))
        }
        let status: String?
        if let remote = project.remote {
            let fields = try RemoteSSH.launchSpec(project,session,picker:false)
            let (reply,_) = try RemoteSSH(remote).call("update_team", fields)
            status = reply["status"] as? String
        } else {
            guard let helper else { throw ProjectCreation.Issue(L("Не найден помощник команды.", "Team helper not found.")) }
            let task = Process(), reply = Pipe()
            task.executableURL = helper
            task.arguments = ["update",try teamSpec(session,project:project)]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = reply
            task.standardError = FileHandle.nullDevice
            try task.run()
            let data = try reply.fileHandleForReading.readToEnd()
            task.waitUntilExit()
            status = task.terminationStatus == 0 ? data.flatMap { String(data:$0,encoding:.utf8) }?
                .trimmingCharacters(in:.whitespacesAndNewlines) : nil
        }
        switch status {
        case "applied": return true
        case "closed" where project.remote != nil: return false
        case "offline", "restart": throw TeamUnavailable(id:id)
        case "busy": throw ProjectCreation.Issue(L("Сначала заверши исполнителей во вкладке «Задания». Их терминалы остаются открыты.", "First stop the workers in the Tasks tab. Their terminals stay open."))
        default: throw ProjectCreation.Issue(L("Не удалось обновить команду. Текущий сеанс не прерван.", "Couldn't update the team. The current session was not interrupted."))
        }
    }
}
