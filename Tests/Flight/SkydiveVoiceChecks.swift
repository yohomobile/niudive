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
        let voice = SkydiveVoice(memory: library) { sources.removeFirst() }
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
        precondition(spoken[0].contains("NiuMemo") && commands.isEmpty && client.searches.isEmpty)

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

        // Foreground private tap closes the automatic transcriber, including
        // lookup continuations. Resuming uses a new source and no old audio.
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
        let blocked = SkydiveVoice(memory: library) { unavailable }
        do { try await blocked.prepare(); fatalError("No raw audio fallback allowed") } catch {}
        precondition(unavailable.closed && !blocked.input.enabled)
        blocked.close()
        print("PASS Skydive automatic voice, status, private recall, commands, interruptions, resume, failure and revoke")
    }
}
