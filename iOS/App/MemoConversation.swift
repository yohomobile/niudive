import Foundation

enum MemoCallStatus: Equatable {
    case off, ready, review, unavailable, blocked, working
    case confirmation, saved, forgotten, missing, timedOut
    case workspaceSaved, pendingApproval, duplicate, needsReview
    var label: String {
        switch self {
        case .confirmation: "Please confirm"
        case .saved: "Saved in personal memory"
        case .workspaceSaved: "Saved in NiuMemo"
        case .pendingApproval: "Pending approval in NiuMemo"
        case .duplicate: "Already saved or waiting for approval"
        case .needsReview: "Check similar memories in NiuMemo"
        case .forgotten: "Personal memory removed"
        case .missing: "No matching memory"
        case .timedOut: "NiuMemo timed out"
        case .off: "Call memory off"
        case .ready: "NiuMemo ready"
        case .working: "Saving to NiuMemo…"
        case .review: "Review draft after call"
        case .unavailable: "NiuMemo unavailable"
        case .blocked: "Memory request skipped"
        }
    }
}

/// One instance per call. It hands the owner's notes to the model that runs the
/// phone, and saves what the owner explicitly says to remember. It answers no
/// questions and decides nothing about a request: that is the model's.
@MainActor final class MemoConversation {
    private let client: NiuMemoClient
    private let consent: UUID?
    private var workspace: MemoWorkspace?
    private var review: (edit: MemoPersonalEdit, expires: TimeInterval)?
    private var ended = false
    private var sequence = 0
    private var pending: Task<String?, Never>?, turn: Task<String?, Never>?
    /// Another app plays sound, and a video can say "remember that…" too.
    var playing: () -> Bool = { false }
    private let clock: () -> TimeInterval
    var onStatus: ((MemoCallStatus) -> Void)?
    private(set) var status: MemoCallStatus { didSet { onStatus?(status) } }
    var enabled: Bool { !ended && consent != nil && client.callID == consent }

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

    // MARK: For the model

    /// Reads the notes behind the call. Nothing ever waits for this.
    @discardableResult func prepare() -> Task<Void, Never>? { enabled ? client.shelf.refresh(client) : nil }
    /// As they are now, or nil when they haven't been read. Gone as soon as access is.
    var digest: MemoDigest? {
        guard enabled, let consent else { return nil }
        return client.shelf.digest(for: consent)
    }
    var card: MemoCard? { digest?.card }
    /// What goes with the instructions of a call. Empty without access.
    var words: String {
        guard enabled else { return "" }
        let saves = client.canWrite || client.canPersonal
        return digest?.words(saves: saves) ?? (saves ? MemoDigest([]).words(saves: true) : "")
    }

    /// More than the digest has, when a model searches by itself. Short, current
    /// and without anything `MemoPrivacy` keeps here. Nil when they can't be read.
    func notes(_ query: String, limit: Int) async -> [String]? {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard enabled, limit > 0, !query.isEmpty, !MemoVoiceIntent.sensitive(query),
              let space = try? await space(), enabled, !Task.isCancelled,
              let rows = try? await client.recall(query, in: space), enabled, !Task.isCancelled else { return nil }
        return Array(rows.lazy.filter { !$0.stale && !$0.disputed }.compactMap { row -> String? in
            guard let text = MemoPrivacy.cloud(row) else { return nil }
            let veiled = { (text: String) in self.card?.veiled(text) ?? text }
            return (row.updatedAt.map { String($0.prefix(10)) + " " } ?? "") + String(veiled(row.title).prefix(80)) + ": " + String(veiled(text).prefix(400))
        }.prefix(limit))
    }
    private func space(fresh: Bool = false) async throws -> MemoWorkspace {
        if !fresh, let workspace { return workspace }
        guard let id = client.callWorkspaceID, let space = try await client.restore()?.first(where: { $0.id == id }) else { throw CancellationError() }
        workspace = space
        return space
    }

    // MARK: "记住…"

    private enum Change { case note(String), personal(MemoPersonal.Command), refused(secret: Bool) }
    /// Only the owner's explicit words change a note, never a model's or a page's.
    private func change(_ words: String) -> Change? {
        guard consent != nil else { return nil }
        let intends = MemoVoiceIntent.remembers(words)
        guard !MemoVoiceIntent.sensitive(words) else { return intends ? .refused(secret: true) : nil }
        if let command = MemoPersonal.parse(words) {
            switch command {
            // A page can have a button with these words, so they need something to confirm.
            case .confirm, .cancel: if review != nil { return .personal(command) }
            case .forget: if client.canPersonal { return .personal(command) }
            case .save: if client.canPersonal, intends { return .personal(command) }
            }
        }
        guard intends else { return nil }
        return MemoVoiceIntent.note(words).map(Change.note) ?? .refused(secret: false)
    }
    /// Whether `keep` has something to do. Costs no network and no model.
    func keeps(_ words: String) -> Bool { !ended && change(words) != nil }

    /// Nothing in it is work for the phone. Otherwise the model gets it as well.
    func only(_ words: String) -> Bool {
        if case .refused(secret: false) = change(words) { return false }
        return keeps(words)
    }

    /// Carries out a request to remember or forget, and says how that went. One
    /// after the other: a second sentence doesn't undo the first. Nil when it
    /// wasn't one. `aloud` when the microphone heard it.
    func keep(_ words: String, aloud: Bool = false) async -> String? {
        guard !ended, let change = change(words) else { return nil }
        let before = turn, number = sequence, zh = MemoVoiceIntent.chinese(words)
        if aloud, playing() {
            status = .blocked
            return zh ? "没有保存。先暂停其他 App 的声音，再说一遍，或者打字。"
                      : String(localized: "Not saved. Pause the sound from the other app and try again, or type your note.")
        }
        let next = Task { [weak self] () -> String? in
            _ = await before?.value
            guard let self, number == sequence, !ended else { return nil }
            return await keep(change, zh: zh)
        }
        turn = next
        return await next.value
    }
    private func keep(_ change: Change, zh: Bool) async -> String? {
        if case .personal(.confirm) = change {} else { review = nil }
        guard enabled else {
            status = .unavailable
            return zh ? "没有保存。请在 NiuMemo 里检查连接和权限。" : String(localized: "Not saved. Check your connection in NiuMemo.")
        }
        if case .refused(let secret) = change {
            status = .blocked
            return secret ? (zh ? "没有保存。记忆里不要放密码等敏感信息。" : String(localized: "Not saved. Leave passwords and other sensitive details out of notes."))
                          : (zh ? "没有保存。再说一次要记住的内容。" : String(localized: "Not saved. Try again with just the note you want to keep."))
        }
        let number = sequence
        status = .working
        let task = Task { [weak self] in try? await self?.carryOut(change, zh: zh, sequence: number) }
        pending = task
        let timer = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            task.cancel()
        }
        defer { timer.cancel() }
        let line = await task.value
        guard number == sequence, !ended else { return nil }
        pending = nil
        if let line, enabled {
            // What was forgotten isn't sent again, even when the notes can't be read now.
            if status == .forgotten { client.shelf.clear() }
            if [.workspaceSaved, .saved, .forgotten].contains(status) { client.shelf.refresh(client, anew: true) }
            return line
        }
        workspace = nil
        status = task.isCancelled ? .timedOut : .unavailable
        return zh ? "没能确认是否保存，请先在 NiuMemo 查看记忆和待审核列表。" :
            String(localized: "I couldn’t confirm the save. Check NiuMemo and pending approvals before trying again.")
    }

    func cancelTurn() {
        sequence &+= 1
        pending?.cancel()
        pending = nil
        turn = nil
        if status == .working { status = enabled ? .ready : .unavailable }
    }
    func end() {
        cancelTurn()
        ended = true
        review = nil
        workspace = nil
        onStatus = nil
        status = .off
    }

    private func carryOut(_ change: Change, zh: Bool, sequence number: Int) async throws -> String? {
        func valid() -> Bool { enabled && number == sequence && !Task.isCancelled }
        guard let consent, valid() else { return nil }
        guard case .note(let words) = change else {
            guard case .personal(let command) = change else { return nil }
            return try await resolvePersonal(command, in: try await space(), zh: zh, sequence: number)
        }
        guard client.canWrite else {
            status = .blocked
            return zh ? "没有保存。通话结束后，可以去 NiuMemo 开启保存权限。" : String(localized: "Not saved. After the call, allow saving in NiuMemo.")
        }
        var space = try await space()
        if space.isSolo != true { space = try await self.space(fresh: true) }
        guard valid() else { return nil }
        if space.isSolo == true {
            let result = try await client.propose(title: String(words.prefix(48)), content: words, in: space, requireSolo: true)
            guard valid(), client.callWorkspaceID == space.id else { return nil }
            switch result {
            case .saved:
                status = .workspaceSaved
                return zh ? "已保存到 NiuMemo。" : String(localized: "Saved in NiuMemo.")
            case .pending:
                status = .pendingApproval
                return zh ? "已提交到 NiuMemo，等待审核。" : String(localized: "Submitted to NiuMemo for approval.")
            case .duplicate:
                status = .duplicate
                return zh ? "已有一样的笔记，可能还在等审核。" : String(localized: "That note is already saved or waiting for approval.")
            case .needsReview:
                status = .needsReview
                return zh ? "发现相似记忆，请在 NiuMemo 核对，暂未保存。" : String(localized: "A similar memory needs review in NiuMemo. Nothing saved.")
            case .soloRequired:
                workspace = nil
            }
        }
        let saved = client.stageCallDraft(words, for: consent)
        status = .review
        if saved {
            return zh ? "草稿写好了。通话结束后去 NiuMemo 确认，草稿保留十五分钟。" :
                String(localized: "Draft ready. Review it in NiuMemo after the call. It expires in fifteen minutes.")
        }
        return zh ? "已有待确认草稿，这条没有保存。" : String(localized: "Review the existing draft first. I didn’t save this one.")
    }

    private func resolvePersonal(_ command: MemoPersonal.Command, in space: MemoWorkspace,
                                 zh: Bool, sequence number: Int) async throws -> String? {
        func valid() -> Bool { enabled && number == sequence && !Task.isCancelled }
        func answer(_ text: String, _ state: MemoCallStatus) -> String? {
            guard valid() else { return nil }
            status = state
            return text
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
            return answer(zh ? "这次不保存。" : String(localized: "Nothing saved."), .ready)
        case .confirm(let remove):
            let current = review
            review = nil
            guard let current, current.expires > clock(), current.edit.removing == remove,
                  client.canPersonal, valid() else {
                return answer(zh ? "没有相符的待确认操作。" : String(localized: "There is no matching change to confirm."), .blocked)
            }
            let applied = try await client.commitConfirmed(current.edit, in: space)
            guard applied else {
                return answer(zh ? "记录已变化，请重新核对。" : String(localized: "This record changed. Please review it again."), .blocked)
            }
            return remove ? answer(zh ? "已从个人记忆移除。" : String(localized: "Removed from personal memory."), .forgotten)
                          : answer(zh ? "已记住。" : String(localized: "Saved to personal memory."), .saved)
        case .save(var edit):
            guard client.canPersonal else {
                return answer(zh ? "请先在记忆页面单独授权个人记忆。" : String(localized: "Enable personal memories in NiuMemo first."), .blocked)
            }
            edit.replacing = try await exact(edit.kind, edit.key)
            guard valid() else { return nil }
            let action = edit.replacing == nil ? (zh ? "保存" : String(localized: "Save")) : (zh ? "更新" : String(localized: "Update"))
            review = (edit, clock() + 60)
            return answer(zh ? "\(action)个人记忆，\(edit.title)，\(edit.content)。请说“确认保存”或“取消保存”。"
                          : String(localized: "\(action) personal memory, \(edit.title), \(edit.content). Say “confirm save” or “cancel save”."), .confirmation)
        case .forget(let kind, let key):
            guard client.canPersonal, !key.isEmpty else {
                return answer(zh ? "请打开个人记忆，选择需要移除的条目。" : String(localized: "Choose an item to remove in Personal memories."), .blocked)
            }
            guard let row = try await exact(kind, key), MemoVoiceIntent.safeForPlayback(row) else {
                return answer(zh ? "没有找到对应的个人偏好。" : String(localized: "No matching personal preference."), .missing)
            }
            guard valid() else { return nil }
            var edit = MemoPersonalEdit(kind: kind, key: key, title: row.title, content: row.content)
            edit.replacing = row
            edit.removing = true
            review = (edit, clock() + 60)
            return answer(zh ? "移除个人记忆中的\(row.title)。请说“确认忘记”或“取消忘记”。"
                          : String(localized: "Remove \(row.title) from personal memory. Say “confirm forget” or “cancel forget”."), .confirmation)
        }
    }
}
