import CoreGraphics
import Foundation

// Stand-ins for the phone. No microphone, screen, Keychain or real network.
@MainActor final class GlideAccount {}
enum SpeechChoice { nonisolated(unsafe) static var aloud = false }
@MainActor final class PhoneCapture {
    var latestFrame: CGImage? = TokenQiaoProbe.keypad()
    var lastFrameAt = ProcessInfo.processInfo.systemUptime
    var pose: ScreenPose?
}
final class TestEars: CallEars, @unchecked Sendable {
    let mayRetry = true
    private let stream = AsyncStream<RouterEars.Words>.makeStream()
    private var words: AsyncStream<RouterEars.Words>.Iterator
    init() { words = stream.stream.makeAsyncIterator() }
    func open() async throws {}
    func send(_ sound: Data) {}
    func next() async throws -> RouterEars.Words? { await words.next() }
    func close() { stream.continuation.finish() }
    func hear(_ text: String, final: Bool = true) { stream.continuation.yield(RouterEars.Words(text: text, final: final, finished: 1)) }
}

@main @MainActor struct TokenQiaoChecks {
    nonisolated static let key = "local-test-key"
    static func main() async throws {
        checkSteps()
        checkKey()
        checkHistory()
        checkEcho()
        let server = CommandLine.arguments[1]
        @Sendable func access(_ route: String) -> TokenQiao.Access { .init(base: server + "/" + route + "/v1", key: key, model: "gpt-6.1-sol", pixels: true) }
        async let probe: Void = checkProbe(access)
        async let call: Void = checkCall(access)
        async let consent: Void = checkConsent(access)
        async let replaced: Void = checkReplaced(access)
        async let no: Void = checkNo(access)
        async let switched: Void = checkSwitched(access)
        async let long: Void = checkCutShort(access)
        async let deaf: Void = checkDeaf(access)
        async let closing: Void = checkClosing(access)
        async let refused: Void = checkRefused(access)
        _ = try await (probe, call, consent, replaced, no, switched, long, deaf, closing, refused)
        try await checkQuoted(access)
    }

    /// The cause of every step being turned down before build 58.
    static func checkSteps() {
        typealias Piece = TokenQiaoSteps.Piece
        var steps = TokenQiaoSteps()
        precondition(steps.add([Piece(index: 1, id: "a", name: "tap", arguments: "")]).isEmpty)
        precondition(steps.add([Piece(index: 1, id: nil, name: nil, arguments: #"{"x":"#)]).isEmpty)
        precondition(steps.add([Piece(index: 1, id: nil, name: nil, arguments: #"5}"#)]) == [TokenQiaoStep(id: "a", name: "tap", arguments: #"{"x":5}"#)])
        // A gap in the numbers is no step, and one without arguments ends with the answer.
        precondition(steps.add([Piece(index: 4, id: "b", name: "ignore", arguments: nil)]).isEmpty)
        precondition(steps.finish() == [TokenQiaoStep(id: "b", name: "ignore", arguments: "")] && steps.finish().isEmpty)
        var next = TokenQiaoSteps()
        _ = next.add([Piece(index: 2, id: "c", name: "ignore", arguments: "")])
        precondition(next.add([Piece(index: 3, id: nil, name: "wait", arguments: "{}")]).map(\.id) == ["c", "call_3"])
        print("PASS steps are read whatever number they start at")
    }
    static func checkKey() {
        func bound(_ base: String) -> Data { try! JSONEncoder().encode(TokenQiaoKey.Bound(base: base, key: "example")) }
        precondition(TokenQiaoKey.key(in: bound(TokenQiao.home)) == "example" && TokenQiaoKey.key(in: bound("https://other.example/v1")) == nil)
        precondition(TokenQiaoKey.key(in: Data("example".utf8)) == nil)
        precondition(TokenQiao.fits(key: "abc") && !TokenQiao.fits(key: "") && !TokenQiao.fits(key: "a\nb") && !TokenQiao.fits(model: "a b"))
        print("PASS a key saved for another address isn't used")
    }

    static func checkHistory() {
        var history = TokenQiaoHistory()
        history.owner("Something old")
        history.add("Done", [])
        history.owner("Read every page")
        for turn in 0..<60 { history.add("", (0..<5).map { (TokenQiaoStep(id: "\(turn)-\($0)", name: "tap", arguments: "{}"), true, "") }) }
        let entries = history.entries
        precondition(entries.count <= 160 && entries[0]["content"] as? String == "The owner says: Read every page")
        var waiting = [String]()
        for entry in entries.dropFirst() {
            if entry["role"] as? String == "tool" { precondition(entry["tool_call_id"] as? String == waiting.removeFirst()) } else {
                precondition(waiting.isEmpty)
                waiting = (entry["tool_calls"] as! [[String: Any]]).map { $0["id"] as! String }
            }
        }
        precondition(waiting.isEmpty)
        print("PASS a long job never loses the request")
    }
    static func checkEcho() {
        var echo = TokenQiaoEcho()
        echo.speaking("好的。我已经打开了日历，明天有两个会议。")
        echo.speaking("I found the message. Should I send it?")
        for heard in ["好的", "我已经打开了日历", "我已经打开了日历，明天有两个会议", "明天有两个会以", "I found the message", "Should I sent it?"] { precondition(echo.matches(heard), heard) }
        for heard in ["Send it", "好", "打开微信", "Yes", "删掉明天的会议"] { precondition(!echo.matches(heard), heard) }
        print("PASS the phone's own voice isn't taken for the owner's")
    }

    static func checkProbe(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        guard case .hit = await TokenQiaoProbe.run(access("probe")) else { preconditionFailure() }
        guard case .turned(pixels: false, _) = await TokenQiaoProbe.run(access("thousandths")) else { preconditionFailure() }
        for (route, expected) in [("wrong", "isn’t the 6"), ("words", "I can’t see it."), ("empty", "empty answer")] {
            guard case .missed(let why) = await TokenQiaoProbe.run(access(route)), why.contains(expected) else { preconditionFailure(route) }
        }
        for (route, expected) in [("denied", ["accept the key", "HTTP 401", "[key]", "req_test-1"]), ("broke", ["no credit", "Insufficient balance"]),
                                  ("failed", ["Model currently unavailable"]), ("plain", ["Streaming is off"]), ("moved", ["HTTP 307"])] {
            guard case .failed(let why) = await TokenQiaoProbe.run(access(route)) else { preconditionFailure(route) }
            precondition(expected.allSatisfy(why.contains) && !why.contains(key), why)
        }
        print("PASS the test tells a hit, a miss and each refusal apart, never shows the key and follows no redirect")
    }

    final class Seen { var taps = [Gesture](), answers = [String](), faults = [FlightFault](), asks = [OwnerAsk]() }
    static func open(_ access: TokenQiao.Access, yes: Bool = true) async -> (TokenQiaoCall, TestEars, Seen, PhoneCapture, Task<Void, Error>) {
        let ears = TestEars(), seen = Seen(), capture = PhoneCapture(), call = TokenQiaoCall(access: access) { ears }
        call.valid = { true }
        call.clear = { true }
        call.perform = { seen.taps.append($0); return true }
        call.onAnswer = { seen.answers.append($0) }
        call.onError = { if let fault = $0 { seen.faults.append(fault) } }
        call.onAsk = { [weak call] ask in seen.asks.append(ask); Task { call?.answer(ask.id, yes) }; return true }
        let line = Task { try await call.connect(account: GlideAccount(), capture: capture, earlier: nil) }
        await wait { call.alive }
        call.arm()
        return (call, ears, seen, capture, line)
    }
    static func wait(_ line: Int = #line, _ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
        precondition(done(), "Nothing happened, line \(line)")
    }

    static func checkCall(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (call, ears, seen, _, line) = await open(access("call"))
        ears.hear("Tap", final: false)
        ears.hear("Tap the two buttons.")
        await wait { !seen.answers.isEmpty }
        precondition(seen.taps.count == 2 && seen.answers == ["Done"] && seen.faults.isEmpty, "\(seen.taps) \(seen.answers)")
        // The request, two steps with their results, and the answer with its own.
        await wait { call.history.entries.count == 6 }
        precondition(call.counters["heard"] == 1)
        let next = TokenQiaoCall(access: access("call")) { TestEars() }
        next.resume(after: call)
        precondition(next.history.entries.count == 6)
        call.close()
        try await line.value
        precondition(!call.alive && !call.say("Again"))
        print("PASS a spoken request becomes two taps and an answer")
    }
    static func checkConsent(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (call, _, seen, _, line) = await open(access("consent"))
        precondition(call.say("Pay for it"))
        await wait { !seen.answers.isEmpty }
        precondition(seen.asks.count == 1 && seen.taps.count == 1 && seen.answers == ["Paid"])
        call.close()
        try await line.value
        print("PASS a step that needs the owner waits for them")
    }
    static func checkNo(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (call, ears, seen, _, line) = await open(access("refused"), yes: false)
        // The phone reads the question out. That isn't the owner.
        call.onAsk = { [weak call] ask in
            seen.asks.append(ask)
            ears.hear("Please confirm. Pay 5 dollars?")
            Task { try? await Task.sleep(for: .milliseconds(200)); call?.answer(ask.id, false) }
            return true
        }
        precondition(call.say("Buy it"))
        await wait { !seen.answers.isEmpty }
        precondition(seen.asks.count == 1 && seen.taps.isEmpty && seen.answers == ["Left it"] && call.counters["heard"] == nil, "\(seen.taps) \(seen.answers)")
        call.close()
        try await line.value
        print("PASS after a no, nothing of the same answer is done")
    }
    static func checkSwitched(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (call, _, seen, _, line) = await open(access("switched"))
        precondition(call.say("Send it"))
        try await Task.sleep(for: .milliseconds(300))
        call.changeView(7, after: 0)
        await wait { !seen.answers.isEmpty }
        precondition(seen.taps.isEmpty && seen.answers == ["Looked again"], "\(seen.taps)")
        call.close()
        try await line.value
        print("PASS a key meant for one app is never pressed in another")
    }
    static func checkCutShort(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (quiet, _, silent, _, first) = await open(access("tap-then-nothing"))
        precondition(quiet.say("Tap it"))
        await wait { silent.taps.count == 1 && quiet.history.entries.count == 3 }
        try await Task.sleep(for: .milliseconds(700))
        precondition(silent.faults.isEmpty && quiet.errors == 0 && quiet.alive)
        quiet.close()
        try await first.value
        // Noise in the middle of a job. What was tapped is known, and the job goes on.
        let (call, ears, seen, _, line) = await open(access("resumed"))
        ears.hear("Long job")
        await wait { seen.taps.count == 1 }
        let next = TokenQiaoCall(access: access("call")) { TestEars() }
        next.resume(after: call)
        precondition(next.history.entries.count == 4, "\(next.history.entries)")
        ears.hear("Some noise")
        await wait { !seen.answers.isEmpty }
        precondition(seen.answers == ["Finished it"] && seen.taps.count == 1)
        call.close()
        try await line.value
        // Three sentences in a row. None is lost.
        let (other, more, heard, _, last) = await open(access("three"))
        more.hear("The first")
        await wait { heard.taps.count == 1 }
        more.hear("The second")
        more.hear("The third")
        await wait { !heard.answers.isEmpty }
        precondition(heard.answers == ["All three"])
        other.close()
        try await last.value
        print("PASS a job survives noise, keeps what was done and hears every sentence")
    }
    static func checkDeaf(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        final class Deaf: CallEars { let mayRetry = true; func open() async throws {}; func send(_ sound: Data) {}; func close() {}
            func next() async throws -> RouterEars.Words? { throw URLError(.unknown) } }
        var opened = 0
        let call = TokenQiaoCall(access: access("call")) { opened += 1; return Deaf() }
        call.valid = { true }
        let line = Task { try await call.connect(account: GlideAccount(), capture: PhoneCapture(), earlier: nil) }
        await wait { opened == 4 }
        try await Task.sleep(for: .milliseconds(1000))
        precondition(opened == 4, "\(opened)")
        call.close()
        _ = try? await line.value
        print("PASS hearing that keeps failing is tried less and less")
    }
    /// Ending at any moment of a request must not take the app down.
    static func checkClosing(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        for pause in stride(from: 0, through: 60, by: 4) {
            let (call, _, seen, _, line) = await open(access("call"))
            precondition(call.say("Tap the two buttons."))
            try await Task.sleep(for: .milliseconds(pause))
            call.close()
            let taps = seen.taps.count
            try await line.value
            try await Task.sleep(for: .milliseconds(20))
            precondition(seen.taps.count == taps)
        }
        print("PASS a call can end at any moment")
    }
    /// What the server writes may repeat the owner's words. It is never kept.
    static func checkQuoted(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (call, _, seen, _, line) = await open(access("quoted"))
        precondition(call.say("Send my PIN 4821"))
        await wait { !seen.faults.isEmpty }
        call.close()
        try await line.value
        precondition(!seen.faults[0].message.contains("4821") && TokenQiao.last?.contains("HTTP 400") == true && TokenQiao.last?.contains("4821") == false && TokenQiao.said.contains("4821"))
        TokenQiao.last = nil
        print("PASS a server's words stay out of notifications and storage")
    }
    static func checkReplaced(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (call, ears, seen, _, line) = await open(access("replaced"))
        ears.hear("First")
        try await Task.sleep(for: .milliseconds(400))
        ears.hear("No, the second")
        await wait { !seen.answers.isEmpty }
        try await Task.sleep(for: .milliseconds(1500))
        precondition(seen.answers == ["Second"] && seen.taps.isEmpty, "\(seen.answers) \(seen.taps)")
        call.close()
        try await line.value
        print("PASS a new request replaces the one before, and nothing of that one is tapped")
    }
    static func checkRefused(_ access: @Sendable (String) -> TokenQiao.Access) async throws {
        let (call, ears, seen, _, line) = await open(access("denied"))
        ears.hear("Open Notes")
        await wait { !seen.faults.isEmpty }
        precondition(seen.faults.count == 1 && seen.faults[0].message.contains("HTTP 401") && !call.mayRejoin && seen.taps.isEmpty)
        call.close()
        try await line.value
        // The phone turned the call down. That isn't tried again.
        let other = TokenQiaoCall(access: access("call")) { TestEars() }
        var tries = 0
        other.onConnected = { tries += 1; throw FlightFault.vpnLost }
        do { try await other.connect(account: GlideAccount(), capture: PhoneCapture(), earlier: nil); preconditionFailure() } catch let fault as FlightFault { precondition(fault == .vpnLost && tries == 1) }
        other.close()
        print("PASS a refused key ends the call and says why")
    }
}
