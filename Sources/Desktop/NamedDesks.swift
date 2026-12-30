import AppKit

extension Host {
    func presentDesks() {
        let menu = deskMenu()
        if workspace.sidebar, let row = root.sidebar.personal {
            menu.popUp(positioning:nil,at:CGPoint(x:0,y:row.bounds.height),in:row)
        } else {
            menu.popUp(positioning:nil,at:CGPoint(x:20,y:44),in:root)
        }
    }
    func deskMenu() -> NSMenu {
        let menu = NSMenu()
        for desk in workspace.orderedDesks {
            let item = Item(desk.displayName + "   ·   \(desk.pins.count)") { [weak self] in
                guard let self else {return}
                workspace.switchDesk(desk.id)
                show(.personal)
            }
            item.state = desk.id == workspace.desk.id ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if let lab = window.canvas,!isCanvasLab {
            menu.addItem(Item(L("Все столы   ⌘0", "All desks   ⌘0"),icon:"square.grid.2x2") { [weak lab] in lab?.toggleSwitcher() })
            menu.addItem(.separator())
        }
        menu.addItem(Item(L("Новый стол…", "New Desk…"), icon:"plus") { [weak self] in self?.editDesk(copy:false) })
        menu.addItem(Item(L("Дублировать стол…", "Duplicate Desk…"),icon:"doc.on.doc") { [weak self] in self?.editDesk(copy:true) })
        menu.addItem(Item(L("Переименовать…", "Rename…"),icon:"pencil") { [weak self] in self?.editDesk(copy:nil) })
        if workspace.desks.count > 1 {
            if usesPrismSettings {menu.addItem(.separator())}
            menu.addItem(Item(L("Удалить стол…", "Delete Desk…"),icon:"trash") { [weak self] in
                guard let self, confirm(L("Удалить стол «\(workspace.desk.displayName)»?", "Delete desk “\(workspace.desk.displayName)”?"), L("Все терминалы останутся в проектах и на других столах.", "All terminals will remain in their projects and on other desks."), L("Удалить", "Delete")),
                      window.canvas?.allowClosingTools(currentDesk:true) != false else {return}
                let old = workspace.desk.id
                guard workspace.deleteDesk() else {return}
                window.canvas?.forget(old)
                show(.personal)
            })
        }
        return menu
    }
    func editDesk(copy:Bool?) {
        let title = copy == nil ? L("Переименовать стол", "Rename Desk") : (copy == true ? L("Дублировать стол", "Duplicate Desk") : L("Новый стол", "New Desk"))
        let tip = copy == true ? L("Те же сессии и своя раскладка. Новые процессы не запустятся.", "Same sessions, separate layout. No new processes will start.") : L("Название до 48 символов.", "Up to 48 characters.")
        let action = copy == nil ? L("Сохранить", "Save") : L("Создать", "Create")
        if usesPrismSettings {
            let current = workspace.desk
            let edit = FlowPrompt(title,value:copy == nil ? current.displayName : "",action:action,
                                  placeholder:L("Название стола", "Desk name"),instruction:tip) { [weak self] name in
                if copy == nil && name == current.displayName {return nil}
                if name.count > 48 {return L("Сократи название до 48 символов.", "Use 48 characters or fewer.")}
                guard !name.isEmpty, name.rangeOfCharacter(from:.controlCharacters) == nil else {return L("Введи название стола.", "Enter a desk name.")}
                return self?.workspace.canNameDesk(name) == true ? nil : L("Стол с таким названием уже есть.", "A desk with this name already exists.")
            }
            edit.present(in:window) { [weak self] name in
                guard let self, self.workspace.desk.id == current.id, !isFlowPreview else {return}
                self.applyDeskName(name,copy:copy)
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = tip
        let field = NSTextField(frame:NSRect(x:0,y:0,width:318,height:26))
        if copy == nil {field.stringValue = workspace.desk.displayName}
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle:action)
        alert.addButton(withTitle:L("Отмена", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else {return}
        applyDeskName(field.stringValue,copy:copy)
    }
    private func applyDeskName(_ name:String,copy:Bool?) {
        if copy == nil, name == workspace.desk.displayName {return}
        let ok:Bool
        if let copy {ok = workspace.newDesk(name,copy:copy)}
        else {ok = workspace.renameDesk(name)}
        guard ok else {info(L("Укажи уникальное название от 1 до 48 символов.", "Enter a unique name of 1–48 characters."));return}
        if copy == true {window.canvas?.copyDesk(to:workspace.desk.id)}
        show(.personal)
    }
}
