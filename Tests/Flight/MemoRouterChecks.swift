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
    let shelf = MemoShelf()
    var callWorkspaceID: UUID? { workspace.id }
    var pendingCallDraft: String?
    var canWrite = false
    var canPersonal = false
    private(set) var applied = [MemoPersonalEdit]()
    func commitConfirmed(_ change: MemoPersonalEdit, in workspace: MemoWorkspace) async throws -> Bool {
        precondition(canPersonal && workspace.id == self.workspace.id)
        applied.append(change)
        return true
    }
    func searchPage(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil,
                    cursor: String? = nil) async throws -> MemoPageResult {
        cursors.append(cursor)
        return MemoPageResult(memories: try await search(query, in: workspace, voice: voice), nextCursor: cursors.count < pages ? "next" : nil)
    }
    var rows: [MemoEntry]
    var pages = 1
    private(set) var cursors = [String?]()
    var holdNext = false
    private(set) var searches: [String] = []
    private(set) var pending: CheckedContinuation<[MemoEntry], Never>?

    init(rows: [MemoEntry]) {
        self.rows = rows
    }

    func loadCallSetting() throws -> UUID? { callID }
    var member = true
    func restore() async throws -> [MemoWorkspace]? { member ? [workspace] : [] }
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
    private static let ordinary = "Open Calculator"

    static func main() async throws {
        try await oneBrain()
        try await saving()
        try await stopping()
        print("Memo Router offline checks passed: every request goes to the model whole, only an explicit save stays here, and a stop is a stop")
    }

    private static func scenario(local: Bool = false) -> (RouterHarness, NiuMemoClient) {
        let client = NiuMemoClient(rows: [MemoEntry(title: "东京酒店", content: "上次住东京湾示例酒店。")])
        client.workspace.isSolo = true
        client.canWrite = true
        return (RouterHarness(memory: MemoConversation(client: client), local: local), client)
    }

    /// Questions about the past, tasks and both in one sentence are the model's.
    private static func oneBrain() async throws {
        for local in [false, true] {
            let (router, client) = scenario(local: local)
            for words in ["Recall my coffee order", "我上次在东京住哪家酒店？", "帮我看看上次去东京住的酒店，下周六还有没有房，先别下单", "打开携程，订上次东京那家酒店", ordinary] {
                router.hear(words)
                await router.waitForWork()
                precondition(router.actions.last == words && router.history.last == words, words)
            }
            precondition(client.searches.isEmpty && router.spending.holding)
        }
        // With memory on, a request starts as early as it does without.
        let (eager, _) = scenario()
        eager.hear("Open Safari and find the hotel from last time", final: false)
        precondition(eager.earlyOpenings == ["Safari"] && eager.hasWork)
    }

    private static func saving() async throws {
        let (router, client) = scenario()
        router.hear("记住我的狗叫大米")
        try await until { router.publicAnswers.count == 1 }
        precondition(router.publicAnswers[0].contains("已保存") && router.actions.isEmpty && client.rows[0].content == "我的狗叫大米")
        // The model hears the rest, also when it only sounds like one.
        for words in ["确认保存", "取消保存", "你还记得我的狗叫什么吗"] {
            router.hear(words)
            await router.waitForWork()
            precondition(router.actions.last == words, words)
        }
        router.hear("记住我喜欢靠窗然后打开微信")
        try await until { router.publicAnswers.contains { $0.contains("没有保存") } }
        await router.waitForWork()
        precondition(router.actions.last == "记住我喜欢靠窗然后打开微信", "the rest of the sentence still happens")
        precondition(client.rows.count == 2)
    }
    private static func until(_ what: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !what() { precondition(ContinuousClock.now < end); try await Task.sleep(for: .milliseconds(3)) }
    }

    /// The same with the model in the cloud and the one on this phone.
    private static func stopping() async throws {
        let (after, _) = scenario()
        after.hear("停")
        after.hear("Order my usual coffee")
        await after.waitForWork()
        precondition(after.actions == ["Order my usual coffee"] && !after.latch.blocks)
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
    private var onAnswer: ((String) -> Void)?

    private(set) var stages: [CallStage] = []
    private(set) var notes: [String] = []
    private(set) var actions: [String] = []
    private(set) var history: [String] = []
    private(set) var publicAnswers: [String] = []
    private(set) var earlyOpenings: [String] = []
    private(set) var instantAttempts: [String] = []

    init(memory: MemoConversation, local: Bool) {
        self.memory = memory
        here = local ? true : nil
        onStage = { [weak self] in self?.stages.append($0) }
        onAnswer = { [weak self] in self?.publicAnswers.append($0) }
    }

    var hasWork: Bool { work != nil }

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
    private func serve(_ words: String, gate: Gate, ahead: (app: String, done: Task<Bool, Never>)? = nil) async {
        guard await gate.wait(), !Task.isCancelled else { return }
        actions.append(words)
        history.append(words)
        while holds, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        guard !Task.isCancelled else { return }
        tell("Ordinary device response")
    }

    private func tell(_ words: String, own: Bool = false) {
        said = words
        onAnswer?(words)
    }

    // The production RouterCall methods are appended here by MemoRouter.sh.
}
