import AppKit

final class SkillPanel: NSPanel {
    private let source = NSTextField()
    private let action = NSButton(title:L("Проверить", "Check"),target:nil,action:nil)
    private let back = NSButton(title:L("Закрыть", "Close"),target:nil,action:nil)
    private let preview = NSTextView()
    private var projects = [(Project,NSButton)]()
    private var paths = [(String,NSButton)]()
    private var ready: SkillBundle?
    private var request: Task<Void,Never>?
    private var installing = false

    init(_ host: Host, focus: UUID?) {
        super.init(contentRect:CGRect(x:0,y:0,width:726,height:516),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        let paint = host.paint
        title = L("Навык из GitHub", "Skill from GitHub")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named:.darkAqua)
        isReleasedWhenClosed = false
        let surface = Surface()
        contentView = surface
        surface.layer?.backgroundColor = paint.solid.cgColor
        func label(_ name:String,_ x:Int,_ y:Int,_ size:CGFloat) {
            let text = caption(name,size,.semibold,paint.text)
            text.frame = CGRect(x:x,y:y,width:290,height:27)
            surface.addSubview(text)
        }
        label(title,24,20,20)
        source.frame = CGRect(x:24,y:62,width:678,height:29)
        source.bezelStyle = .roundedBezel
        source.usesSingleLineMode = true
        source.placeholderString = "https://github.com/owner/repo/tree/main/skills/example"
        source.setAccessibilityLabel(L("Ссылка GitHub", "GitHub link"))
        initialFirstResponder = source
        surface.addSubview(source)
        label(L("Проекты", "Projects"),24,109,13)
        label(L("Каталоги навыков", "Skill folders"),24,267,13)
        label(L("Просмотр", "Preview"),347,109,13)
        let choices = Scroller()
        choices.frame = CGRect(x:24,y:137,width:297,height:118)
        choices.document.frame = CGRect(x:0,y:0,width:295,height:max(118,host.workspace.projects.count*28))
        for (i,p) in host.workspace.projects.filter({ $0.validStation && ($0.remote?.valid ?? true) }).enumerated() {
            let box = NSButton(checkboxWithTitle:p.title,target:nil,action:nil)
            box.toolTip = (p.remote?.host ?? L("Этот Mac", "This Mac")) + "   " + p.path
            box.frame = CGRect(x:0,y:i*28,width:285,height:25)
            box.state = p.id == focus ? .on : .off
            projects.append((p,box))
            choices.document.addSubview(box)
        }
        let options = [(".agents",L("Общий", "Shared")),(".pi","Pi"),(".claude","Claude Code"),(".opencode","OpenCode"),(".cursor","Cursor")]
        for (i,pair) in options.enumerated() {
            let box = NSButton(checkboxWithTitle:pair.1 + "   ·   " + pair.0 + "/skills",target:nil,action:nil)
            box.frame = CGRect(x:24,y:293+i*27,width:310,height:25)
            box.state = i == 0 ? .on : .off
            paths.append((pair.0,box))
            surface.addSubview(box)
        }
        let scroll = NSScrollView(frame:CGRect(x:347,y:137,width:355,height:285))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        preview.isEditable = false
        preview.isSelectable = true
        preview.isVerticallyResizable = true
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        preview.textContainerInset = NSSize(width:10,height:10)
        preview.backgroundColor = paint.panel
        preview.textColor = paint.text
        preview.font = .systemFont(ofSize:13)
        preview.frame = scroll.bounds
        preview.string = L("Вставь ссылку на публичную папку с SKILL.md и нажми «Проверить». Перед установкой проверь автора, инструкции и файлы.\n\nФайлы появятся в выбранных проектах. Несколько CLI могут читать один каталог. Новые воркеры в этой папке увидят те же файлы. Для отдельного Git worktree включи навык в его ветку.",
                              "Paste a link to a public folder with SKILL.md and click “Check”. Before installing, review the author, instructions, and files.\n\nFiles will appear in the selected projects. Several CLIs may read the same directory. New workers in this folder will see the same files. For a separate Git worktree, enable the skill in its branch.")
        scroll.documentView = preview
        surface.add(choices,scroll,action,back)
        action.target = self
        action.action = #selector(proceed)
        back.target = self
        back.action = #selector(dismiss)
        back.keyEquivalent = "\u{1b}"
        action.frame = CGRect(x:485,y:456,width:218,height:34)
        back.frame = CGRect(x:22,y:456,width:152,height:34)
    }
    required init?(coder:NSCoder) { fatalError() }
    private func display(_ text:String) {
        preview.string = text
        preview.scrollToBeginningOfDocument(nil)
    }
    @objc private func proceed() {
        guard request == nil, !installing else { return }
        guard let skill = ready else {
            do {
                let input = try SkillSource(source.stringValue)
                action.isEnabled = false
                source.isEnabled = false
                display(L("Проверяю файлы в \(input.repo)…", "Checking files in \(input.repo)…"))
                request = Task { @MainActor [weak self] in
                    do {
                        let bundle = try await input.fetch()
                        guard let self, !Task.isCancelled else { return }
                        self.ready = bundle
                        let text = bundle.files.first { $0.0 == "SKILL.md" }.map { String(decoding:$0.1,as:UTF8.self) } ?? ""
                        self.display("\(bundle.repo) · \(bundle.revision.prefix(10))\n\n" +
                            bundle.files.map { $0.0 }.joined(separator:"\n") + "\n\n" + text)
                        self.action.title = L("Установить навык", "Install skill")
                    } catch {
                        self?.display(error.localizedDescription)
                        self?.source.isEnabled = true
                    }
                    self?.request = nil
                    self?.action.isEnabled = true
                }
            } catch { display(error.localizedDescription) }
            return
        }
        let targets = projects.filter { $0.1.state == .on }.map(\.0)
        let directories = paths.filter { $0.1.state == .on }.map(\.0)
        guard !targets.isEmpty && !directories.isEmpty else { display(L("Выбери проекты и каталоги.", "Choose projects and folders.")); return }
        installing = true
        action.isEnabled = false
        back.isEnabled = false
        (projects.map(\.1) + paths.map(\.1)).forEach { $0.isEnabled = false }
        display(L("Устанавливаю \(skill.name)…", "Installing \(skill.name)…"))
        Task {
            let report = await Task.detached {
                var result = [String]()
                for project in targets {
                    for dest in directories {
                        let label = project.title + "   ·   " + dest + "/skills/" + skill.name
                        do { try skill.install(project,dest:dest); result.append("✓  " + label) }
                        catch { result.append(label + "\n" + error.localizedDescription) }
                    }
                }
                return result.joined(separator:"\n\n")
            }.value
            display(report)
            installing = false
            back.isEnabled = true
            action.isHidden = true
        }
    }
    @objc private func dismiss() { if !installing { request?.cancel(); sheetParent?.endSheet(self) } }
    override func cancelOperation(_ sender: Any?) { dismiss() }
}

extension Host {
    func skillPanel(_ project:UUID? = nil, multipleProjects:Bool = false) {
        if isPrism && !testing && !multipleProjects {
            reviewSkill(project:project ?? current.focus.flatMap(workspace.owner)?.id,scoped:project != nil)
            return
        }
        guard window.attachedSheet == nil else { return }
        guard !examples, !workspace.projects.isEmpty else { info(L("Сначала открой свой проект.", "Open your own project first.")); return }
        let focus = project ?? current.focus.flatMap(workspace.owner)?.id
        window.beginSheet(SkillPanel(self,focus:focus))
    }
}
