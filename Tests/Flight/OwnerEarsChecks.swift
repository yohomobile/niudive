import Foundation

enum RouterEars { struct Words { let text: String; let final: Bool; let finished: Double } }

final class ScriptedEars: CallEars {
    struct Broken: Error {}
    let mayRetry = true
    var fails = false
    private(set) var closed = false
    private let (stream, feed) = AsyncThrowingStream.makeStream(of: RouterEars.Words.self, throwing: Error.self)
    private var reader: AsyncThrowingStream<RouterEars.Words, Error>.Iterator?
    func open() async throws { if fails { throw Broken() }; reader = stream.makeAsyncIterator() }
    func send(_ sound: Data) {}
    func next() async throws -> RouterEars.Words? { try await reader?.next() }
    func close() { closed = true; feed.finish() }
    func hear(_ text: String, final: Bool = true) { feed.yield(.init(text: text, final: final, finished: 1)) }
    func breaks() { feed.finish(throwing: Broken()) }
}

@main @MainActor struct OwnerEarsChecks {
    static func until(_ what: () -> Bool, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !what() { precondition(ContinuousClock.now < end, "line \(line)"); try await Task.sleep(for: .milliseconds(2)) }
    }
    static func main() async throws {
        let latch = StopLatch()
        var made = [ScriptedEars](), stops = [String](), said = [String](), parts = [String](), failing = 2, asked = false, quiet = false
        let ears = OwnerEars(latch: latch, pause: { _ in .milliseconds(10) }) {
            let next = ScriptedEars()
            next.fails = made.count < failing
            made.append(next)
            return next
        }
        ears.stopped = { stops.append($0) }
        ears.said = { said.append($0) }
        ears.hearing = { parts.append($0) }
        ears.answering = { asked }
        ears.permitted = { !quiet }

        // Recognition that won't start is tried again behind the call, and holds nothing back.
        ears.start(); ears.start()
        precondition(made.isEmpty && !ears.listening && !latch.blocks)
        try await until { ears.listening }
        precondition(made.count == 3 && made[0].closed && made[1].closed)
        let now = made[2]

        // Requests and questions about the past are only overheard. Nothing holds the phone.
        now.hear("打开携程", final: false)
        now.hear("打开携程，订上次东京那家酒店")
        try await until { said.count == 1 }
        precondition(parts == ["打开携程"] && stops.isEmpty && !latch.blocks)

        // Half a stop holds, the whole one stops, and the next request lets go.
        now.hear("停", final: false)
        try await until { latch.blocks }
        precondition(!latch.stopped && stops.isEmpty)
        now.hear("停一下")
        try await until { stops == ["停一下"] }
        precondition(latch.stopped && said.count == 1)
        now.hear("继续")
        try await until { said.count == 2 }
        precondition(!latch.blocks)
        now.hear("取消", final: false)
        now.hear("取消明天的闹钟")
        try await until { said.last == "取消明天的闹钟" }
        precondition(!latch.blocks && stops.count == 1)

        // "取消" can answer Skydive's question. After a stop, it doesn't lift the stop.
        asked = true
        now.hear("取消")
        try await until { said.last == "取消" }
        precondition(!latch.blocks && stops.count == 1)
        now.hear("停"); now.hear("算了")
        try await until { said.last == "算了" }
        precondition(latch.stopped && stops.last == "停")
        asked = false

        // Its own voice is no request, but a stop always counts.
        quiet = true
        now.hear("好的，已经打开了")
        now.hear("停下")
        try await until { stops.last == "停下" }
        precondition(latch.stopped && said.last == "算了")
        quiet = false

        // When it can't hear any more, a stop doesn't last for ever, and it listens again.
        now.breaks()
        try await until { !latch.blocks && ears.listening }
        precondition(made.count == 4 && now.closed)
        made[3].hear("打开地图")
        try await until { said.last == "打开地图" }

        ears.close()
        precondition(made[3].closed && !ears.listening)
        ears.start()
        try await Task.sleep(for: .milliseconds(30))
        precondition(made.count == 4)
        failing = 0

        var pace = VoicePace()
        pace.moved(at: 5, spokeAt: 0)
        precondition(pace.summary == nil)
        for (at, spoke) in [(11.2, 10.0), (11.9, 10.0), (20.8, 20.0), (32.0, 30.0), (99.0, 40.0)] { pace.moved(at: at, spokeAt: spoke) }
        precondition(pace.samples.count == 3 && pace.summary == "1.20 s median of 3, 0.80 to 2.00", pace.summary ?? "")
        pace.moved(at: 51.5, spokeAt: 50, toldAt: 51.3)
        precondition(pace.summary?.hasSuffix("of which this iPhone 0.20 s in 1") == true, pace.summary ?? "")
        print("PASS a listener beside the call: stops, answers, its own voice, retries, and nothing else held back")
    }
}
