import Foundation

/// The words that stop the phone. They never need a model or a network, and
/// every kind of call uses the same list.
enum StopWords {
    /// These stop at the end of any sentence: "打开蓝牙，不对，停".
    static let chinese: Set<String> = [
        "停", "停下", "停止", "停下来", "停一下", "停停", "快停", "别点了", "别弄了", "别做了", "别动", "不要了", "算了", "不用了", "取消", "住手", "不要点了", "先别弄了",
        "先别动", "先别点", "先别点了", "先停", "先停下", "先停一下", "停手", "打住", "停止操作", "别操作了", "不要动", "不要操作了",
    ]
    /// These stop only when nothing else was asked. "查一下有没有房，先别下单"
    /// is a request with a limit, not a stop.
    private static let alone: Set<String> = [
        "等等", "等一下", "等下", "先等等", "先等一下", "慢着", "且慢", "别按", "别按了", "别点", "先别付钱", "别付钱", "不要付钱", "先别付款", "别付款", "不要付款",
        "先别下单", "别下单", "不要下单", "先别提交", "别提交", "不要提交", "先别买", "别买", "先别发", "别发", "别发送",
    ]
    private static let filler: Set<String> = ["不", "不对", "不是", "不不", "不不不", "喂", "哎", "嘿", "诶", "好了", "好", "行了"]
    static let english: Set<String> = ["stop", "stop it", "stop that", "no stop", "no no", "cancel", "cancel that", "never mind", "nevermind", "forget it"]

    static func stops(_ words: String) -> Bool {
        let parts = clauses(words)
        if let last = parts.last {
            if chinese.contains(last) { return true }
            if alone.contains(last) { return parts.allSatisfy { alone.contains($0) || chinese.contains($0) || filler.contains($0) } }
        }
        // "Tap on the letter A. No, stop." A comma belongs to its sentence.
        let sentences = words.lowercased().split { ".!?".contains($0) }.map(plain).filter { !$0.isEmpty }
        return sentences.last.map(english.contains) == true
    }

    /// Only the bare word. "继续播放" is a request of its own.
    static func resumes(_ words: String) -> Bool {
        let parts = clauses(words)
        if parts.count == 1, ["继续", "接着", "接着做", "继续做", "继续操作", "可以继续", "可以继续了"].contains(parts[0]) { return true }
        return ["continue", "go on", "resume", "carry on", "keep going"].contains(plain(words[...]))
    }

    /// Skydive asked something, and this can be the answer. "停" never is.
    static func declines(_ words: String) -> Bool {
        let parts = clauses(words)
        if parts.count == 1, ["取消", "算了", "不用了", "不要了"].contains(parts[0]) { return true }
        return ["cancel", "never mind", "nevermind", "no no", "forget it"].contains(plain(words[...]))
    }

    private static func clauses(_ words: String) -> [String] {
        guard words.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }) else { return [] }
        let simple = words.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? words
        return simple.split { "，,。.!！?？;；、 \n".contains($0) }
            .map { String($0).replacingOccurrences(of: "(?:吧|啊|呀|嘛|哦|啦)+$", with: "", options: .regularExpression) }
            .filter { !$0.isEmpty }
    }
    private static func plain(_ text: Substring) -> String {
        text.lowercased().filter { $0.isLetter || $0 == " " }.split(separator: " ").joined(separator: " ")
    }
}

/// While this blocks, no gesture reaches the phone, whoever chose it. Half a
/// sentence is enough to hold it, because waiting for the end of one takes
/// most of a second. Only a request from the owner opens it again.
final class StopLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var heldAt: TimeInterval?, halted = false, stops = 0
    private let clock: () -> TimeInterval
    /// Recognition may be cut off after "停". Without an end, it was a stop.
    static let patience = 3.0
    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    var blocks: Bool { lock.withLock { heldAt != nil || halted } }
    /// The owner really said stop, and hasn't asked for anything since.
    var stopped: Bool { lock.withLock { halted || heldAt.map { clock() - $0 > Self.patience } == true } }

    /// Words that may still change. True when they hold the phone from now on.
    @discardableResult func overhear(_ words: String) -> Bool {
        guard StopWords.stops(words) else { return false }
        return lock.withLock {
            guard heldAt == nil else { return false }
            heldAt = clock()
            return !halted
        }
    }
    /// The whole sentence. "取消明天的闹钟" lets go of what "取消" held.
    @discardableResult func decide(_ words: String) -> Bool {
        let stops = StopWords.stops(words)
        lock.withLock { heldAt = nil; halted = halted || stops; if stops { self.stops += 1 } }
        return stops
    }
    func stop() { lock.withLock { heldAt = nil; halted = true; stops += 1 } }
    func release() { lock.withLock { heldAt = nil; halted = false } }
    /// Which stop this is. A timer for one must not lift the next.
    var count: Int { lock.withLock { stops } }
    func release(only count: Int) { lock.withLock { if stops == count { heldAt = nil; halted = false } } }
}
