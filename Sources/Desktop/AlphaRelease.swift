import AppKit
import UniformTypeIdentifiers
import Darwin

/// Keep the export an allowlist of scalars. Never encode Workspace or log output.
struct SupportReport: Encodable {
    let format = 1
    let release: String
    let build: String
    let os: String
    #if arch(arm64)
    let cpu = "arm64"
    #else
    let cpu = "x86_64"
    #endif
    let projects, sessions, terminalViews: Int
    let helpers: [String:Bool]
    var ichorCompiler: String?
    var teamRelease: String?
    var updateLocation: UpdatePackage.Location?
    var defaultRenderer: String?
    var rendererRecovery: Bool?
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

extension Host {
    func exportReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "NEKYIA-diagnostics.json"
        panel.allowedContentTypes = [.json]
        panel.message = L("Версии, счётчики, модули, движок терминала и доступность обновления. Без имён, путей и переписок. Файл останется у тебя.",
                          "Versions, counts, modules, terminal renderer and update access. No names, paths or conversations. Saved locally.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let bin = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
        let helpers = ["nekyia-session","nekyia-team","nekyia-canvas","nekyia-render","prism-workspace","nekyia-relaunch","nekyia-askpass"]
        var report = SupportReport(release:releaseName, build:Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "",
            os:"\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", projects:workspace.projects.count,
            sessions:workspace.projects.reduce(0) { $0 + $1.sessions.count }, terminalViews:windows.count,
            helpers:Dictionary(uniqueKeysWithValues:helpers.map { ($0,FileManager.default.isExecutableFile(atPath:bin.appendingPathComponent($0).path)) }))
        report.ichorCompiler = Bundle.main.object(forInfoDictionaryKey:"NEKYIAIchorCompiler") as? String
        report.teamRelease = Bundle.main.object(forInfoDictionaryKey:"NEKYIATeamRelease") as? String
        report.updateLocation = UpdatePackage.location(Bundle.main.bundleURL)
#if ICHOR
        report.defaultRenderer = usesIchor ? "ICHOR" : "SwiftTerm"
        report.rendererRecovery = rendererRecovery
#else
        report.defaultRenderer = "SwiftTerm"
#endif
        do { try report.encoded().write(to:url,options:.atomic) }
        catch { info(L("Не удалось сохранить диагностику.", "Couldn’t save diagnostics.")) }
    }

    func chooseUpdate() {
        guard !checkingRelease, !stopped, window.attachedSheet == nil else { return }
        let installed = Bundle.main.bundleURL
        switch UpdatePackage.location(installed) {
        case .writable: break
        case .readOnlyVolume:
            info(L("Обновление недоступно на диске только для чтения. Перетащи NEKYIA в «Программы» и открой оттуда.",
                   "This disk is read-only. Drag NEKYIA to Applications and open it there to install updates."))
            return
        case .linked, .notWritable:
            info(L("Открой саму NEKYIA из папки с правом записи, например ~/Applications.",
                   "Open the original NEKYIA app from a writable folder such as ~/Applications."))
            return
        }
        let picker = NSOpenPanel()
        picker.title = L("Установить обновление NEKYIA", "Install NEKYIA Update")
        picker.message = L("Выбери подписанный файл .nekyiaupdate.", "Choose a signed .nekyiaupdate file.")
        if let type = UTType(filenameExtension:"nekyiaupdate") { picker.allowedContentTypes = [type] }
        checkingRelease = true
        Task {
            defer { checkingRelease = false }
            guard await picker.beginSheetModal(for: window) == .OK, !stopped, let file = picker.url else { return }
            do {
                let update = try await verifyUpdate(file, installed: installed)
                var swapped = false
                defer { if !swapped { try? FileManager.default.removeItem(at:update.directory) } }
                guard !stopped, confirm(L("Установить NEKYIA \(update.version)?", "Install NEKYIA \(update.version)?"),
                    L("Подпись проверена. При перезапуске закроются вкладки браузера. Терминалы продолжат работать.",
                      "Signature verified. Restarting closes browser tabs. Terminal processes keep running."),
                    L("Обновить и перезапустить", "Update and Restart")), allowQuit() else {return}
                let helper = Process()
                helper.executableURL = installed.appendingPathComponent("Contents/MacOS/nekyia-relaunch")
                helper.arguments = [String(getpid()),installed.path,update.app.path,String(update.build)]
                guard renamex_np(installed.path,update.app.path,UInt32(RENAME_SWAP)) == 0 else { throw UpdatePackage.Issue.locked }
                swapped = true
                do { try helper.run() }
                catch {
                    if renamex_np(installed.path,update.app.path,UInt32(RENAME_SWAP)) == 0 { swapped = false }
                    throw UpdatePackage.Issue.locked
                }
                shutdown()
                NSApp.terminate(nil)
            } catch is CancellationError {
                return
            } catch UpdatePackage.Issue.current {
                info(L("Эта или более новая сборка уже установлена.", "This build or a newer one is already installed."))
            } catch UpdatePackage.Issue.locked {
                info(L("Не удалось заменить приложение. Запускай NEKYIA из доступной для записи папки вне образа диска.",
                       "Couldn’t replace the app. Run NEKYIA from a writable folder outside the disk image."))
            } catch {
                info(L("Не удалось проверить обновление NEKYIA. Выбери подписанный файл выпуска.",
                       "Couldn’t verify this NEKYIA update. Choose a signed release file."))
            }
        }
    }

    /// Show feedback for slower copies. Cancellation never proceeds to a swap,
    /// even if the background verifier has already finished unpacking.
    private func verifyUpdate(_ file: URL, installed: URL) async throws -> UpdatePackage {
        let progress = NSAlert()
        progress.messageText = L("Проверяем обновление…", "Verifying update…")
        progress.addButton(withTitle: L("Отмена", "Cancel")).keyEquivalent = "\u{1b}"
        let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 260, height: 12))
        bar.isIndeterminate = true
        progress.accessoryView = bar
        let verification = Task.detached(priority: .userInitiated) {
            try UpdatePackage.prepare(file: file, installed: installed)
        }
        let feedback = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !stopped, window.attachedSheet == nil, !Task.isCancelled else { return false }
            bar.startAnimation(nil)
            let response = await progress.beginSheetModal(for: window)
            if response != .stop { verification.cancel() }
            return response != .stop
        }
        let result = await verification.result
        feedback.cancel()
        bar.stopAnimation(nil)
        if progress.window.sheetParent === window { window.endSheet(progress.window, returnCode: .stop) }
        // Wait for dismissal too, so a late Cancel always wins over completion.
        if await feedback.value || stopped {
            if case .success(let update) = result { try? FileManager.default.removeItem(at:update.directory) }
            throw CancellationError()
        }
        return try result.get()
    }
}
