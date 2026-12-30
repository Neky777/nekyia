import AppKit

/// All network work belongs to an explicit sheet. Going back or dismissing it
/// invalidates the result, including while OpenSSH is showing a native prompt.
@MainActor
final class ServerSheet: NSPanel {
    private weak var owner: Host?
    private let body = Surface()
    private let status = NSTextField(wrappingLabelWithString:"")
    private var work: Task<Void,Never>?
    private var generation = 0
    private var peers: [TailnetPeer] = []
    private var discoveryNote = ""
    private var cpu: String?
    private var saved: SavedServer?
    private var destination: ServerDestination?
    private var choosingParent = false
    private(set) var selectedParent: String?
    private(set) var selection: (RemoteTarget,String)?

    init(host:Host) {
        owner = host
        super.init(contentRect:CGRect(x:0,y:0,width:550,height:454),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        contentView = body
        backgroundColor = host.paint.solid
        status.font = Prism.font(12,.regular)
        status.frame = CGRect(x:24,y:325,width:502,height:60)
    }

    func start(_ server:SavedServer?) {
        if let server { connect(server, retry:{ [weak self] in self?.details(nil,existing:server) }) }
        else { discover() }
    }

    func stopWork() {
        generation += 1
        work?.cancel()
        work = nil
    }

    override func cancelOperation(_ sender:Any?) { sheetParent?.endSheet(self,returnCode:.cancel) }

    private func reset(_ heading:String) {
        stopWork()
        makeFirstResponder(nil)
        body.clear()
        title = heading
        label(heading,y:22,size:19,weight:.semibold)
        note("")
        body.addSubview(status)
        button(L("Отмена","Cancel"),x:24,y:395,w:98) { [weak self] in self?.cancelOperation(nil) }.keyEquivalent = "\u{1b}"
    }

    private func note(_ value:String, error:Bool = false) {
        status.stringValue = value
        status.textColor = error ? .systemRed : owner?.paint.secondary
        status.toolTip = value
    }

    private func label(_ text:String,y:CGFloat,size:CGFloat = 13,weight:NSFont.Weight = .medium) {
        let item = caption(text,size,weight,owner?.paint.text ?? .labelColor)
        item.frame = CGRect(x:24,y:y,width:500,height:27)
        item.toolTip = text
        body.addSubview(item)
    }

    @discardableResult
    private func button(_ text:String,x:CGFloat,y:CGFloat,w:CGFloat,primary:Bool = false,icon:String? = nil,action:@escaping () -> Void) -> ServerButton {
        let item = ServerButton(text,icon:icon,action:action)
        item.frame = CGRect(x:x,y:y,width:w,height:34)
        if primary {
            item.contentTintColor = nil
            item.isBordered = true
            item.alignment = .center
            item.keyEquivalent = "\r"
        } else if x == 24 { item.alignment = .left }
        body.addSubview(item)
        return item
    }

    private func field(_ prompt:String,_ value:String,_ placeholder:String,y:CGFloat,width:CGFloat = 502) -> NSTextField {
        let item = NSTextField(frame:CGRect(x:24,y:y,width:width,height:28))
        item.placeholderString = placeholder
        item.stringValue = value
        item.usesSingleLineMode = true
        item.bezelStyle = .roundedBezel
        item.setAccessibilityLabel(prompt)
        body.addSubview(item)
        return item
    }

    private func run<T:Sendable>(_ operation:@escaping @Sendable () throws -> T,
                                 finish:@escaping (Result<T,Error>) -> Void) {
        stopWork()
        let ticket = generation
        let request = Task.detached(priority:.userInitiated) { () -> Result<T,Error> in
            Result { try Task.checkCancellation(); return try operation() }
        }
        work = Task { [weak self] in
            let result = await withTaskCancellationHandler(operation:{ await request.value },onCancel:{request.cancel()})
            guard let self, generation == ticket, sheetParent != nil, !Task.isCancelled else { return }
            work = nil
            finish(result)
        }
    }

    private func list(count:Int,y:CGFloat,height:CGFloat,entry:(Int)->ServerButton) {
        let scroll = Scroller()
        scroll.frame = CGRect(x:24,y:y,width:502,height:height)
        scroll.document.frame = CGRect(x:0,y:0,width:490,height:max(height,CGFloat(count)*36))
        for i in 0..<count {
            let row = entry(i)
            row.frame = CGRect(x:0,y:i*36,width:490,height:34)
            row.alignment = .left
            row.imagePosition = .imageLeading
            row.cell?.lineBreakMode = .byTruncatingMiddle
            scroll.document.addSubview(row)
        }
        body.addSubview(scroll)
    }

    private func discover() {
        choose(scanning:true)
        if owner?.testing == true {
            peers = [.init(id:"demo",name:"studio-linux",host:"100.64.0.7",online:true),
                     .init(id:"offline",name:"render",host:"100.64.0.8",online:false)]
            choose()
            return
        }
        run({ try TailnetDiscovery.discover() }) { [weak self] result in
            guard let self else {return}
            do {
                peers = try result.get()
                discoveryNote = peers.isEmpty ? L("Нет доступных машин Linux. Проверь Tailscale или введи адрес SSH.",
                                                 "No Linux machines found. Check Tailscale or enter an SSH address.") : ""
            } catch { peers = []; discoveryNote = error.localizedDescription }
            choose()
        }
    }

    private func choose(scanning:Bool = false) {
        reset(L("Добавить сервер","Add Server"))
        label("Tailscale · Linux",y:70)
        let reload = button(L("Обновить","Refresh"),x:375,y:62,w:151,icon:"arrow.clockwise") { [weak self] in self?.discover() }
        reload.isEnabled = !scanning
        if scanning || peers.isEmpty {
            let empty = NSTextField(wrappingLabelWithString:scanning ? L("Ищу машины в Tailscale…","Looking for machines on Tailscale…") : discoveryNote)
            empty.frame = CGRect(x:24,y:125,width:502,height:130)
            empty.textColor = owner?.paint.secondary
            body.addSubview(empty)
        } else {
            list(count:peers.count,y:103,height:210) { i in
                let peer = peers[i]
                let name = peer.name + "   ·   " + peer.host + (peer.online ? "" : L("   ·   Не в сети","   ·   Offline"))
                let row = ServerButton("  " + name,icon:"server.rack") { [weak self] in self?.details(peer) }
                row.isEnabled = peer.online
                if !peer.online { row.contentTintColor = owner?.paint.secondary }
                row.toolTip = name
                return row
            }
        }
        note(L("Выбери машину или подключись по SSH вручную. Нужен доступ к учётной записи Linux.",
               "Choose a machine or enter an SSH address. You’ll need access to a Linux account."))
        button(L("Ввести адрес SSH…","Enter SSH Address…"),x:252,y:395,w:274) { [weak self] in self?.details(nil) }
    }

    private func details(_ peer:TailnetPeer?,existing:SavedServer? = nil) {
        reset(peer?.name ?? L("Подключение по SSH","Connect over SSH"))
        let prompt = peer == nil ? L("Адрес SSH","SSH address") : L("Пользователь Linux","Linux username") + " · " + (peer?.host ?? "")
        label(prompt,y:76)
        let login = field(prompt,existing?.host ?? "",peer == nil ? "user@host" : L("По умолчанию из SSH","Use SSH default"),y:104)
        let name = L("Название на этом Mac","Name on this Mac")
        label(name,y:158)
        let title = field(name,existing?.name ?? peer?.name ?? "",L("Необязательно","Optional"),y:186)
        login.nextKeyView = title
        let help = NSTextField(wrappingLabelWithString:L(
            "SSH проверит ключ сервера и при необходимости запросит пароль. NEKYIA установит модули в ~/.nekyia-preview без sudo.",
            "SSH will check the host key and ask for a password if needed. NEKYIA installs its helpers in ~/.nekyia-preview without sudo."))
        help.textColor = owner?.paint.secondary
        help.frame = CGRect(x:24,y:244,width:500,height:74)
        body.addSubview(help)
        button(L("Назад","Back"),x:147,y:395,w:83) { [weak self] in
            if self?.peers.isEmpty == true { self?.discover() } else { self?.choose() }
        }
        button(L("Подключить","Connect"),x:330,y:395,w:196,primary:true) { [weak self] in
            guard let self else {return}
            do {
                var server = try SavedServer.make(address:peer?.host ?? login.stringValue,user:peer == nil ? "" : login.stringValue,label:title.stringValue)
                server.lastPath = owner?.servers[server.host]?.lastPath
                connect(server) { [weak self] in self?.details(nil,existing:server) }
            } catch { note(error.localizedDescription,error:true) }
        }
        makeFirstResponder(login)
    }

    private func connect(_ server:SavedServer,retry:@escaping () -> Void) {
        reset(server.name)
        label(server.host,y:69)
        note(L("Проверяю SSH и открываю папку…","Checking SSH and opening the folder…"))
        let spinner = NSProgressIndicator(frame:CGRect(x:260,y:178,width:30,height:30))
        spinner.style = .spinning
        spinner.startAnimation(nil)
        body.addSubview(spinner)
        if owner?.testing == true {
            saved = server
            folders(.init(path:"/home/demo",names:["Documents","Projects","studio"],truncated:false))
            return
        }
        run({
            let cpu = try ServerLogin.connect(host:server.host)
            try Task.checkCancellation()
            if let last = server.lastPath,
               let folder = try? LinuxFolders.list(host:server.host,path:last,cpu:cpu) { return (folder,cpu) }
            try Task.checkCancellation()
            return (try LinuxFolders.list(host:server.host,path:nil,cpu:cpu),cpu)
        }) { [weak self] result in
            guard let self else {return}
            do {
                let (folder,arch) = try result.get()
                cpu = arch
                saved = server
                owner?.servers[server.host] = server
                folders(folder)
            } catch {
                spinner.stopAnimation(nil)
                note(error.localizedDescription,error:true)
                button(L("Изменить","Edit"),x:127,y:395,w:128,action:retry)
                button(L("Повторить","Retry"),x:326,y:395,w:200,primary:true) { [weak self] in self?.connect(server,retry:retry) }
            }
        }
    }

    func pickFolder(on device: ServerDestination, target: RemoteTarget, path: String, parent: Bool) {
        guard target.valid, !target.isStation, device.host == target.host else { return }
        saved = SavedServer(host:device.host, name:device.name)
        cpu = target.architecture
        destination = device
        choosingParent = parent
        reset(device.name)
        loadFolder(path)
    }

    private func loadFolder(_ path: String?, confirm: Bool = false) {
        guard let server = saved else { return }
        let serverCPU = cpu, device = destination
        note(L("Открываю папку…","Opening folder…"))
        run({
            try device?.verify()
            return try LinuxFolders.list(host:server.host,path:path,cpu:serverCPU)
        }) { [weak self] result in
            guard let self else { return }
            do {
                let dir = try result.get()
                if confirm {
                    selectedParent = dir.path
                    sheetParent?.endSheet(self,returnCode:.OK)
                } else { folders(dir) }
            } catch { note(error.localizedDescription,error:true) }
        }
    }

    private func folders(_ current:LinuxFolders) {
        guard let server = saved else {return}
        reset(server.name)
        let path = field(L("Папка Linux","Linux folder"),current.path,"/home",y:67,width:305)
        path.toolTip = current.path
        let change: (String?) -> Void = { [weak self] next in
            guard let self else { return }
            if owner?.testing == true { folders(.init(path:next ?? "/home/demo",names:[],truncated:false)); return }
            loadFolder(next)
        }
        let go = button("",x:330,y:63,w:32,icon:"chevron.right") { change(path.stringValue) }
        go.setAccessibilityLabel(L("Перейти","Go to Folder"))
        path.target = go
        path.action = #selector(NSButton.performClick(_:))
        let home = button(L("Домой","Home"),x:373,y:63,w:72) { change(nil) }
        home.setAccessibilityLabel(L("Домашняя папка","Home"))
        let up = button(L("Вверх","Up"),x:452,y:63,w:74) {
            change((current.path as NSString).deletingLastPathComponent)
        }
        up.setAccessibilityLabel(L("На уровень вверх","Parent Folder"))
        up.isEnabled = current.path != "/"
        for b in [home,go,up] {
            if b === go { b.imagePosition = .imageOnly }
            b.toolTip = b.accessibilityLabel()
        }
        list(count:current.names.count,y:111,height:202) { i in
            let name = current.names[i]
            let row = ServerButton("  " + name,icon:"folder") {
                change((current.path == "/" ? "" : current.path) + "/" + name)
            }
            row.toolTip = name
            return row
        }
        note(current.truncated ? L("Показана часть папок. Можно ввести полный путь выше.","Showing a subset of folders. Enter a full path above to go directly.") :
             current.names.isEmpty ? L("Нет видимых подпапок. Можно открыть текущую папку.","No visible subfolders. You can open this folder.") :
             L("Выбери папку или введи полный путь. Далее выбери агента или оболочку.","Choose a folder or enter a full path. Next, choose an agent or a shell."))
        if choosingParent && !current.truncated {
            note(L("Здесь появится новая папка проекта.", "The new project folder will be created here."))
        }
        let action = choosingParent ? L("Выбрать папку","Choose Folder") : L("Открыть проект","Open Project")
        button(action,x:289,y:395,w:237,primary:true) { [weak self] in
            guard let self, work == nil, owner?.testing == false else { return }
            let directory = path.stringValue, device = destination
            if choosingParent { loadFolder(directory, confirm:true); return }
            note(L("Проверяю папку и доступных агентов…","Checking the folder and available agents…"))
            run({
                try device?.verify()
                return try RemoteSSH.probe(host:server.host,path:directory)
            }) { [weak self] result in
                guard let self else { return }
                do {
                    let project = try result.get()
                    if device == nil { owner?.servers[server.host]?.lastPath = project.1 }
                    selection = project
                    sheetParent?.endSheet(self,returnCode:.OK)
                } catch { note(error.localizedDescription,error:true) }
            }
        }
    }
}
