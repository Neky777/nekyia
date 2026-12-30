import Foundation
import SQLite3

/// Use only an existing conversation label. Never collect terminal input,
/// send a model request or copy a transcript into the workspace.
enum ConversationName {
    static func make(_ source:String) -> String? {
        let raw = source.prefix(640).split(whereSeparator:\.isWhitespace).joined(separator:" ")
        guard raw.count >= 4, !raw.hasPrefix("/"), !raw.hasPrefix("<"),
              raw.range(of:#"(?i)https?://|www\.|[/\\]users[/\\]|[/\\]home[/\\]|@|[a-z0-9_]{25,}|(?:token|password|api[ _-]?key|secret|пароль|токен)\s*[:=]|\x60\x60\x60"#,options:.regularExpression) == nil else {return nil}
        func replace(_ value:String,_ expression:String,_ with:String) -> String {
            value.replacingOccurrences(of:expression,with:with,options:[.caseInsensitive,.regularExpression])
        }
        var text = replace(raw,#"^(?:\[(?:image|изображение)\s*#?\d+\]\s*)+"#,"")
        text = replace(text,#"^(?:(?:привет|здравствуй(?:те)?|эй|хэй|слушай|бро|смотри|так|ок|давай|please|hey|hello|bro|hi|ok|пожалуйста|мне нужно|мне надо|нужно|можешь|can you|could you|i need you to|let['’]s)[\s!,.?—:-]+)+"#,"")
        text = replace(text,#"^(?:(?:у меня )?в (?:этой )?папке (?:этого )?проекта|в текущем проекте|in (?:this|the) project folder)[\s,.:—-]+"#,"")
        guard !text.isEmpty else {return nil}
        let rules = [
            (#"^(?:подготов(?:ь|ить)|настро(?:й|ить)|установ(?:и|ить))\s+(?:рабочее |локальное )?окружение\b.*"#, "Настройка окружения"),
            (#"^(?:set up|configure|prepare) (?:the |my )?(?:local |development )?environment\b.*"#, "Environment setup"),
            (#"^(?:найди|найти|поищи|ищи) (?:мне )?(?:исходники|исходный код)\s+"#, "Исходники "),
            (#"^(?:создай|создать|сделай|сделать|разработай) (?:мне |новый |новую )?"#, ""),
            (#"^(?:исправь|исправить|почини|пофикси|устрани) (?:ошибку |баг )?(?:в |с )?"#, "Исправить "),
            (#"^(?:переработай|переделай|обнови) "#, "Обновить "),
            (#"^(?:create|make|build|implement|design) (?:a |an |the )?"#, ""),
            (#"^fix (?:the |a )?(?:bug in |issue with )?"#, "Fix ")
        ]
        for (pattern,replacement) in rules {
            let next = replace(text,pattern,replacement)
            if text != next { text = next;break }
        }
        text = replace(text,#"(?i)(?:[!?,;:\n]|\.\s|…|\.{3}| (?:на мо[её]м|для того чтобы|чтобы|будем|котор\p{L}*|and then|so that|which|on my)\b).*"#,"")
        let rejected = Set(["хочу","помоги","можно","да","нет","давай","привет","бро","спасибо","ок","окей","что","почему","yes","no","thanks","help","can","ok","fix","исправить","обновить","новая сессия","new session"])
        let stop = Set(["в","на","у","по","к","с","из","за","для","и","но","о","про","от","под","a","the","an","for","on","to","in","of","with","and"])
        var parts:[String] = []
        for w in text.split(separator:" ").prefix(5) {
            guard parts.joined(separator:" ").count + w.count + (parts.isEmpty ? 0 : 1) <= 32 else {break}
            parts.append(w.lowercased() == "nekyia" ? "NEKYIA" : String(w))
        }
        while let w = parts.last, stop.contains(w.lowercased()) { parts.removeLast() }
        let result = parts.joined(separator:" ").trimmingCharacters(in:CharacterSet(charactersIn:" .,:•—–-!?\"«»"))
        guard result.count >= 4, !rejected.contains(result.lowercased()),
              result.contains(where:\.isLetter), !result.hasPrefix("#") else { return nil }
        return result.prefix(1).uppercased() + result.dropFirst()
    }

    // Legacy Codex labels can end at the first 59 characters plus an ellipsis.
    // Only trust that abbreviation when the entire visible part still agrees.
    static func matchesIndex(_ legacy:String, _ indexed:String) -> Bool {
        if legacy == indexed {return true}
        guard legacy.count > 20, legacy.last == "…" else {return false}
        return indexed.hasPrefix(String(legacy.dropLast()))
    }

    static func isPlaceholder(_ title:String, kind:AgentKind) -> Bool {
        if title == kind.title {return true}
        guard title.hasPrefix(kind.title + " ") else {return false}
        let suffix = title.dropFirst(kind.title.count+1)
        return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }
}

extension Session {
    var displayName:String { suggestedName ?? title }
    var canSuggestName:Bool {
        kind != .zsh && specimen == nil && suggestedName == nil && keepName != true &&
            (history != nil || ConversationName.isPlaceholder(title,kind:kind))
    }
}

struct ConversationNameSource {
    let store: HistoryStore
    // Preserve custom names from earlier builds. An imported name must
    // still match the original entry exactly before we shorten it.
    func originals() -> [String:String] {
        guard let rows = (try? store.state())?["sessions"] as? [HistoryStore.Record] else {return [:]}
        var result:[String:String] = [:]
        for row in rows {
            guard let id = row["id"] as? String, let name = row["title"] as? String else {continue}
            let clean = name.components(separatedBy:.controlCharacters).joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
            result[id] = String(clean.prefix(160))
        }
        return result
    }
    func label(_ s:Session, path:String, originals:[String:String]) -> String? {
        guard s.canSuggestName else {return nil}
        let imported = s.history != nil && !ConversationName.isPlaceholder(s.title,kind:s.kind)
        if imported, let history = s.history {
            guard s.title.count > 20 else {return nil}
            if let original = originals[history.source] {
                return original == s.title ? ConversationName.make(s.title) : nil
            }
            // Old entries can disappear from NEKYIA 1. Never match by text alone.
            guard s.kind == .codex, history.valid(.codex) else {return nil}
        }
        var value:String?
        func read(_ row:OpaquePointer) {
            if let t = sqlite3_column_text(row,0) { value = String(cString:t) }
        }
        switch s.kind {
        case .codex:
            guard let marker = s.codexMarker ?? s.history?.conversation,
                  let id = CodexHistory.resolve(marker,in:URL(fileURLWithPath:path),env:store.env),
                  !imported || id == s.history?.conversation else {return nil}
            value = try? CodexIndex.lookup(store.env,
                "SELECT substr(title,1,640) FROM threads WHERE id=? AND cwd=? AND archived=0",[id,path])?.first
        case .opencode:
            for table in ["session_v2","session"] where value == nil {
                HistoryStore.select(store.openCodeDB,"SELECT substr(title,1,640) FROM \(table) WHERE id=? AND directory=? LIMIT 1",[s.historyID,path],row:read)
            }
            if value?.hasPrefix("New session - ") == true {return nil}
        default: return nil
        }
        if imported {
            guard let value, ConversationName.matchesIndex(s.title,value) else {return nil}
            return ConversationName.make(s.title)
        }
        return value.flatMap(ConversationName.make)
    }
}

extension Host {
    func refreshName(_ id:UUID) {
        guard let s = workspace.session(id) else {return}
        root.sidebar.sessionRow(id)?.applyName(s.displayName,onDesk:workspace.pins.contains(id))
        if let project = workspace.owner(id), usesDashboard {
            windows[id]?.updateNameHint(project:project,session:s)
        }
    }

    func suggestNames(for id:UUID? = nil) {
        guard usesDashboard, !testing, !examples else {return}
        let queue:[(Session,String)] = workspace.projects.flatMap { p -> [(Session,String)] in
            guard p.remote == nil, p.station == nil else {return []}
            return p.sessions.compactMap { s -> (Session,String)? in
                guard (id == nil || id == s.id), s.canSuggestName, !nameRequests.contains(s.id) else {return nil}
                if s.history != nil && !ConversationName.isPlaceholder(s.title,kind:s.kind) {
                    guard id == nil, s.title.count > 20 else {return nil}
                } else if s.kind != .opencode && (s.kind != .codex || s.codexMarker == nil) {
                    return nil
                }
                return (s,p.path)
            }
        }
        guard !queue.isEmpty else {return}
        nameRequests.formUnion(queue.map { $0.0.id })
        let env = runtime.environment
        Task { @MainActor [weak self] in
            let labels = await Task.detached(priority:.utility) {
                let source = ConversationNameSource(store:HistoryStore(env))
                let original = queue.contains(where: { $0.0.history != nil }) ? source.originals() : [:]
                return queue.compactMap { s,path -> (Session,String,String)? in
                    guard let name = source.label(s,path:path,originals:original) else {return nil}
                    return (s,path,name)
                }
            }.value
            guard let self else {return}
            self.nameRequests.subtract(queue.map { $0.0.id })
            guard !self.examples else {return}
            var changed = false
            for (s,path,name) in labels where self.workspace.owner(s.id)?.path == path {
                if self.workspace.suggestName(name,for:s) {
                    self.refreshName(s.id)
                    changed = true
                }
            }
            if changed {self.save()}
        }
    }
}
