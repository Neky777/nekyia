import AppKit

// A choice belongs to a particular worker incarnation and desk, never a
// provider or a slot in the roster. A replacement inherits no old choice.
struct CanvasWorkers: Codable {
    private var choices: [UUID:[UUID:[UUID:Bool]]] = [:]
    mutating func set(_ enabled:Bool, worker:UUID, project:UUID, desk:UUID) {
        choices[desk,default:[:]][project,default:[:]][worker] = enabled
    }
    func includes(_ worker:UUID, project:UUID, desk:UUID, automatic:Bool, leaderPinned:Bool) -> Bool {
        choices[desk]?[project]?[worker] ?? (automatic && leaderPinned)
    }
    func hasPin(_ project:UUID, desk:UUID) -> Bool {
        choices[desk]?[project]?.values.contains(true) == true
    }
    mutating func reconcile(project:UUID, live:Set<UUID>) {
        for desk in Array(choices.keys) {
            guard let items = choices[desk]?[project] else { continue }
            let keep = items.filter { live.contains($0.key) }
            choices[desk]?[project] = keep.isEmpty ? nil : keep
        }
    }
}

extension Host {
    func canvasLeader(_ project:UUID) -> UUID? {
        if isCanvasLab || isStudioCheck, let lab = window?.canvas, lab.testProject == project { return lab.testLeader }
        return workspace.project(project)?.teamLeaderID
    }
    func onDesk(_ worker:UUID, project:UUID) -> Bool {
        deskWorkers.includes(worker,project:project,desk:workspace.desk.id,automatic:options.automaticWorkers,
                             leaderPinned:canvasLeader(project).map { workspace.pins.contains($0) } ?? false)
    }
    func toggleWorkerPin(_ id:UUID, project:UUID) {
        let add = !onDesk(id,project:project)
        deskWorkers.set(add,worker:id,project:project,desk:workspace.desk.id)
        if let feed = feeds[project], let row = feed.jobs.first(where: { $0.workerID == id }),
           add, feed.hidden.contains(row.id) { feed.setHidden(false,job:row.id) }
        if isPrism && !testing { saveWorkerChoices() }
        root.refreshWorkers(self)
        root.stage.needsLayout = true
        window.canvas?.refreshBar()
    }
    func setAutomaticWorkers(_ enabled:Bool) {
        options.automaticWorkers = enabled
        if isCanvasLab && CommandLine.arguments.dropFirst().first != "--check-canvas" {
            UserDefaults.standard.set(enabled,forKey:WorkspacePreferences.workerKey)
        }
        saveOptions()
        if location == .personal { root.refreshWorkers(self) }
        window.canvas?.refreshBar()
    }
}
