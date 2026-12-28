import Foundation

private final class TestEars: CallEars {
    let mayRetry = false
    var cannotOpen = false
    var closed = false
    private let stream = AsyncThrowingStream.makeStream(of: RouterEars.Words.self)
    func open() async throws {
        if cannotOpen { throw CancellationError() }
    }
    func send(_ sound: Data) {}
    func next() async throws -> RouterEars.Words? {
        for try await word in stream.stream { return word }
        return nil
    }
    func close() {
        closed = true
        stream.continuation.finish()
    }
    func emit(_ text: String, final: Bool = true) {
        stream.continuation.yield(.init(text: text, final: final, finished: final ? 1 : 0))
    }
    func fail() { stream.continuation.finish(throwing: CocoaError(.fileReadUnknown)) }
}

@MainActor @main struct SkydiveVoiceChecks {
    private static func until(_ predicate: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Timed out on line \(line)")
    }

    static func main() async throws {
        let sample = MemoEntry(title: "Demo coffee order / 咖啡",
                               content: "My example coffee order is a hot oat latte with no syrup. 示例咖啡：热燕麦奶拿铁，不加糖浆。")
        let client = NiuMemoClient(sharePreferences: true, rows: [sample])
        let library = MemoConversation(client: client)
        let active = TestEars(), resumed = TestEars()
        var sources = [active, resumed]
        let voice = SkydiveVoice(memory: library, models: .offline) { sources.removeFirst() }
        var commands = [String](), spoken = [String](), failures = 0, ready = true
        voice.permitted = { ready }
        voice.speak = { spoken.append($0) }
        voice.forward = { commands.append($0); return true }
        voice.failed = { failures += 1 }
        try await voice.prepare()
        voice.start()
        voice.start()
        active.emit("打开计算器", final: false)
        active.emit("Skydive，你能读到我连接的记忆吗？")
        try await until { spoken.count == 1 }
        precondition(spoken[0].contains("NiuMemo") && commands.isEmpty && client.searches.allSatisfy(\.isEmpty))

        active.emit("我的咖啡怎么点？")
        try await until { spoken.count == 2 }
        precondition(spoken.last?.contains("燕麦") == true && commands.isEmpty)
        active.emit("What do you remember about me?")
        try await until { spoken.count == 3 }
        precondition(spoken.last?.contains("Demo coffee order") == true && !spoken.last!.contains("syrup"))
        active.emit("按照我平时的习惯点咖啡")
        try await until { spoken.count == 4 }
        precondition(commands.isEmpty && spoken.last?.contains("燕麦") == true)
        active.emit("Remember that my password is synthetic-only")
        try await until { spoken.count == 5 }
        precondition(commands.isEmpty && !spoken.last!.contains("synthetic-only"))

        active.emit("Book the same hotel as last time")
        try await until { spoken.count == 6 }
        precondition(commands.isEmpty)

        // A late lookup must not speak over a new command.
        client.holdNext = true
        active.emit("What’s my coffee order?")
        try await until { client.pending != nil }
        active.emit("Open Calculator")
        try await until { commands == ["Open Calculator"] }
        client.release()
        // An owner approval, TTS or unavailable foreground is not a command.
        ready = false
        active.emit("Open Contacts")
        try await Task.sleep(for: .milliseconds(35))
        ready = true
        active.emit("Open Maps")
        try await until { commands.last == "Open Maps" }
        precondition(commands.count == 2 && spoken.count == 6)

        // Going inactive closes transcription, including lookup continuations.
        // Resuming uses a new source and no old audio.
        client.holdNext = true
        active.emit("What’s my coffee order?")
        try await until { client.pending != nil }
        voice.pause()
        client.release()
        active.emit("Should never run")
        precondition(active.closed && !voice.input.enabled)
        voice.start()
        resumed.emit("Open Notes")
        try await until { commands.last == "Open Notes" }
        precondition(commands.count == 3 && spoken.count == 6 && failures == 0)
        client.callID = nil
        let previous = client.searches.count
        resumed.emit("你能读到我连接的记忆吗？")
        resumed.emit("What’s my coffee order?")
        try await until { spoken.count > 6 }
        precondition(client.searches.count == previous && commands.count == 3 && !spoken.last!.contains("syrup"))
        resumed.fail()
        try await until { failures == 1 }
        precondition(resumed.closed && !voice.input.enabled)
        voice.close()
        voice.start()
        precondition(!voice.input.enabled && sources.isEmpty)

        let unavailable = TestEars()
        unavailable.cannotOpen = true
        let blocked = SkydiveVoice(memory: library, models: .offline) { unavailable }
        do { try await blocked.prepare(); fatalError("No raw audio fallback allowed") } catch {}
        precondition(unavailable.closed && !blocked.input.enabled)
        blocked.close()
        try await dialogue()
        try await directSave()
        try await foregroundSpeech(sample)
        try await stopping(sample)
        try await owner()
        print("PASS Skydive automatic voice, read-only foreground, private recall, commands, interruptions, resume, failure and revoke")
    }

    private static func dialogue() async throws {
        let entry = MemoEntry(title: "海风", content: "树屋旁边是风车。")
        let client = NiuMemoClient(sharePreferences: false, rows: [entry])
        let memory = MemoConversation(client: client)
        var intents = 0, readings = 0, controls = 0, typed = [String](), spoken = [String]()
        let models = DiveAssistant.Models(decide: { text, _ in
            intents += 1
            if text == "地球有多大？" { return .chat }
            if text == "Find the green button" { return .phone }
            return .memory("海风 树屋")
        }, chat: { _, _ in "本机回答" }, read: { question, _, notes in
            precondition(question == "木屋附近有啥？" && notes.contains { $0.contains("风车") })
            readings += 1
            if readings == 2 { client.rows = [] } // Source withdrawn during inference.
            return MemoReading(answer: "树屋旁边是风车。", sources: [0])
        })
        let voice = SkydiveVoice(memory: memory, models: models) { TestEars() }
        voice.permitted = { true }
        voice.speak = { spoken.append($0) }
        voice.forward = { _ in controls += 1; return true }
        voice.typedCommand = { typed.append($0); return true }

        let commands = ["打开计算器", "Open Maps", "我想打开计算器", "Call my wife", "上滑", "Tap Settings"]
        var elapsed = [Double]()
        for i in 0..<600 {
            let start = ProcessInfo.processInfo.systemUptime
            precondition(voice.accept(commands[i % commands.count]))
            elapsed.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        precondition(controls == 600 && client.searches.isEmpty && intents == 0)
        elapsed.sort()
        print(String(format: "PASS 600 ordinary text commands, zero model or memory requests. Median %.3f ms P95 %.3f ms",elapsed[299],elapsed[569]))
        voice.answeringPhone = { true }
        precondition(voice.accept("第二个") && voice.accept("7:30", typed: true))
        precondition(controls == 601 && typed == ["7:30"])
        voice.answeringPhone = { false }
        precondition(voice.accept("地球有多大？"))
        try await until { spoken.count == 1 }
        precondition(spoken.last == "本机回答" && client.searches.isEmpty)

        voice.start(localOnly: true)
        precondition(voice.accept("Find the green button", typed: true))
        try await until { typed.count == 2 }
        precondition(typed.last == "Find the green button")
        precondition(voice.accept("木屋附近有啥？", typed: true))
        try await until { spoken.count == 2 }
        precondition(spoken.last == entry.content && readings == 1 && memory.status == .matched(1))
        precondition(voice.accept("木屋附近有啥？"))
        try await until { spoken.count == 3 }
        precondition(readings == 2 && spoken.last != entry.content && controls == 601 && typed.count == 2)
        voice.close()
        print("PASS local chat, typed and spoken decisions, original phone selections, revalidation after inference")
    }

    private static func directSave() async throws {
        let client = NiuMemoClient(sharePreferences: false, rows: [])
        client.workspace.isSolo = true
        client.canWrite = true
        let memory = MemoConversation(client: client)
        let ears = TestEars()
        let voice = SkydiveVoice(memory: memory, models: .offline) { ears }
        var spoken = [String]()
        voice.permitted = { true }
        voice.speak = { spoken.append($0) }
        voice.forward = { _ in preconditionFailure("Memory dictation must stay local to NiuDive") }
        voice.start()
        ears.emit("记住我的狗叫小麦", final: false)
        ears.emit("记住我的狗叫大米")
        try await until { spoken.count == 1 }
        precondition(memory.status == .workspaceSaved && spoken[0].contains("已保存"))
        precondition(client.rows.map(\.content) == ["我的狗叫大米"] && client.pendingCallDraft == nil)
        voice.close()

        let next = SkydiveVoice(memory: MemoConversation(client: client), models: .offline) { TestEars() }
        next.permitted = { true }
        next.speak = { spoken.append($0) }
        next.start(localOnly: true)
        precondition(!next.accept("记住我的狗叫小米"))
        precondition(next.accept("读最新一条记忆"))
        try await until { spoken.count == 2 }
        precondition(spoken.last?.contains("大米") == true && client.rows.count == 1)
        next.close()
        print("PASS direct save on final speech, cross-call readback and foreground write protection")
    }

    private static func foregroundSpeech(_ sample: MemoEntry) async throws {
        let client = NiuMemoClient(sharePreferences: true, rows: [sample])
        client.canPersonal = true
        client.localChoices = true
        let library = MemoConversation(client: client)
        let background = TestEars(), front = TestEars(), resumed = TestEars()
        var sources = [background, front, resumed]
        var commands = [String](), spoken = [String]()
        let voice = SkydiveVoice(memory: library, models: .offline) { sources.removeFirst() }
        voice.permitted = { true }
        voice.forward = { commands.append($0); return true }
        voice.speak = { spoken.append($0) }
        voice.failed = { fatalError("Unexpected recognizer failure") }

        voice.start()
        background.emit("Open Calendar")
        try await until { commands == ["Open Calendar"] }
        voice.start(localOnly: true)
        voice.start(localOnly: true)
        precondition(background.closed && voice.localOnly)
        background.emit("Open Maps")
        front.emit("打开计算器")
        front.emit("帮我按上次的习惯订酒店")
        front.emit("以后帮我记住我喜欢靠窗座位")
        front.emit("确认保存")
        front.emit("忘记我的座位偏好")
        front.emit("确认忘记")
        front.emit("我的咖啡怎么点？", final: false)
        front.emit("你有 NiuMemo MCP 工具吗？")
        try await until { spoken.count == 1 }
        precondition(spoken[0].contains("NiuMemo") && client.searches.allSatisfy(\.isEmpty))
        precondition(client.applied.isEmpty && client.pendingCallDraft == nil && commands == ["Open Calendar"])
        front.emit("我的咖啡怎么点？")
        try await until { spoken.count == 2 }
        precondition(spoken[1].contains("燕麦") && client.searches.filter { !$0.isEmpty }.count == 1)

        // A result arriving after switching apps cannot speak or continue an action.
        client.holdNext = true
        front.emit("我的咖啡怎么点？")
        try await until { client.pending != nil }
        voice.start()
        precondition(front.closed && !voice.localOnly)
        client.release()
        front.emit("Open Contacts")
        resumed.emit("Open Notes")
        try await until { commands.last == "Open Notes" }
        precondition(commands == ["Open Calendar", "Open Notes"] && spoken.count == 2)
        resumed.emit("我的咖啡怎么点？")
        try await until { library.status == .matched(1) && spoken.count == 3 }
        resumed.emit("Open Calendar")
        try await until { commands.count == 3 }
        precondition(library.status == .ready && client.lastTurnDiagnostic?.contains("Ordinary command forwarded") == true)
        voice.close()
        precondition(sources.isEmpty && resumed.closed && !voice.input.enabled)
    }

    /// "停" needs no model, no pause and no permission to speak.
    private static func stopping(_ sample: MemoEntry) async throws {
        let library = MemoConversation(client: NiuMemoClient(sharePreferences: true, rows: [sample]))
        let latch = StopLatch(), ears = TestEars()
        var commands = [String](), spoken = [String](), stops = [String](), ready = true, asking = false
        let voice = SkydiveVoice(memory: library, models: .offline, latch: latch) { ears }
        voice.permitted = { ready }
        voice.forward = { commands.append($0); return true }
        voice.speak = { spoken.append($0) }
        voice.stopped = { stops.append($0) }
        voice.answeringPhone = { asking }
        voice.start()
        ears.emit("打开携程")
        try await until { commands == ["打开携程"] }
        // Half a sentence is enough. The end of it is not needed.
        ears.emit("停", final: false)
        try await until { latch.blocks }
        precondition(stops.isEmpty && commands.count == 1)
        ears.emit("停一下")
        try await until { stops.count == 1 }
        precondition(latch.stopped && commands.count == 1 && spoken.isEmpty)
        // A question is answered and changes nothing. "继续" goes on.
        ears.emit("我的咖啡怎么点？")
        try await until { spoken.count == 1 }
        precondition(latch.stopped)
        ears.emit("继续")
        try await until { commands.last == "继续" }
        precondition(!latch.blocks)
        // A request that begins like a stop is let through whole.
        ears.emit("取消", final: false)
        try await until { latch.blocks }
        ears.emit("打开时钟取消明天的闹钟")
        try await until { commands.last == "打开时钟取消明天的闹钟" }
        precondition(!latch.blocks && stops.count == 1)
        // An answer is being read out: only a stop gets in.
        ready = false
        ears.emit("打开地图")
        ears.emit("别点了")
        try await until { stops.count == 2 }
        precondition(latch.stopped && commands.last != "打开地图")
        ready = true
        // Skydive asked something, so "取消" is the answer. "停" never is.
        asking = true
        ears.emit("取消")
        try await until { commands.last == "取消" }
        precondition(stops.count == 2 && !latch.stopped)
        ears.emit("停")
        try await until { stops.count == 3 }
        asking = false
        // What follows a command and corrects it belongs to the phone, which knows what "it" is.
        ears.emit("打开携程搜东京的酒店")
        try await until { commands.last == "打开携程搜东京的酒店" }
        for words in ["换成周日呢", "不对，是另一家"] {
            ears.emit(words)
            try await until { commands.last == words }
        }
        precondition(!latch.blocks)
        voice.close()
        print("PASS stop from half a sentence, while speaking, false alarms, answers, resuming and corrections")
    }

    /// Who the owner is, from notes that also hold a link and a password.
    private static func owner() async throws {
        let rows = [
            MemoEntry(title: "银行", content: "DBS 储蓄账户 272-123456-1，个人使用。", category: "profile"),
            MemoEntry(title: "邮箱、域名、手机号与个人设备", content: "- 邮箱：首选个人 Gmail `xiaoman@example.com`\n- 某站账号 wn1234567，password 在保险箱", category: "profile"),
            MemoEntry(title: "个人基本资料与身份", content: "姓名：林小满（常称 Mr Lin）。主页 https://example.com/me 。", category: "profile"),
            MemoEntry(title: "体检备注", content: "吃虾以后手臂会起疹子。", category: "note")]
        let client = NiuMemoClient(sharePreferences: false, rows: rows)
        let library = MemoConversation(client: client)
        var read = [String]()
        let models = DiveAssistant.Models(decide: { _, _ in .clarify }, chat: { _, _ in nil }, read: { _, _, notes in
            read = notes
            return MemoReading(answer: "吃虾以后手臂会起疹子。", sources: [notes.firstIndex { $0.contains("虾") } ?? 0])
        })
        var spoken = [String](), commands = [String]()
        let voice = SkydiveVoice(memory: library, models: models) { TestEars() }
        voice.permitted = { true }
        voice.speak = { spoken.append($0) }
        voice.forward = { commands.append($0); return true }
        try await voice.prepare()
        try await until { library.card != nil }
        for (words, answer) in [("我的名字是什么", "林小满"), ("我的个人邮箱是什么？", "xiaoman@example.com"), ("你知道我是谁吗", "林小满")] {
            let searches = client.searches.count, count = spoken.count
            precondition(voice.accept(words))
            try await until { spoken.count == count + 1 }
            precondition(spoken.last!.contains(answer) && !spoken.last!.contains("272"), spoken.last!)
            precondition(client.searches.count == searches && read.isEmpty, "the card needs no search and no model")
        }
        // A question about oneself looks in the notes, even when the classifier isn't sure.
        precondition(voice.accept("我对什么食物会不舒服"))
        try await until { spoken.count == 4 }
        precondition(spoken.last!.contains("虾") && read.allSatisfy { !$0.contains("272-123456-1") && !$0.contains("password") && !$0.contains("https") })
        precondition(read.contains { $0.contains("xiaoman@example.com") } && read.contains { $0.contains("林小满") }, "\(read)")
        // Access ended: nothing is said from memory, however recent.
        client.callID = nil
        precondition(voice.accept("我的名字是什么"))
        try await until { spoken.count == 5 }
        precondition(!spoken.last!.contains("林小满") && library.card == nil && commands.isEmpty)
        voice.close()
        print("PASS the owner's name and email at once, private numbers kept back, and nothing after access ends")
    }
}
