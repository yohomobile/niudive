import Foundation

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
        var made = [ScriptedEars](), said = [String](), parts = [String](), quiet = false
        let ears = OwnerEars(pause: { _ in .milliseconds(10) }) {
            let next = ScriptedEars()
            next.fails = made.count < 2
            made.append(next)
            return next
        }
        ears.said = { said.append($0) }
        ears.hearing = { parts.append($0) }
        ears.permitted = { !quiet }

        // Recognition that won't start is tried again behind the call.
        ears.start(); ears.start()
        precondition(made.isEmpty)
        try await until { made.count == 3 }
        precondition(made[0].closed && made[1].closed)
        let now = made[2]

        // Whatever it hears, also "停", is only overheard and in order.
        now.hear("记住", final: false)
        for words in ["记住我喜欢靠窗", "停", "打开携程"] { now.hear(words) }
        try await until { said.count == 3 }
        precondition(parts == ["记住"] && said == ["记住我喜欢靠窗", "停", "打开携程"])

        // The phone's own voice and noise are no words of the owner's.
        quiet = true
        now.hear("好的，已经打开了")
        try await Task.sleep(for: .milliseconds(30))
        quiet = false
        now.hear("……")
        now.hear("记住我的狗叫大米")
        try await until { said.count == 4 }
        precondition(said.last == "记住我的狗叫大米")

        // When it can't hear any more, it listens again.
        now.breaks()
        try await until { made.count == 4 }
        precondition(now.closed)
        made[3].hear("记住明天开会")
        try await until { said.last == "记住明天开会" }

        ears.close()
        precondition(made[3].closed)
        ears.start()
        try await Task.sleep(for: .milliseconds(30))
        precondition(made.count == 4)
        print("PASS a listener beside the call: parts, whole sentences, the phone's own voice, retries, and nothing held back")
    }
}
