import AppKit

/// Read the catalog served to this particular lead. Neither the installed
/// version nor the existence of a socket proves the CLI received new tools.
@MainActor
final class BridgeStatus: Surface {
    private let label, detail: NSTextField
    private let check = FlowButton()
    private let refresh = FlowButton(L("Обновить инструменты…", "Refresh Tools…"),.secondary)
    private var probe: Task<Void,Never>?
    private var generation = UUID()
    private let channel: ProjectChannel?
    private let leader: UUID?
    var requestRefresh: (() -> Void)?

    init(project: Project, host: Host, preview: Bool) {
        channel = preview ? nil : ProjectChannel(project,host:host)
        leader = project.team?.leader
        label = caption("",13,.medium,host.paint.text)
        detail = caption("",12,.regular,host.paint.secondary)
        super.init()
        frame = CGRect(x:0,y:0,width:752,height:52)
        SettingsInk.rule(self,y:0,width:752)
        label.frame = CGRect(x:0,y:6,width:498,height:21)
        detail.frame = CGRect(x:0,y:27,width:498,height:21)
        check.frame = CGRect(x:506,y:11,width:32,height:32)
        check.image = glyph("arrow.clockwise",size:13)
        check.imagePosition = .imageOnly
        check.toolTip = L("Проверить подключение", "Check connection")
        check.setAccessibilityLabel(check.toolTip)
        check.target = self
        check.action = #selector(reload)
        refresh.frame = CGRect(x:548,y:11,width:204,height:32)
        refresh.target = self
        refresh.action = #selector(ask)
        add(label,detail,check,refresh)
    }
    required init?(coder:NSCoder) { fatalError() }

    func stop() {
        generation = UUID()
        probe?.cancel()
        probe = nil
    }

    func message(_ title: String, _ subtitle: String, action: Bool = false) {
        label.stringValue = title
        detail.stringValue = subtitle
        detail.toolTip = subtitle
        refresh.isHidden = !action
        check.isEnabled = true
    }

    func recheckAfterLaunch() {
        probeConnection(starting:true)
    }

    @objc private func ask() { requestRefresh?() }

    @objc func reload() { probeConnection(starting:false) }

    private func probeConnection(starting: Bool) {
        stop()
        guard let leader else {
            message(L("Команда не подключена","No team connected"),
                    L("Выбери оркестратора во вкладке «Состав».","Choose a lead in Roster."))
            check.isHidden = true
            return
        }
        guard let channel else {
            message(L("Инструменты команды","Team tools"),L("Предпросмотр","Preview"),action:isFlowPreview)
            check.isHidden = true
            return
        }
        message(L("Инструменты команды","Team tools"),L("Проверяем подключение…","Checking connection…"))
        check.isEnabled = false
        let key = generation
        probe = Task { @MainActor [weak self] in
            var data: [String:Any]?
            for attempt in 0..<(starting ? 4 : 1) {
                if starting {
                    do { try await Task.sleep(for:.seconds(attempt + 1)) } catch { return }
                }
                data = try? await channel.call(["op":"bridge_status","leader":leader.uuidString])
                guard !Task.isCancelled, self?.generation == key else { return }
                if let status = data?["status"] as? String, ["current","compatible"].contains(status) { break }
            }
            guard let self else { return }
            switch data?["status"] as? String {
            case "current" where data?["version"] as? String == (Bundle.main.object(forInfoDictionaryKey:"NEKYIATeamRelease") as? String ?? releaseName):
                let n = data?["count"] as? Int ?? 0
                message(L("Инструменты подключены · \(n)","Team tools connected · \(n)"),
                        L("Оркестратор получил актуальный набор инструментов.","The lead received the current tool list."))
            case "compatible" where data?["expected"] as? String == (Bundle.main.object(forInfoDictionaryKey:"NEKYIATeamRelease") as? String ?? releaseName):
                let n = data?["count"] as? Int ?? 0
                message(L("Инструменты совместимы · \(n)", "Compatible tools · \(n)"),
                        L("Можно продолжить. Новый модуль подключится при следующем запуске CLI.", "Keep working. The new helper loads on the next CLI launch."))
                detail.toolTip = data?["version"] as? String
            case "current", "compatible":
                message(L("Версии различаются","Different versions"),
                        L("Проверь версию модуля на сервере.","Check the team helper version on the server."))
            case "outdated":
                message(L("Доступны новые инструменты","New team tools available"),
                        L("Обнови после ответа, когда все исполнители закрыты.","Refresh after the reply, once worker sessions are closed."),action:true)
                if let missing = data?["missing"] as? [String], !missing.isEmpty {
                    detail.toolTip = missing.joined(separator:", ")
                }
            case "unverified":
                message(L("Нужна проверка инструментов","Check the lead’s tools"),
                        L("Старый сеанс или CLI ещё запускается.","This session may predate the update or still be starting."), action:true)
                if let missing = data?["missing"] as? [String], !missing.isEmpty {
                    detail.toolTip = missing.joined(separator:", ")
                }
            case "standby":
                message(L("Ожидание команды","Waiting for a team"),L("Проверь состав команды.","Check the roster."))
            case "offline":
                message(L("Оркестратор не подключён","Lead disconnected"),
                        L("Открой терминал оркестратора и повтори проверку.","Open the lead terminal and check again."))
            default:
                message(L("Инструменты недоступны","Unable to check tools"),
                        L("Проверь соединение и версию модуля.","Check the connection and helper version."))
            }
        }
    }
}

extension Host {
    // Do not silently fall back to an unrelated conversation or the CLI picker.
    func checkedRefreshTarget(_ project: Project) throws -> ProjectTeam {
        let unavailable = ProjectCreation.Issue(L("Сначала открой терминал оркестратора.",
                                                  "Open the lead terminal first."))
        guard !testing, !examples, let active = workspace.project(project.id), let team = active.team,
              project.team == team, active.path == project.path,
              active.remote?.host == project.remote?.host, let session = workspace.session(team.leader),
              let pane = windows[team.leader], pane.available, !pane.opening else { throw unavailable }
        guard pane.activity != .working && pane.activity != .waiting else {
            throw ProjectCreation.Issue(L("Дождись ответа оркестратора.", "Wait for the lead to finish first."))
        }
        let directory = active.remote == nil ? runtime.reports(active.id) : nil
        guard feeds[project.id]?.jobs.contains(where:{ $0.blocksToolRefresh(localDirectory:directory) }) != true else {
            throw ProjectCreation.Issue(L("Дождись исполнителей. Проверь черновики в «Заданиях» и закрой завершённые сессии.",
                                          "Wait for workers. Review drafts in Tasks and close finished sessions."))
        }
        let missing = ProjectCreation.Issue(L("Не удалось подтвердить ID беседы. Терминал оставлен открытым.",
                                              "Couldn’t verify the conversation ID. The terminal is still open."))
        // A changed role must never silently discard a CLI conversation.
        guard ![AgentKind.agentastic, .devin].contains(session.kind) else { throw missing }
        if session.kind == .codex {
            guard let marker = session.codexMarker else { throw missing }
            if active.remote == nil {
                do {
                    guard let id = try CodexHistory.checkedID(marker,in:active.url,env:runtime.environment),
                          session.history.map({ $0.conversation == id }) ?? true else { throw missing }
                } catch is CodexIndex.Unavailable {
                    throw ProjectCreation.Issue(L(
                        "Не удалось прочитать историю Codex. Терминал открыт. Через несколько секунд нажми «Обновить инструменты…» ещё раз.",
                        "Couldn’t read Codex history. The terminal is still open. Try Refresh Tools again in a few seconds."))
                }
            } else if UUID(uuidString:marker) == nil { throw missing }
        }
        if session.kind == .claude, active.remote == nil,
           runtime.launch(session,in:active.url,picker:false)?.arguments.contains("--resume") != true {
            throw missing
        }
        return team
    }
}
