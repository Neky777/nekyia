import AppKit

/// Pair once with this workspace. Project navigation is private to the phone,
/// independent of which project, canvas or sheet is frontmost on the Mac.
@MainActor
final class MobileShare {
    typealias Object = MobileGate.Object
    private weak var host: Host?
    private let http = MobileHTTP()
    private let route = MobileServe()
    private var workspace: MobileWorkspace?
    private(set) var gate: MobileGate?
    private var launch: Task<Void,Never>?
    private var expiry: Task<Void,Never>?
    private var generation: UUID?
    private(set) var writable = false
    private(set) var address: URL?
    private(set) var failure: String?
    private var parent: MobileProjects.Root?
    var active: Bool { generation != nil }
    var canCreate: Bool { parent != nil }
    var onChange: (() -> Void)?

    init(host:Host) { self.host = host }

    func start(write:Bool,create:Bool) {
        guard !active, let host, !host.stopped else { return }
        guard !host.examples else {
            failure = L("Выйди из деморежима, чтобы подключить свой Mac.", "Leave the demo workspace to pair your Mac.")
            onChange?()
            return
        }
        if create {
            guard let directory = MobileProjects.Root(host.projectParent) else {
                failure = L("Папка для новых проектов недоступна.", "The new project folder is unavailable.")
                onChange?()
                return
            }
            parent = directory
        }
        let id = UUID()
        generation = id
        failure = nil
        writable = write
        onChange?()
        route.onExit = { [weak self] in
            guard let self, self.generation == id else { return }
            self.stop(L("Tailscale Serve остановлен.", "Tailscale Serve stopped."))
        }
        launch = Task { [weak self] in
            guard let self else { return }
            do {
                let port = try await http.start { [weak self] request in
                    guard let self, self.generation == id, let gate = self.gate else { return MobileGate.reply(403) }
                    return gate.handle(request)
                }
                guard generation == id else { return }
                let url = try await route.start(port:port)
                guard generation == id, let resources = Bundle.main.resourceURL else { throw URLError(.fileDoesNotExist) }
                let access = try MobileGate(url:url, resources:resources.appendingPathComponent("Mobile"))
                access.onStop = { [weak self] in
                    Task { @MainActor in
                        try? await Task.sleep(for:.milliseconds(150))
                        if self?.generation == id { self?.stop() }
                    }
                }
                access.onChange = { [weak self] in self?.onChange?() }
                workspace = MobileWorkspace(host:host,gate:access,writable:write,parent:parent)
                gate = access
                address = url
                onChange?()
                expiry = Task { [weak self,weak access] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for:.seconds(5)) } catch { return }
                        guard let self, self.generation == id, let access else { return }
                        if access.expired() {
                            self.stop(L("Доступ завершён. Подключись заново.", "Access ended. Start a new connection."))
                            return
                        }
                    }
                }
            } catch {
                if generation == id { stop(error.localizedDescription) }
            }
        }
    }

    func stop(_ reason:String? = nil) {
        generation = nil
        gate?.revoke()
        launch?.cancel()
        expiry?.cancel()
        workspace?.close()
        workspace = nil
        route.stop()
        http.stop()
        launch = nil
        expiry = nil
        gate = nil
        address = nil
        parent = nil
        writable = false
        failure = reason
        onChange?()
    }

    func alert(session:UUID) { workspace?.alert(session:session) }
    func reportsChanged(in id:UUID) { workspace?.reportsChanged(in:id) }
}
