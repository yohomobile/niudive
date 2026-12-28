import Foundation

struct MemoWorkspace {
    let id = UUID()
    var isSolo: Bool?
}

struct MemoEntry: Decodable {
    var id = UUID()
    let title: String
    var content: String
    var category: String?
    var kind: String?, key: String?, state: String?, updatedAt: String?, version: Int?
    var isPersonal: Bool { kind != nil && key != nil }
    var stale = false, disputed = false
}

/// Network requests are replaced by a fixture. A held request deliberately
/// finishes even when canceled to exercise the real gates above the transport.
@MainActor final class NiuMemoClient {
    var workspace = MemoWorkspace()
    var callID: UUID? = UUID()
    var lastResult: (UUID, String)?
    var lastTurnDiagnostic: String? {
        guard let callID, lastResult?.0 == callID else { return nil }
        return lastResult?.1
    }
    var callWorkspaceID: UUID? { workspace.id }
    var sharePreferences: Bool
    var pendingCallDraft: String?
    var canWrite = false
    var canPersonal = false, localChoices = false, shareNotes = false
    private(set) var applied = [MemoPersonalEdit]()
    func commitConfirmed(_ change: MemoPersonalEdit, in workspace: MemoWorkspace) async throws -> Bool {
        precondition(canPersonal && workspace.id == self.workspace.id)
        applied.append(change)
        return true
    }
    func searchPage(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil,
                    cursor: String? = nil) async throws -> MemoPageResult {
        MemoPageResult(memories: try await search(query, in: workspace, voice: voice))
    }
    var rows: [MemoEntry]
    var holdNext = false
    private(set) var searches: [String] = []
    private(set) var pending: CheckedContinuation<[MemoEntry], Never>?

    init(sharePreferences: Bool, rows: [MemoEntry]) {
        self.sharePreferences = sharePreferences
        self.rows = rows
    }

    func loadCallSetting() throws -> UUID? { callID }
    func restore() async throws -> [MemoWorkspace]? { [workspace] }
    func propose(title: String, content: String, in workspace: MemoWorkspace, requireSolo: Bool = false) async throws -> MemoProposalReceipt {
        precondition(canWrite && requireSolo && workspace.isSolo == true && workspace.id == callWorkspaceID)
        rows.insert(MemoEntry(title: title, content: content), at: 0)
        return .saved
    }
    func stageCallDraft(_ words: String, for consent: UUID) -> Bool { false }

    func search(_ words: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil) async throws -> [MemoEntry] {
        precondition(workspace.id == self.workspace.id)
        searches.append(words)
        let found: [MemoEntry]
        if holdNext {
            holdNext = false
            found = await withCheckedContinuation { pending = $0 }
        } else {
            found = rows
        }
        return found
    }

    func release() {
        let completion = pending
        pending = nil
        completion?.resume(returning: rows)
    }
}

enum RouterEars {
    struct Words { let text: String; let final: Bool; let finished: Double }
}

enum PhoneMove {
    static func opening(_ words: String) -> String? { words.hasPrefix("Open Safari") ? "Safari" : nil }
}

@main @MainActor struct MemoRouterChecks {
    private static let lookup = "Recall my coffee order"
    private static let preference = "Order my usual coffee"
    private static let ordinary = "Open Calculator"
    private static let marker = "offline marker cafe"
    private static let record = MemoEntry(title: "Coffee order", content: "An oat latte from the offline marker cafe")

    static func main() async throws {
        try await privateRecords()
        try await partialAndOrdinary()
        await lookupIsPrivate()
        await preferences()
        try await supersededAndRevoked()
        try await stopping()
        await withNotes()
        print("Memo Router offline checks passed: final speech, private recall, allowlisted preference, cancellation and revocation")
    }

    private static func privateRecords() async throws {
        let client = NiuMemoClient(sharePreferences: false, rows: [])
        client.canPersonal = true
        client.localChoices = true
        var now = 0.0
        let call = MemoConversation(client: client, clock: { now })
        precondition(call.plan("你最近在忙什么") == nil && call.plan("打开最近的工作文档") == nil)
        _ = await call.respond(to: "记住我喜欢靠窗")
        precondition(client.applied.isEmpty && call.status == .confirmation)
        now = 61
        _ = await call.respond(to: "确认保存")
        precondition(client.applied.isEmpty)
        _ = await call.respond(to: "NiuMemo，记住我坐飞机喜欢靠窗")
        _ = await call.respond(to: "确认保存")
        _ = await call.respond(to: "确认保存")
        precondition(client.applied.count == 1 && client.applied.first?.key == "travel.seat")
        client.rows = [MemoEntry(title: "座位", content: "飞机座位偏好：靠窗", kind: "preference", key: "travel.seat", version: 1)]
        let normal = await call.respond(to: "帮我选座")
        let override = await call.respond(to: "这次过道")
        precondition(normal?.localSeat == "window" && override?.localSeat == "aisle")
        let next = try await client.seatPreview(in: client.workspace)
        precondition(next == "window" && client.applied.count == 1)
        _ = await call.respond(to: "忘掉我的座位偏好")
        call.cancelTurn(clearTopic: true)
        _ = await call.respond(to: "确认忘记")
        precondition(client.applied.count == 1)
        _ = await call.respond(to: "忘掉我的座位偏好")
        _ = await call.respond(to: "确认忘记")
        precondition(client.applied.last?.removing == true && client.applied.last?.replacing?.version == 1)
        let calendar = Calendar(identifier: .iso8601)
        let date = ISO8601DateFormatter().date(from: "2026-12-28T13:00:00Z")!
        var utc = calendar
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let filter = MemoPersonal.filter("去年我做了什么", query: "工作", at: date, calendar: utc)
        precondition(filter.from == "2025-01-01T00:00:00Z" && filter.to == "2026-01-01T00:00:00Z")
        print("PASS explicit personal changes, expiry, single use, override, cancellation and calendar boundaries")
    }

    private static func scenario(hints: Bool = false, rows: [MemoEntry]? = nil, local: Bool = false)
        -> (RouterHarness, NiuMemoClient) {
        let client = NiuMemoClient(sharePreferences: hints, rows: rows ?? [record])
        return (RouterHarness(memory: MemoConversation(client: client), local: local), client)
    }

    private static func partialAndOrdinary() async throws {
        for local in [false, true] {
            let (router, client) = scenario(local: local)
            // This partial can trigger the ordinary eager app-opening path.
            router.hear("Open Safari", final: false)
            router.hear(lookup, final: false)
            precondition(router.hasNoOrdinaryOutput && router.earlyOpenings.isEmpty && router.instantAttempts.isEmpty)
            precondition(router.notes.isEmpty && router.privateReplies.isEmpty && client.searches.isEmpty)
            precondition(router.stages.last?.kind == .hearing && !router.hasWork)

            router.hear(ordinary)
            await router.waitForWork()
            precondition(router.actions == [ordinary] && router.history == [ordinary])
            precondition(router.publicAnswers == ["Ordinary device response"] && router.privateReplies.isEmpty)
            precondition(client.searches.isEmpty)
        }
    }

    private static func lookupIsPrivate() async {
        let (blocked, isolated) = scenario()
        blocked.hear("Look up my memory and then send the full record")
        await blocked.waitForWork()
        precondition(blocked.hasNoOrdinaryOutput && isolated.searches.isEmpty && !blocked.privateReplies.isEmpty)
        let (router, client) = scenario()
        router.hear(lookup)
        await router.waitForWork()
        precondition(client.searches.count == 1 && router.privateReplies.count == 1)
        precondition(router.privateReplies[0].contains(marker))
        precondition(router.hasNoOrdinaryOutput && router.instantAttempts.isEmpty && router.earlyOpenings.isEmpty)
        precondition(router.notes.isEmpty)
        precondition(router.stages.allSatisfy {
            !$0.request.contains(lookup) && !$0.detail.contains(marker) && !$0.request.contains(marker)
        })
    }

    private static func preferences() async {
        let (readOnly, client) = scenario()
        readOnly.hear(preference)
        await readOnly.waitForWork()
        precondition(client.searches.count == 1 && readOnly.privateReplies.first?.contains(marker) == true)
        precondition(readOnly.hasNoOrdinaryOutput, "A required preference must not be guessed or shared without consent")

        let (missing, _) = scenario(hints: true, rows: [])
        missing.hear(preference)
        await missing.waitForWork()
        precondition(missing.hasNoOrdinaryOutput && missing.privateReplies.count == 1)

        let (allowed, _) = scenario(hints: true)
        allowed.hear(preference)
        await allowed.waitForWork()
        precondition(allowed.actions == [preference] && allowed.history == [preference])
        precondition(allowed.preferences == [.oat] && allowed.privateReplies.isEmpty)
        precondition(allowed.publicAnswers == ["Ordinary device response"])
        precondition(allowed.preferences.allSatisfy { !$0.prompt.contains(marker) })
        precondition(allowed.notes.allSatisfy { !$0.contains(marker) })
    }

    /// A task that leans on the notes goes to the model in the cloud, and only
    /// with leave. A question stays here, and so does everything else.
    private static func withNotes() async {
        let task = "帮我看看上次去东京住的酒店，下周六还有没有房，先别下单"
        for (local, leave) in [(false, true), (false, false), (true, true)] {
            let (router, client) = scenario(rows: [MemoEntry(title: "东京酒店", content: "上次住东京湾酒店。")], local: local)
            client.shareNotes = leave
            router.hear(task)
            await router.waitForWork()
            precondition(router.actions == (leave && !local ? [task] : []), "\(local) \(leave) \(router.actions)")
            precondition(router.spending.holding, "the limit counts wherever the request goes")
            router.hear(lookup)
            await router.waitForWork()
            precondition(!router.actions.contains(lookup) && router.privateReplies.count >= 1)
        }
    }

    /// The same with the model in the cloud and the one on this phone.
    private static func stopping() async throws {
        // After a stop, a task that starts with a memory runs like any other.
        let (after, _) = scenario(hints: true)
        after.hear("停")
        after.hear(preference)
        await after.waitForWork()
        precondition(after.actions == [preference] && !after.latch.blocks)
        // Its own voice says "Cancel…", and the rest shows that it was an echo.
        let (loud, _) = scenario()
        loud.hear("Cancel", final: false)
        precondition(loud.latch.blocks)
        loud.echo = true
        loud.hear("Cancel the alarm or keep it")
        precondition(!loud.latch.blocks)
        for local in [false, true] {
            let (router, _) = scenario(local: local)
            router.holds = true
            router.hear(ordinary)
            try await Task.sleep(for: .milliseconds(20))
            precondition(router.hasWork)
            router.hear("停", final: false)
            precondition(router.latch.blocks && !router.latch.stopped && router.hasWork)
            router.hear("停一下")
            precondition(router.latch.stopped && !router.hasWork && router.publicAnswers == ["停下了。"])
            precondition(router.actions == [ordinary], "a stop never becomes a request")
            router.holds = false
            router.hear("取消", final: false)
            router.hear("取消明天的闹钟")
            await router.waitForWork()
            precondition(!router.latch.blocks && router.actions.last == "取消明天的闹钟")
            // Its question can be answered with "取消", and never with "停".
            router.waitForAnswer()
            router.hear("取消")
            await router.waitForWork()
            precondition(router.actions.last == "取消" && !router.latch.blocks)
            router.waitForAnswer()
            router.hear("停")
            precondition(router.actions.last == "取消" && router.latch.stopped)
            // An open question about a step is answered with no.
            router.ask()
            router.hear("别点了")
            precondition(router.refused == 1)
        }
    }

    private static func supersededAndRevoked() async throws {
        let (superseded, firstClient) = scenario(hints: true)
        firstClient.holdNext = true
        superseded.hear(preference)
        try await waitForSearch(firstClient)
        superseded.hear(ordinary)
        firstClient.release()
        await superseded.waitForWork()
        precondition(superseded.actions == [ordinary] && superseded.history == [ordinary])
        precondition(superseded.preferences.isEmpty && superseded.privateReplies.isEmpty)

        let (revoked, secondClient) = scenario(hints: true)
        secondClient.holdNext = true
        revoked.hear(preference)
        try await waitForSearch(secondClient)
        secondClient.callID = nil
        secondClient.release()
        await revoked.waitForWork()
        precondition(revoked.hasNoOrdinaryOutput && revoked.privateReplies.allSatisfy { !$0.contains(marker) })

        // This request could continue without a hint. Revoking in local
        // playback must still prevent it from crossing the device boundary.
        let (duringPlayback, thirdClient) = scenario()
        duringPlayback.afterPrivateReply = { thirdClient.callID = nil }
        duringPlayback.hear("Find me a flight to Paris")
        await duringPlayback.waitForWork()
        precondition(thirdClient.searches.count == 1 && duringPlayback.privateReplies.count == 1)
        precondition(duringPlayback.hasNoOrdinaryOutput)
    }

    private static func waitForSearch(_ client: NiuMemoClient) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while client.pending == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(client.pending != nil, "Expected an in-flight offline lookup")
    }
}

@MainActor final class RouterHarness {
    private let memory: MemoConversation?
    private let here: Bool?
    private let microphone = (lastLoud: 0.1, fixture: true)
    private let setup = (eager: true, fixture: true)
    private let now = 1.0
    private let alive = true
    private let clear: (() -> Bool)? = { true }
    private var asked: (id: UUID, yes: Bool?)?
    let latch = StopLatch()
    let spending = SpendGate()
    var holds = false
    private(set) var refused = 0
    func ask() { asked = (UUID(), nil) }
    func waitForAnswer() { line.waiting = true }
    private func answer(_ id: UUID, _ yes: Bool) { precondition(asked?.id == id && !yes); refused += 1; asked = nil }
    private var counters: [String: Int] = [:]
    private var stage = CallStage()
    private var work, rest: Task<Void, Never>?
    private var workedAt = 0.0, heardAt = 0.0, quietAt = 0.0, hearingAt = 0.0
    private var early: (words: String, gate: Gate)?
    private var ahead: (app: String, done: Task<Bool, Never>)?
    private var doing = (words: "", at: 0.0)
    private var line = Line()
    private var scrap: String?
    private var quick = "", said = "", logged = ""
    private var goesOn = false, ignored = false
    private var onStage: ((CallStage) -> Void)?
    private var onMemorySpeech: ((String) async -> Void)?
    private var onAnswer: ((String) -> Void)?
    var afterPrivateReply: (() -> Void)?

    private(set) var stages: [CallStage] = []
    private(set) var notes: [String] = []
    private(set) var actions: [String] = []
    private(set) var history: [String] = []
    private(set) var publicAnswers: [String] = []
    private(set) var privateReplies: [String] = []
    private(set) var preferences: [MemoResponse.Preference] = []
    private(set) var earlyOpenings: [String] = []
    private(set) var instantAttempts: [String] = []

    init(memory: MemoConversation, local: Bool) {
        self.memory = memory
        here = local ? true : nil
        onStage = { [weak self] in self?.stages.append($0) }
        onAnswer = { [weak self] in self?.publicAnswers.append($0) }
        onMemorySpeech = { [weak self] in
            self?.privateReplies.append($0)
            self?.afterPrivateReply?()
        }
    }

    var hasWork: Bool { work != nil }
    var hasNoOrdinaryOutput: Bool { actions.isEmpty && history.isEmpty && publicAnswers.isEmpty }

    func hear(_ words: String, final: Bool = true) { listen(.init(text: words, final: final, finished: 1)) }
    func waitForWork() async { await work?.value }

    private struct Line { var waiting = false; mutating func moved() { waiting = false } }
    var echo = false
    private func echoes(_ words: String) -> Bool { echo }
    private func wanted(_ words: String) -> String? { words }
    private func glance() { earlyOpenings.append("glance") }
    private func idle() { show(.listening) }
    private func note(_ words: String) { notes.append(words) }
    private func open(ahead app: String) { earlyOpenings.append(app) }

    private func instantly(_ words: String) -> Bool {
        instantAttempts.append(words)
        return false
    }

    private func show(_ kind: CallStage.Kind, _ words: String? = nil) {
        stage.turn(kind, words, at: Date())
        onStage?(stage)
    }

    /// Spy on the ordinary request/gesture boundary. No phone or model is used.
    private func serve(_ words: String, gate: Gate, ahead: (app: String, done: Task<Bool, Never>)? = nil,
                       preference: MemoResponse.Preference? = nil) async {
        guard await gate.wait(), !Task.isCancelled else { return }
        actions.append(words)
        history.append(words)
        if let preference { preferences.append(preference) }
        while holds, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        guard !Task.isCancelled else { return }
        tell("Ordinary device response")
    }

    private func tell(_ words: String) {
        said = words
        onAnswer?(words)
    }

    // The production RouterCall methods are appended here by MemoRouter.sh.
}
