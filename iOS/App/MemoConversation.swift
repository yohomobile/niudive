import Foundation

enum MemoCallStatus: Equatable {
    case off, ready, searching, matched(Int), missing, review, unavailable, blocked
    var label: String {
        switch self {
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

    static func requiresPreference(_ words: String) -> Bool {
        let lower = words.lowercased()
        return ["上次", "之前", "同一家", "照旧", "照舊", "平时", "平時", "习惯", "習慣", "偏好", "继续", "繼續", "接着", "接著",
                "last time", "as before", "same as", "previous", "usual", "normally", "preference", "yesterday", "resume", "continue"].contains(where: lower.contains)
    }
}

/// One instance per call. The follow-up is a short-lived search topic, never
/// a cached answer. Every answer must pass a fresh server-side permission check.
@MainActor final class MemoConversation {
    private let client: NiuMemoClient
    private let consent: UUID?
    private var workspace: MemoWorkspace?
    private var previous: (query: String, at: TimeInterval)?
    private var ended = false
    private var sequence = 0
    private var pending: Task<MemoResponse?, Never>?
    private let clock: () -> TimeInterval
    var onStatus: ((MemoCallStatus) -> Void)?
    private(set) var status: MemoCallStatus { didSet { onStatus?(status) } }
    var enabled: Bool { !ended && consent != nil && client.callID == consent }
    var draft: String? { enabled ? client.pendingCallDraft : nil }
    var allowsHints: Bool { enabled && client.sharePreferences }

    init(client: NiuMemoClient, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.client = client
        self.clock = clock
        consent = try? client.loadCallSetting()
        status = consent == nil ? .off : .ready
    }

    func cancelTurn(clearTopic: Bool = false) {
        sequence &+= 1
        pending?.cancel()
        pending = nil
        if clearTopic { previous = nil }
        if status == .searching { status = enabled ? .ready : .unavailable }
    }

    func end() {
        ended = true
        cancelTurn(clearTopic: true)
        workspace = nil
        onStatus = nil
        status = .off
    }

    func plan(_ words: String, dedicated: Bool = false) -> MemoTurn? {
        guard !ended else { return nil }
        if MemoVoiceIntent.sensitive(words) && MemoVoiceIntent.isMemoryRequest(words) { return .lookup("") }
        let topic = previous.flatMap { clock() - $0.at < 75 ? $0.query : nil }
        if let turn = MemoVoiceIntent.route(words, following: topic) {
            if case .preference = turn, consent == nil, !dedicated { return nil }
            return turn
        }
        // An ambiguous or compound memory request must not fall through
        // to model/device execution. Ask the owner for a focused question.
        if MemoVoiceIntent.isMemoryRequest(words) { return .lookup("") }
        guard dedicated, let intent = MemoVoiceIntent.parse(words) else { return nil }
        switch intent {
        case .search(let question): return .lookup(question)
        case .remember(let text): return .remember(text)
        }
    }

    func respond(to words: String, dedicated: Bool = false) async -> MemoResponse? {
        cancelTurn()
        guard let turn = plan(words, dedicated: dedicated) else {
            previous = nil
            if enabled { status = .ready }
            return nil
        }
        let zh = MemoVoiceIntent.chinese(words)
        let preference: Bool
        if case .preference = turn { preference = !dedicated } else { preference = false }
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
            try? await self?.resolve(turn, zh: zh, preference: preference, sequence: number)
        }
        pending = task
        let timer = Task {
            do { try await Task.sleep(for: .seconds(preference ? 3 : 8)) } catch { return }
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
            status = .unavailable
            return Self.unavailable(zh: zh)
        }
        if preference, reply.preference == nil, MemoResponse.requiresPreference(words) {
            return MemoResponse(speech: reply.speech + (zh ? " 请告诉我下一步怎么做。" :
                " Tell me what to do next."), continueTask: false)
        }
        return reply
    }

    private static func unavailable(zh: Bool) -> MemoResponse {
        MemoResponse(speech: zh ? "暂时无法读取记忆，请检查连接和授权。" :
            "I couldn’t access NiuMemo. Check your connection and access.", continueTask: false)
    }

    private func resolve(_ turn: MemoTurn, zh: Bool, preference: Bool, sequence number: Int) async throws -> MemoResponse? {
        guard let consent, enabled, let id = client.callWorkspaceID, number == sequence else { return nil }
        let needsFreshWorkspace: Bool
        switch turn {
        case .status, .recent, .remember: needsFreshWorkspace = true
        case .lookup, .preference: needsFreshWorkspace = workspace == nil
        }
        if needsFreshWorkspace {
            let list = try await client.restore()
            guard enabled, number == sequence, !Task.isCancelled,
                  let space = list?.first(where: { $0.id == id }) else { return nil }
            workspace = space
        }
        guard let workspace, workspace.id == id, enabled, number == sequence, !Task.isCancelled else { return nil }
        switch turn {
        case .status:
            previous = nil
            status = .ready
            return MemoResponse(speech: zh ? "可以，NiuMemo 已连接到这通通话选定的工作区。你可以问我一条具体的记忆。" :
                "Yes. NiuMemo is connected to the workspace selected for this call. You can ask about a specific memory.", continueTask: false)
        case .recent:
            previous = nil
            let rows = try await client.search("", in: workspace)
            guard number == sequence, enabled, !Task.isCancelled else { return nil }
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
                    "Enable proposals in NiuMemo after the call to dictate a draft.", continueTask: false)
            }
            let saved = client.stageCallDraft(words, for: consent)
            status = .review
            let text: String
            if saved {
                text = zh ? "已草拟。请在通话结束后十五分钟内打开记忆页确认提交。" :
                    "Draft ready. Review it in NiuMemo after this call, within fifteen minutes."
            } else {
                text = zh ? "已有待确认草稿，这条没有保存。" :
                    "Review the existing draft first. I didn’t save this one."
            }
            return MemoResponse(speech: text, continueTask: false)
        case .lookup(let query), .preference(let query):
            let matches = try await client.recall(query, in: workspace)
            guard number == sequence, enabled, !Task.isCancelled else { return nil }
            let safe = matches.filter { !MemoVoiceIntent.sensitive($0.content) && !MemoVoiceIntent.sensitive($0.title) }
            let found = preference ? safe.filter { !$0.stale && !$0.disputed } : safe
            previous = found.isEmpty ? nil : (String(query.prefix(180)), clock())
            status = found.isEmpty ? .missing : .matched(found.count)
            let speech = MemoVoiceIntent.reply(found, question: zh ? "记忆" : "memory", inCall: true)
            let hint = preference && allowsHints ? Self.hint(found, for: query) : nil
            return MemoResponse(speech: speech, continueTask: preference, preference: hint)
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
