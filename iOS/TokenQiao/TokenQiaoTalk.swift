import Foundation

/// Everything said and done in a TokenQiao call, in words. Pictures are never kept.
struct TokenQiaoHistory {
    typealias Done = (step: TokenQiaoStep, ok: Bool, note: String)
    private(set) var entries = [[String: Any]]()

    mutating func owner(_ words: String) { entries.append(["role": "user", "content": "The owner says: " + words]) }
    mutating func stopped() { entries.append(["role": "assistant", "content": "I stopped there, because the owner said something new or the line dropped."]) }
    /// A step and its result always go together, or the next request is refused.
    mutating func add(_ text: String, _ done: [Done]) {
        guard !done.isEmpty else {
            if !text.isEmpty { entries.append(["role": "assistant", "content": text]) }
            return
        }
        entries.append(["role": "assistant", "content": text, "tool_calls": done.map {
            ["id": $0.step.id, "type": "function",
             "function": ["name": $0.step.name, "arguments": TokenQiaoSteps.valid($0.step.arguments) ? $0.step.arguments : "{}"]] as [String: Any]
        }])
        for one in done { entries.append(["role": "tool", "tool_call_id": one.step.id, "content": (one.ok ? "ok. " : "failed. ") + one.note]) }
        trim()
    }
    /// The oldest go first. The request at hand always stays, however many steps it takes.
    private mutating func trim() {
        guard entries.count > 160 else { return }
        let request = entries.last { $0["role"] as? String == "user" }
        var kept = Array(entries.suffix(90).drop { $0["role"] as? String == "tool" })
        if let request, !kept.contains(where: { $0["role"] as? String == "user" }) { kept.insert(request, at: 0) }
        entries = kept
    }
}

/// Replies are read out loud, and the shared microphone hears them too.
struct TokenQiaoEcho {
    /// Each reply as every run of its sentences, since a pause may cut it anywhere.
    private var spoken = [[String]]()

    static func plain(_ text: String) -> String { String(text.lowercased().filter { $0.isLetter || $0.isNumber }) }
    mutating func speaking(_ words: String) {
        let parts = words.components(separatedBy: CharacterSet(charactersIn: "。！？!?.,，、;；:：\n")).map(Self.plain).filter { !$0.isEmpty }.prefix(16)
        var runs = [String]()
        for start in parts.indices {
            var run = ""
            for part in parts[start...] { run += part; runs.append(run) }
        }
        spoken = Array((spoken + [runs]).suffix(4))
    }
    /// Close to something that was read out. A word may be heard wrong, but the
    /// owner's "Send it" isn't an echo of "Should I send it?".
    func matches(_ heard: String) -> Bool {
        let words = Self.plain(heard)
        return !words.isEmpty && spoken.joined().contains { $0 == words || Self.alike($0, words) > 0.72 }
    }
    private static func alike(_ a: String, _ b: String) -> Double {
        let first = pairs(a), second = pairs(b)
        guard !first.isEmpty, !second.isEmpty else { return 0 }
        let shared = first.reduce(0) { $0 + min($1.value, second[$1.key] ?? 0) }
        return 2 * Double(shared) / Double(first.values.reduce(0, +) + second.values.reduce(0, +))
    }
    private static func pairs(_ text: String) -> [String: Int] {
        let signs = Array(text)
        return zip(signs, signs.dropFirst()).reduce(into: [:]) { $0[String([$1.0, $1.1]), default: 0] += 1 }
    }
}
