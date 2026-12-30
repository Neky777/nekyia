import AppKit

struct SavedServer: Codable, Equatable, Sendable {
    let host: String
    var name: String
    var lastPath: String?

    static func make(address: String, user: String, label: String) throws -> Self {
        let login = user.trimmingCharacters(in:.whitespacesAndNewlines)
        let address = address.trimmingCharacters(in:.whitespacesAndNewlines)
        let host = login.isEmpty ? address : login + "@" + address
        guard RemoteTarget.accepts(host) else {
            throw SSHIssue(L("Введи имя хоста или user@host. Для другого порта используй псевдоним из ~/.ssh/config.",
                             "Enter a hostname or user@host. For a custom port use an alias from ~/.ssh/config."))
        }
        let title = label.trimmingCharacters(in:.whitespacesAndNewlines)
        guard title.count <= 80, title.rangeOfCharacter(from:.controlCharacters) == nil else {
            throw SSHIssue(L("Название должно занимать до 80 символов в одну строку.", "Use a single line of up to 80 characters for the name."))
        }
        return Self(host:host,name:title.isEmpty ? host : title)
    }
}

// Bookmarks are independent of the workspace. Forgetting one must not remove
// projects, close terminals or change a paired station's configuration.
@MainActor
final class ServerBook {
    private let key = "NEKYIA.servers.v1"
    private let defaults: UserDefaults?
    private(set) var saved: [SavedServer] = []

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey:key),
           let rows = try? JSONDecoder().decode([SavedServer].self,from:data) {
            saved = rows.filter { RemoteTarget.accepts($0.host) }
        }
    }
    subscript(host: String) -> SavedServer? {
        get { saved.first { $0.host == host } }
        set {
            guard newValue?.host == host || newValue == nil else { return }
            if let index = saved.firstIndex(where: { $0.host == host }) {
                if let newValue { saved[index] = newValue }
                else { saved.remove(at:index) }
            } else if let newValue { saved.append(newValue) }
            if let data = try? JSONEncoder().encode(saved) { defaults?.set(data,forKey:key) }
        }
    }
}

extension Host {
    var currentServer: (name:String, remote:Bool) {
        guard case .project(let id) = location, let p = workspace.project(id), let target = p.remote else {
            return (L("Этот Mac","This Mac"),false)
        }
        let paired = target.isStation || workspace.projects.contains { $0.station?.target == target.host }
        return (paired ? "Server AI" : servers[target.host]?.name ?? target.host,true)
    }

    func addServer(from parent:NSWindow, saved:SavedServer? = nil) {
        guard parent.attachedSheet == nil else { return }
        let sheet = ServerSheet(host:self)
        parent.beginSheet(sheet) { [weak self, weak parent, sheet] result in
            guard let self else { return }
            sheet.stopWork()
            settingsPanel?.refresh()
            root.sidebar.load(self)
            guard result == .OK, let (target,path) = sheet.selection else { return }
            if parent === settingsPanel { parent?.orderOut(nil) }
            window.makeKeyAndOrderFront(nil)
            openLinuxProject(target,dir:path)
        }
        sheet.start(saved)
    }

    func serversMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(Item(L("Этот Mac","This Mac"),icon:"laptopcomputer",selected:!currentServer.remote) { [weak self] in
            self?.show(.personal)
        })
        let projects = workspace.projects.filter { $0.remote != nil }
        if !testing && StationLink.installed && !projects.contains(where: { $0.station != nil }) {
            menu.addItem(Item("Server AI",icon:"server.rack") { [weak self] in self?.openStation() })
        }
        if !projects.isEmpty { menu.addItem(.separator()) }
        for project in projects {
            let id = project.id
            menu.addItem(Item(project.title,icon:"folder",selected:location == .project(id)) { [weak self] in
                self?.show(.project(id))
            })
        }
        if !servers.saved.isEmpty { menu.addItem(.separator()) }
        for saved in servers.saved {
            let item = Item(saved.name + "…",icon:"server.rack") { [weak self] in
                guard let self else {return}
                addServer(from:window,saved:saved)
            }
            item.toolTip = saved.host
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(Item(L("Добавить сервер…","Add Server…"),icon:"plus") { [weak self] in self?.connectLinux() })
        menu.addItem(Item(L("Управление серверами…","Manage Servers…"),icon:"gearshape") { [weak self] in
            guard let self else { return }
            if let settingsPanel { settingsPanel.select(.servers) }
            else { settingsPanel = SettingsPanel(host:self,section:.servers) }
            settingsPanel?.present()
        })
        return menu
    }
}

@MainActor
final class ServerButton: NSButton {
    private let handler: () -> Void
    init(_ text:String, icon:String? = nil, action:@escaping () -> Void) {
        handler = action
        super.init(frame:.zero)
        title = text
        bezelStyle = .rounded
        target = self
        self.action = #selector(performAction)
        if usesPrismSettings { SettingsInk.action(self,icon:icon) }
        else if let icon {
            image = glyph(icon,size:14)
            imagePosition = text.isEmpty ? .imageOnly : .imageLeading
        }
    }
    @objc private func performAction() { handler() }
    required init?(coder:NSCoder) { fatalError() }
}

@MainActor
final class ServersPage {
    private weak var host: Host?
    private let scroll = Scroller()
    private let page: Surface
    init(_ page:Surface,host:Host) {
        self.host = host
        self.page = page
        let add = ServerButton(L("Добавить сервер","Add Server"),icon:"plus") { [weak self] in
            guard let self, let parent = self.page.window else {return}
            self.host?.addServer(from:parent)
        }
        add.frame = CGRect(x:303,y:0,width:217,height:34)
        let title = caption(L("Устройства","Devices"),14,.semibold,host.paint.text)
        title.frame = CGRect(x:0,y:8,width:280,height:24)
        let help = NSTextField(wrappingLabelWithString:L(
            "Выбери Linux-машину в Tailscale или введи адрес SSH. Файлы и агенты останутся на сервере.",
            "Choose a Linux machine on Tailscale or enter an SSH address. Files and agents stay on the server."))
        help.textColor = host.paint.secondary
        help.frame = CGRect(x:0,y:41,width:515,height:50)
        scroll.frame = CGRect(x:0,y:97,width:page.bounds.width,height:page.bounds.height-97)
        page.add(add,title,help,scroll)
    }

    func refresh() {
        guard let host else {return}
        let doc = scroll.document
        doc.clear()
        let width = scroll.frame.width - 10
        var y:CGFloat = 0
        func row(_ name:String, _ subtitle:String, _ label:String, local:Bool = false, saved:SavedServer? = nil, action:@escaping () -> Void) {
            let icon = NSImageView()
            icon.image = glyph(local ? "laptopcomputer" : "server.rack",size:18)
            icon.contentTintColor = host.paint.secondary
            icon.frame = CGRect(x:0,y:y+21,width:25,height:24)
            let title = caption(name,14,.medium,host.paint.text)
            title.frame = CGRect(x:38,y:y+13,width:295,height:21)
            let detail = caption(subtitle,12,.regular,host.paint.secondary)
            detail.frame = CGRect(x:38,y:y+35,width:295,height:19)
            detail.toolTip = subtitle
            title.toolTip = name
            let open = ServerButton(label,action:action)
            open.frame = CGRect(x:337,y:y+16,width:saved == nil ? 173 : 130,height:32)
            open.setAccessibilityLabel(label + " · " + name)
            let line = Surface()
            line.layer?.backgroundColor = host.paint.secondary.withAlphaComponent(0.22).cgColor
            line.frame = CGRect(x:0,y:y,width:width,height:1)
            doc.add(line,icon,title,detail,open)
            if let saved {
                let more = ServerButton("",icon:"ellipsis") { [weak self] in self?.manage(saved) }
                more.imagePosition = .imageOnly
                more.frame = CGRect(x:475,y:y+16,width:35,height:32)
                more.setAccessibilityLabel(L("Изменить","Edit") + " · " + saved.name)
                more.toolTip = L("Переименовать или забыть сервер","Rename or forget server")
                doc.addSubview(more)
            }
            y += 67
        }
        let desk = host.workspace.desk.displayName
        row(L("Этот Mac","This Mac"),desk,L("Открыть","Open"),local:true) { [weak self] in
            self?.page.window?.orderOut(nil)
            self?.host?.show(.personal)
        }
        let station = host.workspace.projects.first(where: { $0.station != nil })?.id
        if station != nil || (!host.testing && StationLink.installed) {
            row("Server AI",L("Связанная станция","Paired station"),L("Открыть","Open")) { [weak self] in
                self?.page.window?.orderOut(nil)
                if let station { self?.host?.show(.project(station)) } else { self?.host?.openStation() }
            }
        }
        for saved in host.servers.saved {
            let connected = host.workspace.projects.contains { p in
                p.remote?.host == saved.host && p.board.order.contains { host.windows[$0]?.available == true }
            }
            let status = connected ? L("Подключён","Connected") : "SSH"
            row(saved.name,status + " · " + saved.host,L("Подключить","Connect"),saved:saved) { [weak self] in
                guard let self, let parent = page.window else { return }
                self.host?.addServer(from:parent,saved:saved)
            }
        }
        doc.frame = CGRect(x:0,y:0,width:width,height:max(y,scroll.bounds.height))
    }

    private func manage(_ saved:SavedServer) {
        guard let parent = page.window else { return }
        let alert = NSAlert()
        alert.messageText = saved.host
        alert.informativeText = L("Имя сервера на этом Mac. Если забыть сервер, проекты и терминалы останутся открыты.",
                                  "Name on this Mac. Forgetting the server leaves projects and terminals open.")
        let field = NSTextField(frame:CGRect(x:0,y:0,width:310,height:26))
        field.setAccessibilityLabel(L("Название сервера","Server name"))
        field.stringValue = saved.name
        alert.accessoryView = field
        alert.addButton(withTitle:L("Сохранить","Save"))
        alert.addButton(withTitle:L("Отмена","Cancel"))
        alert.addButton(withTitle:L("Забыть сервер","Forget Server")).hasDestructiveAction = true
        alert.beginSheetModal(for:parent) { [weak self] result in
            guard let self, let host = self.host else { return }
            switch result {
            case .alertFirstButtonReturn:
                do {
                    let updated = try SavedServer.make(address:saved.host,user:"",label:field.stringValue)
                    host.servers[saved.host]?.name = updated.name
                } catch { NSAlert(error:error).beginSheetModal(for:parent) }
            case .alertThirdButtonReturn:
                host.servers[saved.host] = nil
            default: return
            }
            refresh()
            host.root.sidebar.load(host)
        }
    }
}
