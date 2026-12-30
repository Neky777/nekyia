import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

extension Host {
    func showMobile() {
        if let settingsPanel { settingsPanel.select(.remote) }
        else { settingsPanel = SettingsPanel(host:self,section:.remote) }
        settingsPanel?.present()
    }
}

@MainActor
final class RemotePage: NSObject {
    private weak var host: Host?
    private let share: MobileShare
    private let top: CGFloat
    private let readOnly = caption(L("Только просмотр","View only"),12,.medium,SettingsInk.secondary)
    private let writing = settingsAgentBox(L("Отправлять сообщения агентам и менять планы",
                                             "Send messages to agents and edit plans"))
    private let creating = settingsAgentBox(L("Создавать новые проекты и запускать в них агента",
                                              "Create new projects and start their agents"))
    private let folder = caption("",12,.regular,SettingsInk.secondary)
    private let status = caption("",15,.semibold,SettingsInk.foreground)
    private let action = FlowButton("",.primary)
    private let details = NSTextField(wrappingLabelWithString:"")
    private let note = NSTextField(wrappingLabelWithString:"")
    private let image = NSImageView()
    private let digits = NSTextField(labelWithString:"")
    private let copyAddress = FlowButton(L("Скопировать адрес","Copy address"),.secondary)
    private weak var displayedGate: MobileGate?
    private var displayedParent: URL?

    init(_ page:Surface, host:Host) {
        self.host = host
        top = page.bounds.height - 270
        share = host.mobile ?? MobileShare(host:host)
        super.init()
        host.mobile = share

        let scope = caption(L("Все проекты","All projects"),14,.semibold,SettingsInk.foreground)
        let access = caption(L("Просмотр открытых терминалов, отчётов команды и планов.",
                               "View open terminals, team reports and plans."),12,.regular,SettingsInk.secondary)
        scope.frame = CGRect(x:0,y:3,width:300,height:21)
        readOnly.frame = CGRect(x:310,y:5,width:210,height:19)
        readOnly.alignment = .right
        access.frame = CGRect(x:0,y:28,width:520,height:20)
        writing.frame = CGRect(x:0,y:58,width:520,height:27)
        creating.frame = CGRect(x:0,y:92,width:520,height:27)
        for box in [writing,creating] {
            box.state = .off
            box.target = self
            box.action = #selector(updatePermissions)
        }
        let icon = NSImageView()
        icon.image = glyph("folder",size:13)
        icon.contentTintColor = SettingsInk.secondary
        icon.frame = CGRect(x:24,y:122,width:16,height:16)
        folder.frame = CGRect(x:46,y:121,width:474,height:19)
        folder.lineBreakMode = .byTruncatingMiddle
        page.add(scope,readOnly,access,writing,creating,icon,folder)

        // Both settings layouts use a 520 pt column. Leave room for the full QR
        // and its quiet zone even in the shorter preview window.
        SettingsInk.rule(page,y:top)
        status.frame = CGRect(x:0,y:top+24,width:302,height:24)
        action.frame = CGRect(x:312,y:top+17,width:208,height:36)
        action.target = self
        action.action = #selector(toggle)
        action.isEnabled = !host.testing
        details.textColor = PrismChrome.primary
        note.textColor = SettingsInk.secondary
        image.frame = CGRect(x:0,y:top+74,width:184,height:184)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setAccessibilityLabel(L("QR-код для подключения iPhone","iPhone pairing QR code"))
        digits.font = .monospacedDigitSystemFont(ofSize:22,weight:.medium)
        digits.textColor = SettingsInk.foreground
        copyAddress.target = self
        copyAddress.action = #selector(copyURL)
        page.add(status,action,details,note,image,digits,copyAddress)

        share.onChange = { [weak self] in self?.refresh(resetPermissions:true) }
    }

    @objc private func updatePermissions() {
        readOnly.isHidden = writing.state == .on || creating.state == .on
    }

    func refresh(resetPermissions:Bool = false) {
        guard let host else { return }
        let active = share.active
        if active || resetPermissions {
            writing.state = active && share.writable ? .on : .off
            creating.state = active && share.canCreate ? .on : .off
        }
        writing.isEnabled = !active
        creating.isEnabled = !active
        // A paired phone keeps the folder approved at setup, even if General changes.
        if !active || displayedParent == nil {
            let parent = host.projectParent
            if !active && displayedParent != parent { creating.state = .off }
            displayedParent = parent
            folder.stringValue = isSettingsPreview ? "~/Developer" : (parent.path as NSString).abbreviatingWithTildeInPath
            folder.toolTip = isSettingsPreview ? folder.stringValue : parent.path
            folder.setAccessibilityLabel(L("Папка новых проектов","New projects folder") + " · " + folder.stringValue)
        }
        updatePermissions()
        refreshConnection()
    }

    private func refreshConnection() {
        details.font = Prism.font(13)
        note.font = Prism.font(12)
        action.font = Prism.font(13,.medium)
        copyAddress.font = action.font
        if share.active, let gate = share.gate, let link = gate.link, let code = gate.code {
            if displayedGate !== gate {
                displayedGate = gate
                image.image = Self.qr(link)
                copyAddress.title = L("Скопировать адрес","Copy address")
            }
            status.stringValue = image.image == nil ? L("Введи код на iPhone","Enter code on iPhone")
                                                     : L("Сканируй камерой iPhone","Scan with your iPhone")
            details.stringValue = image.image == nil
                ? L("Скопируй адрес, открой его в Safari на iPhone и введи код.",
                    "Copy the address, open it in Safari on your iPhone and enter the code.")
                : L("Подтверди подключение в Safari. Или открой адрес на iPhone и введи код. Не пересылай его.",
                    "Confirm in Safari. Or open the address on your iPhone and enter the code. Keep it private.")
            let until = gate.pairingDeadline.formatted(date:.omitted,time:.standard)
            note.stringValue = L("Код действует до \(until)","Code expires at \(until)")
            digits.stringValue = String(code.prefix(4)) + "  " + code.suffix(4)
            action.title = L("Отменить","Cancel")
        } else {
            displayedGate = nil
            image.image = nil
            digits.stringValue = ""
            if share.active, share.gate?.paired == true {
                status.stringValue = L("iPhone подключён","iPhone connected")
                details.stringValue = L("Можно закрыть настройки. Доступ действует до 12 часов, пока Mac не спит и NEKYIA открыта.",
                                        "You can close Settings. Access lasts up to 12 hours while your Mac is awake and NEKYIA is running.")
                note.stringValue = L("Чтобы изменить права, отзови доступ и подключи iPhone заново.",
                                     "To change permissions, revoke access and reconnect your iPhone.")
                action.title = L("Отозвать доступ","Revoke access")
            } else if share.active {
                status.stringValue = L("Подключение…","Connecting…")
                details.stringValue = L("Проверяю Tailscale и HTTPS на этом Mac.","Checking Tailscale and HTTPS on this Mac.")
                note.stringValue = L("Оставь настройки открытыми до подключения iPhone.",
                                     "Keep Settings open until your iPhone connects.")
                action.title = L("Отменить","Cancel")
            } else {
                status.stringValue = L("Доступ выключен","Mobile access is off")
                details.stringValue = share.failure ?? L(
                    "Подключи Mac и iPhone к одной сети Tailscale. Нажми «Подключить iPhone» и отсканируй QR-код камерой телефона. Подтверди подключение в Safari.",
                    "Connect your Mac and iPhone to the same Tailscale network. Click Connect iPhone, scan the QR code with the camera and confirm in Safari.")
                note.stringValue = L("Для уведомлений до подключения выбери в Safari «Поделиться» → «На экран Домой». Открой NEKYIA с иконки и введи код с Mac.",
                                     "For alerts, use Share → Add to Home Screen in Safari before pairing. Open NEKYIA from its icon and enter the code from your Mac.")
                action.title = share.failure == nil ? L("Подключить iPhone","Connect iPhone") : L("Повторить","Try again")
            }
        }
        let pairing = displayedGate != nil
        image.isHidden = image.image == nil
        digits.isHidden = !pairing
        copyAddress.isHidden = !pairing || share.address == nil
        let x: CGFloat = image.isHidden ? 0 : 206
        details.frame = CGRect(x:x,y:top+74,width:520-x,height:pairing ? 82 : 96)
        digits.frame = CGRect(x:x,y:top+158,width:314,height:30)
        note.frame = pairing ? CGRect(x:x,y:top+190,width:520-x,height:20)
                             : CGRect(x:0,y:top+175,width:520,height:78)
        copyAddress.frame = CGRect(x:x,y:top+218,width:190,height:34)
        status.setAccessibilityLabel(status.stringValue)
        action.setAccessibilityLabel(action.title)
    }

    func panelClosed() {
        guard share.gate?.paired != true else { return }
        if share.active { share.stop() }
        writing.state = .off
        creating.state = .off
        updatePermissions()
    }

    @objc private func toggle() {
        if share.active { share.stop(); return }
        guard let host, !host.testing else { return }
        if creating.state == .on && displayedParent != host.projectParent {
            refresh()
            return
        }
        share.start(write:writing.state == .on,create:creating.state == .on)
    }

    @objc private func copyURL() {
        // Only copy the base address. The one-use ticket stays in the QR.
        guard let gate = displayedGate, !gate.expired(), gate.code != nil,
              let address = share.address, address.fragment == nil else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(address.absoluteString,forType:.string) {
            copyAddress.title = L("Адрес скопирован","Address copied")
        }
    }

    private static func qr(_ link:URL) -> NSImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(link.absoluteString.utf8)
        generator.correctionLevel = "M"
        guard let code = generator.outputImage else { return nil }
        let square = code.extent.insetBy(dx:-4,dy:-4)
        let padded = code.composited(over:CIImage(color:.white).cropped(to:square))
        let scaled = padded.transformed(by:CGAffineTransform(scaleX:10,y:10))
        guard let pixels = CIContext().createCGImage(scaled,from:scaled.extent) else { return nil }
        return NSImage(cgImage:pixels,size:NSSize(width:184,height:184))
    }
}
