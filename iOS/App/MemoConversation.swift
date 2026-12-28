import Foundation

enum MemoCallStatus: Equatable {
    case off, ready, searching, matched(Int), missing, review, unavailable, blocked
    case confirmation, saved, forgotten, selected, timedOut
    case workspaceSaved, pendingApproval, duplicate, needsReview
    var label: String {
        switch self {
        case .confirmation: "Waiting for your confirmation"
        case .saved: "Saved in personal memory"
        case .workspaceSaved: "Saved in NiuMemo"
        case .pendingApproval: "Pending approval in NiuMemo"
        case .duplicate: "Matching entry already exists"
        case .needsReview: "Check similar memories in NiuMemo"
        case .forgotten: "Personal memory removed"
        case .selected: "Choice preview · nothing submitted"
        case .timedOut: "NiuMemo timed out"
        case .off: "Call memory off"
        case .ready: "NiuMemo ready"
        case .searching: "Checking NiuMemo…"
        case .matched(let count): count == 1 ? "1 memory found" : "\(count) memories found"
        case .missing: "No matching memory"
        case .review: "Review draft after call"
        case .unavailable: "NiuMemo unavailable"
        case .blocked: "Memory request skipped"
        }
    }
}

struct MemoResponse {
    let speech: String
    let continueTask: Bool
    // Only these app-defined values may be used for an unrelated AI request.
    // Raw memory text, URLs, instructions and identifiers never become a prompt.
    enum Preference: String {
        case window = "window seat", aisle = "aisle seat"
        case hotOatNoSyrup = "hot oat latte without syrup"
        case oat = "oat latte", latte = "latte", espresso, americano, cappuccino

        var prompt: String {
            "Optional saved preference for this request only: \(rawValue). Follow the owner’s current request and require the usual confirmations."
        }
    }
    var preference: Preference?
    var localSeat: String?

    static func requiresPreference(_ words: String) -> Bool {
        let lower = words.lowercased()
        return ["上次", "之前", "同一家", "照旧", "照舊", "平时", "平時", "习惯", "習慣", "偏好", "继续", "繼續", "接着", "接著",
                "last time", "as before", "same as", "previous", "usual", "normally", "preference", "yesterday", "resume", "continue"].contains(where: lower.contains)
    }
}

/// One instance per call. The follow-up is a short-lived search topic, never
/// a cached answer. Every answer must pass a fresh server-side permission check,
/// except the few facts on the owner's card. Those were read with this call's
/// grant, are checked again after a minute and end with the grant.
@MainActor final class MemoConversation {
    // Volatile, grant-scoped timing only. Never store text, audio or memory IDs.
    func record(_ message: String, since start: TimeInterval) {
        guard let consent, enabled else { return }
        let ms = Int(max(0, ProcessInfo.processInfo.systemUptime - start) * 1000)
        client.lastResult = (consent, message + " · " + String(ms) + " ms")
    }

    private let client: NiuMemoClient
    private let consent: UUID?
    private var workspace: MemoWorkspace?
    private var preparation: Task<MemoWorkspace?, Never>?
    private var review: (edit: MemoPersonalEdit, expires: TimeInterval)?
    private var seatSource: (id: UUID, version: Int?, expires: TimeInterval)?
    private var previous: (query: String, at: TimeInterval)?
    private var ended = false
    private var sequence = 0
    private var pending: Task<MemoResponse?, Never>?
    private let clock: () -> TimeInterval
    private var details: (card: MemoCard, space: MemoWorkspace, at: TimeInterval)?
    private var renewal: Task<Void, Never>?
    /// The owner's own details. Gone as soon as access is.
    var card: MemoCard? { enabled ? details?.card : nil }
    var onStatus: ((MemoCallStatus) -> Void)?
    private(set) var status: MemoCallStatus { didSet { onStatus?(status) } }
    var enabled: Bool { !ended && consent != nil && client.callID == consent }
    var draft: String? { enabled ? client.pendingCallDraft : nil }
    var allowsHints: Bool { enabled && client.sharePreferences }

    /// The model that runs the phone may be given a few notes for its task.
    var allowsNotes: Bool { enabled && client.shareNotes }
    /// What a task leans on in the owner's notes. Nil for anything else, and for
    /// what is answered on this phone.
    func topic(_ words: String) -> String? {
        guard allowsNotes, personalCommand(words) == nil, case .preference(let query)? = plan(words) else { return nil }
        return query
    }
    /// Short, current and without anything `MemoPrivacy` keeps here. Nil when they couldn't be read.
    func notes(_ query: String, limit: Int) async -> [String]? {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard allowsNotes, limit > 0, !query.isEmpty, !MemoVoiceIntent.sensitive(query) else { return nil }
        if workspace == nil {
            prepare()
            let space = await preparation?.value
            guard allowsNotes, !Task.isCancelled else { return nil }
            workspace = space
        }
        guard let workspace, let rows = try? await client.recall(query, in: workspace, voice: MemoPersonal.filter(query, query: query)),
              allowsNotes, !Task.isCancelled else { return nil }
        return Array(rows.lazy.filter { !$0.stale && !$0.disputed }.compactMap { row -> String? in
            guard let text = MemoPrivacy.cloud(row) else { return nil }
            return (row.updatedAt.map { String($0.prefix(10)) + " " } ?? "") + String(row.title.prefix(80)) + ": " + String(text.prefix(400))
        }.prefix(limit))
    }

    init(client: NiuMemoClient, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.client = client
        self.clock = clock
        do {
            consent = try client.loadCallSetting()
            status = consent == nil ? .off : .ready
        } catch {
            consent = nil
            status = .unavailable
        }
    }

    // Called while the call is connecting. Fetch capability metadata only.
    // Results are scoped to this grant and do not authorize future reads.
    func prepare() {
        guard enabled, let id = client.callWorkspaceID, workspace == nil, preparation == nil else { return }
        preparation = Task { [client] in
            (try? await client.restore())?.first { $0.id == id }
        }
    }

    func prefetch(_ receive: @escaping @MainActor (MemoPageResult) -> Void) -> Task<Void, Never>? {
        guard enabled else { return nil }
        prepare()
        let ready = preparation
        return Task { [weak self] in
            let prepared = await ready?.value
            guard let self, !Task.isCancelled, enabled, let space = workspace ?? prepared,
                  let recent = try? await client.searchPage("", in: space, voice: MemoSearchFilter()),
                  !Task.isCancelled, enabled else { return }
            receive(recent)
            await readCard(recent, in: space)
        }
    }

    /// Notes about the owner may be older than the newest twenty.
    private static let aboutOwner = ["姓名", "名字", "邮箱", "手机", "地址", "生日", "email", "phone"]
    private func readCard(_ recent: MemoPageResult, in space: MemoWorkspace) async {
        var rows = recent.memories
        if recent.nextCursor != nil {
            guard let more = try? await client.searchPage("", in: space, voice: MemoSearchFilter(focus: Self.aboutOwner)), enabled else { return }
            rows += more.memories
        }
        details = (MemoCard(rows), space, clock())
    }
    /// Answers at once, and looks again behind it. A failed look ends the card.
    private func renewCard() {
        guard renewal == nil, let details, clock() - details.at > 60 else { return }
        let space = details.space
        renewal = Task { [weak self, client] in
            let recent = try? await client.searchPage("", in: space, voice: MemoSearchFilter())
            guard let self else { return }
            renewal = nil
            if let recent, enabled { await readCard(recent, in: space) } else { self.details = nil }
        }
    }

    func cancelTurn(clearTopic: Bool = false) {
        sequence &+= 1
        pending?.cancel()
        pending = nil
        if clearTopic { previous = nil; review = nil; seatSource = nil }
        if status == .searching { status = enabled ? .ready : .unavailable }
    }

    func forwardedCommand(since start: TimeInterval) {
        if enabled && status != .ready { status = .ready }
        record("Ordinary command forwarded", since: start)
    }

    func end() {
        ended = true
        preparation?.cancel()
        preparation = nil
        renewal?.cancel()
        details = nil
        cancelTurn(clearTopic: true)
        workspace = nil
        onStatus = nil
        status = .off
    }

    func plan(_ words: String) -> MemoTurn? {
        guard !ended else { return nil }
        if words.contains("一条") || words.contains("正文") || words.hasPrefix("Read ") || words.hasPrefix("read ") {
            let sentence = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if ["读一条记忆", "读一条我的记忆", "读一下最新一条记忆", "读出最新一条记忆", "朗读正文", "读最新一条记忆", "read the latest memory", "read one memory"].contains(sentence) { return .recent }
        }
        if card?.answer(words) != nil { return .lookup(words) }
        if let command = personalCommand(words) {
            switch command {
            case .resume, .history: return MemoVoiceIntent.route(words) ?? .lookup(words)
            case .chooseSeat: return .preference("seat 座位")
            default: return .remember("")
            }
        }
        if MemoVoiceIntent.sensitive(words) && MemoVoiceIntent.isMemoryRequest(words) { return .lookup("") }
        let topic = previous.flatMap { clock() - $0.at < 75 ? $0.query : nil }
        if let turn = MemoVoiceIntent.route(words, following: topic) {
            if case .preference = turn, consent == nil { return nil }
            return turn
        }
        // An ambiguous or compound memory request must not fall through
        // to model/device execution. Ask the owner for a focused question.
        if MemoVoiceIntent.isMemoryRequest(words) { return .lookup("") }
        return nil
    }

    private func personalCommand(_ words: String) -> MemoPersonal.Command? {
        guard consent != nil, let command = MemoPersonal.parse(words) else { return nil }
        switch command {
        case .save where !client.canPersonal:
            if case .remember = MemoVoiceIntent.route(words) { return nil }
            return command
        case .chooseSeat where !client.localChoices: return nil
        case .explain where seatSource == nil: return nil
        default: return command
        }
    }

    // A reader gets a resolved, consent-scoped workspace only inside this
    // turn's existing cancellation, authorization and deadline boundary.
    typealias Reader = @MainActor (NiuMemoClient, MemoWorkspace) async throws -> (speech: String, matches: Int)
    func respond(to words: String, reader: Reader? = nil) async -> MemoResponse? {
        cancelTurn()
        if let line = card?.answer(words) {
            previous = nil; review = nil; seatSource = nil
            status = .matched(1)
            renewCard()
            return MemoResponse(speech: line, continueTask: false)
        }
        guard let turn = plan(words) ?? (reader == nil ? nil : .lookup(words)) else {
            previous = nil
            review = nil
            seatSource = nil
            if enabled { status = .ready }
            return nil
        }
        let command = personalCommand(words)
        switch command {
        case .confirm: seatSource = nil
        case .explain: review = nil
        default: review = nil; seatSource = nil
        }
        let zh = MemoVoiceIntent.chinese(words)
        let preference: Bool
        if case .preference = turn { preference = true } else { preference = false }
        guard !MemoVoiceIntent.sensitive(words) else {
            previous = nil
            status = .blocked
            return MemoResponse(speech: zh ? "请勿在记忆中使用密码或其他敏感信息。" :
                "Keep passwords and sensitive data out of memories.", continueTask: false)
        }
        guard enabled else {
            previous = nil
            status = consent == nil ? .off : .unavailable
            if consent == nil {
                return MemoResponse(speech: zh ? "这通通话没有启用 NiuMemo。请在 NiuDive 的 NiuMemo 设置中开启通话记忆。" :
                    "NiuMemo isn’t enabled for this call. Turn on call memory in NiuDive’s NiuMemo settings.", continueTask: false)
            }
            return Self.unavailable(zh: zh)
        }
        if case .lookup("") = turn {
            previous = nil
            status = .blocked
            return MemoResponse(speech: zh ? "请单独说出要查的内容。" :
                "Ask about a single memory, separately from other actions.", continueTask: false)
        }
        let number = sequence
        status = .searching
        let task = Task { [weak self] in
            try? await self?.resolve(turn, words: words, command: command, zh: zh, preference: preference, sequence: number, reader: reader)
        }
        pending = task
        let timer = Task {
            do { try await Task.sleep(for: .seconds(preference ? 3 : 8)) } catch { return }
            if number == sequence { preparation?.cancel() }
            task.cancel()
        }
        defer { timer.cancel() }
        let reply = await withTaskCancellationHandler {
            await task.value
        } onCancel: { task.cancel() }
        guard number == sequence, !ended else { return nil }
        pending = nil
        if Task.isCancelled {
            previous = nil
            status = enabled ? .ready : .unavailable
            return nil
        }
        guard let reply, enabled, !task.isCancelled else {
            previous = nil
            workspace = nil
            if case .confirm = command {
                status = .unavailable
                return MemoResponse(speech: zh ? "没能确认操作结果。请先打开个人记忆核实。" : "Check personal memories before trying again. The outcome is unknown.", continueTask: false)
            }
            if case .remember(let note) = turn, !note.isEmpty, client.canWrite {
                status = task.isCancelled ? .timedOut : .unavailable
                return MemoResponse(speech: zh ? "没能确认是否保存，请先在 NiuMemo 查看记忆和待审核列表。" :
                    "I couldn’t confirm the save. Check NiuMemo and pending approvals before trying again.", continueTask: false)
            }
            if task.isCancelled {
                status = .timedOut
                return MemoResponse(speech: zh ? "记忆查询超时，请稍后重试。" : "NiuMemo timed out. Try again later.", continueTask: false)
            }
            status = .unavailable
            return Self.unavailable(zh: zh)
        }
        if preference, reply.continueTask, reply.preference == nil, MemoResponse.requiresPreference(words) {
            return MemoResponse(speech: reply.speech + (zh ? " 请告诉我下一步怎么做。" :
                " Tell me what to do next."), continueTask: false)
        }
        return reply
    }

    private static func unavailable(zh: Bool) -> MemoResponse {
        MemoResponse(speech: zh ? "暂时无法读取记忆，请检查连接和授权。" :
            "I couldn’t access NiuMemo. Check your connection and access.", continueTask: false)
    }

    private func resolve(_ turn: MemoTurn, words: String, command: MemoPersonal.Command?, zh: Bool, preference: Bool, sequence number: Int, reader: Reader?) async throws -> MemoResponse? {
        guard let consent, enabled, let id = client.callWorkspaceID, number == sequence else { return nil }
        if let preparation {
            let space = await preparation.value
            guard enabled, number == sequence, !Task.isCancelled else { return nil }
            self.preparation = nil
            workspace = space
        }
        let needsFreshWorkspace: Bool
        switch turn {
        case .status, .recent: needsFreshWorkspace = true
        case .remember: needsFreshWorkspace = workspace == nil || (command == nil && workspace?.isSolo != true)
        case .lookup, .preference: needsFreshWorkspace = workspace == nil
        }
        if needsFreshWorkspace {
            let list = try await client.restore()
            guard enabled, number == sequence, !Task.isCancelled,
                  let space = list?.first(where: { $0.id == id }) else { return nil }
            workspace = space
        }
        guard let workspace, workspace.id == id, enabled, number == sequence, !Task.isCancelled else { return nil }
        if let command {
            previous = nil
            return try await resolvePersonal(command, words: words, in: workspace, zh: zh, sequence: number)
        }
        switch turn {
        case .status:
            previous = nil
            status = .ready
            return MemoResponse(speech: zh ? "NiuDive 已连接到 NiuMemo。你可以直接问我有关记忆的问题。" :
                "Yes. NiuDive is connected to NiuMemo for this call. You can ask about a memory directly.", continueTask: false)
        case .recent:
            previous = nil
            let rows = try await client.search("", in: workspace, voice: MemoSearchFilter())
            guard number == sequence, enabled, !Task.isCancelled else { return nil }
            if ["读一条", "读出内容", "念一条", "朗读正文", "最新一条", "read the latest", "read one memory"].contains(where: words.lowercased().contains),
               let row = rows.first(where: { !$0.disputed && !$0.stale && MemoPrivacy.playable($0) != nil }) {
                status = .matched(1)
                return MemoResponse(speech: MemoVoiceIntent.reply([row], question: zh ? "记忆" : "memory"), continueTask: false)
            }
            let titles = MemoVoiceIntent.recentTitles(rows)
            status = titles.isEmpty ? .missing : .matched(titles.count)
            guard !titles.isEmpty else {
                return MemoResponse(speech: zh ? "暂无可朗读的近期记忆标题。你可以问一条具体的记忆。" :
                    "There are no recent titles I can read aloud. You can ask about a specific memory.", continueTask: false)
            }
            let speech = zh ? "近期的记忆标题有：\(titles.joined(separator: "、"))。" :
                "Recent memory titles include \(titles.joined(separator: "; "))."
            return MemoResponse(speech: speech, continueTask: false)
        case .remember(let words):
            previous = nil
            guard client.canWrite else {
                status = .blocked
                return MemoResponse(speech: zh ? "如需记录，请在通话结束后开启记忆提议。" :
                    "Enable proposals in NiuMemo after the call to save new memories.", continueTask: false)
            }
            if workspace.isSolo == true {
                let title = String(words.prefix(48))
                let result = try await client.propose(title: title, content: words, in: workspace, requireSolo: true)
                guard enabled, number == sequence, !Task.isCancelled, client.callWorkspaceID == id else { return nil }
                switch result {
                case .saved:
                    details = nil
                    status = .workspaceSaved
                    return MemoResponse(speech: zh ? "记住了，已保存到 NiuMemo。" : "Saved in NiuMemo.", continueTask: false)
                case .pending:
                    status = .pendingApproval
                    return MemoResponse(speech: zh ? "已提交到 NiuMemo，等待审核。" : "Submitted to NiuMemo for approval.", continueTask: false)
                case .duplicate:
                    status = .duplicate
                    return MemoResponse(speech: zh ? "已有相同的记忆或待审核记录，没有重复添加。" :
                        "A matching memory or proposal already exists. I didn’t add another.", continueTask: false)
                case .needsReview:
                    status = .needsReview
                    return MemoResponse(speech: zh ? "发现相似记忆，请在 NiuMemo 核对，暂未保存。" :
                        "A similar memory needs review in NiuMemo. Nothing saved.", continueTask: false)
                case .soloRequired:
                    self.workspace = nil
                }
            }
            let saved = client.stageCallDraft(words, for: consent)
            status = .review
            let text: String
            if saved {
                text = zh ? "这个工作区可能与他人共享。仅保留了草稿，十五分钟后过期。请结束通话后尽快确认。" :
                    "This workspace may be shared. Review the draft in NiuMemo after the call. It expires in fifteen minutes."
            } else {
                text = zh ? "已有待确认草稿，这条没有保存。" :
                    "Review the existing draft first. I didn’t save this one."
            }
            return MemoResponse(speech: text, continueTask: false)
        case .lookup(let query), .preference(let query):
            if case .lookup = turn, let reader {
                let answer = try await reader(client, workspace)
                guard enabled, number == sequence, !Task.isCancelled else { return nil }
                // Only keep the topic of a successful question, never an answer.
                previous = answer.matches > 0 ? (String(query.prefix(180)), clock()) : nil
                status = answer.matches > 0 ? .matched(answer.matches) : .missing
                return MemoResponse(speech: answer.speech, continueTask: false)
            }
            let matches = try await client.recall(query, in: workspace, voice: MemoPersonal.filter(words, query: query))
            guard number == sequence, enabled, !Task.isCancelled else { return nil }
            let safe = matches.compactMap(MemoPrivacy.playable).filter {
                !MemoVoiceIntent.isResume(words) || ($0.state != "done" && $0.state != "cancelled")
            }
            let personal = safe.filter { $0.kind == "preference" }
            let source = preference && !personal.isEmpty ? personal : safe
            let found = preference ? source.filter { !$0.stale && !$0.disputed } : source
            previous = found.isEmpty ? nil : (String(query.prefix(180)), clock())
            status = found.isEmpty ? .missing : .matched(found.count)
            let speech = MemoVoiceIntent.reply(found, question: zh ? "记忆" : "memory", focus: query)
            let hint = preference && allowsHints ? Self.hint(found, for: query) : nil
            return MemoResponse(speech: speech, continueTask: preference, preference: hint)
        }
    }


    private func resolvePersonal(_ command: MemoPersonal.Command, words: String, in space: MemoWorkspace,
                                 zh: Bool, sequence number: Int) async throws -> MemoResponse? {
        func valid() -> Bool { enabled && number == sequence && !Task.isCancelled }
        func answer(_ text: String, _ state: MemoCallStatus) -> MemoResponse? {
            guard valid() else { return nil }
            status = state
            return MemoResponse(speech: text, continueTask: false)
        }
        func exact(_ kind: String, _ key: String) async throws -> MemoEntry? {
            let filter = MemoSearchFilter(kind: kind, personalOnly: true, key: key)
            let rows = try await client.search("", in: space, voice: filter)
            guard valid(), rows.count <= 1, rows.allSatisfy({ $0.kind == kind && $0.key == key && $0.isPersonal }) else {
                throw CancellationError()
            }
            return rows.first
        }
        switch command {
        case .cancel:
            return answer(zh ? "这次不保存。" : "Nothing saved.", .ready)
        case .confirm(let remove):
            let current = review
            review = nil
            guard let current, current.expires > clock(), current.edit.removing == remove,
                  client.canPersonal, valid() else {
                return answer(zh ? "没有相符的待确认操作。" : "There is no matching change to confirm.", .blocked)
            }
            let applied = try await client.commitConfirmed(current.edit, in: space)
            guard applied else {
                return answer(zh ? "记录已变化，请重新核对。" : "This record changed. Please review it again.", .blocked)
            }
            return remove ? answer(zh ? "已从个人记忆移除。" : "Removed from personal memory.", .forgotten)
                          : answer(zh ? "已记住。" : "Saved to personal memory.", .saved)
        case .save(var edit):
            guard client.canPersonal else {
                return answer(zh ? "请先在记忆页面单独授权个人记忆。" : "Enable personal memories in NiuMemo first.", .blocked)
            }
            edit.replacing = try await exact(edit.kind, edit.key)
            guard valid() else { return nil }
            let action = edit.replacing == nil ? (zh ? "保存" : "Save") : (zh ? "更新" : "Update")
            review = (edit, clock() + 60)
            return answer(zh ? "\(action)个人记忆，\(edit.title)，\(edit.content)。请说“确认保存”或“取消保存”。"
                          : "\(action) personal memory, \(edit.title), \(edit.content). Say confirm save or cancel save.", .confirmation)
        case .forget(let kind, let key):
            guard client.canPersonal, !key.isEmpty else {
                return answer(zh ? "请打开个人记忆，选择需要移除的条目。" : "Choose an item to remove in Personal memories.", .blocked)
            }
            guard let row = try await exact(kind, key), MemoVoiceIntent.safeForPlayback(row) else {
                return answer(zh ? "没有找到对应的个人偏好。" : "No matching personal preference.", .missing)
            }
            guard valid() else { return nil }
            var edit = MemoPersonalEdit(kind: kind, key: key, title: row.title, content: row.content)
            edit.replacing = row
            edit.removing = true
            review = (edit, clock() + 60)
            return answer(zh ? "移除个人记忆中的\(row.title)。请说“确认忘记”或“取消忘记”。"
                          : "Remove \(row.title) from personal memory. Say confirm forget or cancel forget.", .confirmation)
        case .chooseSeat(let override):
            // A local, reversible selection preview only. Neither the saved
            // value nor generated commands are sent as owner text to Skydive.
            var window = override == "window"
            if override == nil {
                let rows: [MemoEntry]
                if client.canPersonal, let row = try await exact("preference", MemoPersonal.seat) {
                    rows = [row]
                } else {
                    guard valid() else { return nil }
                    rows = try await client.recall("座位 seat", in: space, voice: MemoSearchFilter())
                }
                let safe = rows.filter { !$0.stale && !$0.disputed && MemoVoiceIntent.safeForPlayback($0) }
                guard valid(), safe.count == 1, let row = safe.first,
                      let choice = Self.hint(safe, for: "seat"), choice == .window || choice == .aisle else {
                    return answer(zh ? "没有唯一可用的偏好。这次靠窗还是过道？" : "No clear preference. Window or aisle this time?", .missing)
                }
                window = choice == .window
                seatSource = (row.id, row.version, clock() + 75)
            }
            let option = window ? (zh ? "靠窗" : "a window") : (zh ? "过道" : "an aisle")
            var selection = answer(zh ? "本次预选\(option)，未提交。" : "Previewing \(option) seat. Nothing submitted.", .selected)
            selection?.localSeat = window ? "window" : "aisle"
            return selection
        case .explain:
            guard let source = seatSource, source.expires > clock() else {
                return answer(zh ? "请重新选择座位。" : "Please select a seat again.", .missing)
            }
            let rows = try await client.search("座位 seat", in: space, voice: MemoSearchFilter())
            guard let row = rows.first(where: { $0.id == source.id && $0.version == source.version }),
                  !row.stale, !row.disputed, MemoVoiceIntent.safeForPlayback(row) else {
                return answer(zh ? "原来的依据已变化，请重新查询。" : "The source changed. Check again.", .missing)
            }
            let date = row.updatedAt.map { String($0.prefix(10)) } ?? ""
            return answer(zh ? "依据是\(date)的\(row.title)。" : "I used \(row.title), updated \(date).", .matched(1))
        case .resume, .history:
            let resume: Bool
            if case .resume = command { resume = true } else { resume = false }
            let s = words.lowercased()
            let kind = ["承诺","任务","commitment","task"].contains(where: s.contains) ? "task" :
                ["决定","decision"].contains(where: s.contains) ? "decision" :
                ["项目","project"].contains(where: s.contains) ? "project" : "all"
            let topic: String
            switch MemoVoiceIntent.route(words) {
            case .lookup(let q), .preference(let q): topic = q
            default: topic = words
            }
            var filter = MemoPersonal.filter(words, query: topic)
            filter.kind = kind
            if filter.focus.isEmpty { filter.focus = MemoVoiceIntent.focus(words) }
            let all = !resume && ["所有","全部","总结","all ","summarize"].contains(where: s.contains)
            var cursor: String?
            var seen = Set<UUID>(), hits = [MemoEntry]()
            var pages = 0
            repeat {
                guard valid() else { return nil }
                let page = try await client.searchPage("", in: space, voice: filter, cursor: cursor)
                for row in page.memories where seen.insert(row.id).inserted {
                    guard let row = MemoPrivacy.playable(row), !row.disputed else { continue }
                    if kind == "all" && !["project","task"].contains(row.kind ?? "") &&
                        !["project","reminder"].contains(row.category ?? "") { continue }
                    if resume && (row.state == "done" || row.state == "cancelled" || row.stale) { continue }
                    hits.append(row)
                }
                pages += 1
                cursor = page.nextCursor
            } while cursor != nil && (all || hits.isEmpty) && pages < 10
            guard !hits.isEmpty else {
                return answer(zh ? "没有查到相符的进度。请说出项目名称。" : "No matching progress found. Which project?", .missing)
            }
            if resume && hits.count > 1 {
                let names = hits.prefix(2).map { String($0.title.prefix(32)) }.joined(separator: zh ? "、" : " or ")
                return answer(zh ? "找到多个项目或任务。你指的是\(names)，还是其他项目？" : "Which one, \(names), or another project?", .matched(hits.count))
            }
            var parts = hits.prefix(resume ? 1 : 3).map { row -> String in
                let date = row.updatedAt.map { String($0.prefix(10)) + " " } ?? ""
                return date + String(row.title.prefix(35)) + " " + MemoVoiceIntent.reply([row], question: zh ? "记忆" : "memory")
            }
            if hits.count > 3 || cursor != nil {
                let count = hits.count
                let total = cursor == nil ? "\(count)" : (zh ? "至少\(count)" : "at least \(count)")
                parts.insert(zh ? "找到\(total)条，先读最近三条。" : "Found \(total). Here are the latest three.", at: 0)
            }
            if resume { parts.append(zh ? "这是已记录的进度，尚未执行新操作。" : "This is saved progress. No new action taken.") }
            return answer(parts.joined(separator: " "), .matched(hits.count))
        }
    }

    private static func hint(_ matches: [MemoEntry], for query: String) -> MemoResponse.Preference? {
        let topic = query.lowercased()
        let options: [(MemoResponse.Preference, [String])]
        if ["seat", "座位", "机票", "機票", "flight"].contains(where: topic.contains) {
            options = [(.window, ["window seat", "靠窗"]), (.aisle, ["aisle seat", "靠过道", "靠走道", "靠過道"])]
        } else if ["coffee", "latte", "咖啡", "拿铁", "拿鐵"].contains(where: topic.contains) {
            options = [(.oat, ["oat latte", "燕麦拿铁", "燕麦奶拿铁", "燕麥拿鐵"]),
                       (.latte, ["latte", "拿铁", "拿鐵"]), (.espresso, ["espresso", "意式浓缩"]),
                       (.americano, ["americano", "美式咖啡"]), (.cappuccino, ["cappuccino", "卡布奇诺"])]
        } else { return nil }
        var distinct = Set<MemoResponse.Preference>()
        for entry in matches {
            var text = entry.content.lowercased()
            // A modifier can negate an ingredient while the drink is still
            // preferred. Preserve the complete supported order or ask first.
            let hotOat = ["hot oat latte", "热燕麦奶拿铁", "热燕麦拿铁", "熱燕麥拿鐵"].contains(where: text.contains)
            let noSyrup = ["no syrup", "without syrup", "不加糖浆", "不加糖漿"]
            let specificOrder = hotOat && noSyrup.contains(where: text.contains)
            if specificOrder {
                for phrase in noSyrup { text = text.replacingOccurrences(of: phrase, with: "") }
            }
            if text.range(of: #"不|别|別|讨厌|討厭|拒绝|拒絕|避免|\b(?:avoid|without|no|never|hate|don['’]t|dislike|not)\b"#, options: .regularExpression) != nil { return nil }
            for (value, names) in options where names.contains(where: text.contains) {
                if value == .latte && options[0].1.contains(where: text.contains) { continue }
                distinct.insert(value == .oat && specificOrder ? .hotOatNoSyrup : value)
            }
        }
        return distinct.count == 1 ? distinct.first : nil
    }
}

extension NiuMemoClient {
    func seatPreview(in workspace: MemoWorkspace) async throws -> String? {
        guard let grant = callID, callWorkspaceID == workspace.id, localChoices else { return nil }
        let preview = MemoConversation(client: self)
        defer { preview.end() }
        let result = await preview.respond(to: "Pick my seat")
        guard grant == callID, !Task.isCancelled, localChoices else { throw CancellationError() }
        return result?.localSeat
    }
}
