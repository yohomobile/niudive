import Foundation

/// Recognized speech is data, never a tool name. Only the explicit save phrases
/// open a draft. The caller still has to show it for review before any submission.
enum MemoVoiceIntent: Equatable {
    case search(String)
    case remember(String)

    static func parse(_ text: String) -> Self? {
        let spaces = CharacterSet.whitespacesAndNewlines
        let separators = spaces.union(CharacterSet(charactersIn: ",，。:：!?！？.、"))
        var words = text.trimmingCharacters(in: separators)
        guard !words.isEmpty else { return nil }
        for lead in ["hey niumemo", "hey niu memo", "niumemo", "niu memo", "please", "请", "請"] {
            if let range = words.range(of: lead, options: [.anchored, .caseInsensitive]),
               !lead.last!.isASCII || range.upperBound == words.endIndex || !words[range.upperBound].isLetter {
                words = String(words[range.upperBound...]).trimmingCharacters(in: separators)
            }
        }
        let savePrefixes = ["帮我记住", "幫我記住", "帮我记下", "幫我記下", "记一下", "記一下",
                            "记住", "記住", "记下来", "記下來", "记下", "記下", "保存记忆", "保存記憶",
                            "remember that", "remember", "save a memory", "save this memory", "make a note"]
        for prefix in savePrefixes {
            guard let range = words.range(of: prefix, options: [.anchored, .caseInsensitive]) else { continue }
            let rest = words[range.upperBound...]
            if prefix.last!.isASCII, let next = rest.first, next.isLetter { continue }
            if ["了吗", "了嗎", "吗", "嗎", "的"].contains(where: { rest.hasPrefix($0) }) { break }
            let draft = rest.trimmingCharacters(in: separators)
            return draft.isEmpty ? nil : .remember(draft)
        }
        return words.isEmpty ? nil : .search(words)
    }

    static func chinese(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
    }

    static func reply(_ found: [MemoEntry], question: String) -> String {
        let zh = chinese(question)
        guard let item = found.first else {
            return zh ? "没查到匹配的已批准记忆。" : "No approved memory matched your search."
        }
        var sentences: [String] = []
        if item.stale { sentences.append(zh ? "这条记忆可能已经过时。" : "This memory may be out of date.") }
        if item.disputed { sentences.append(zh ? "这条记忆存在争议。" : "This memory is disputed.") }
        // Keep paired translations in the sample workspace readable in either language.
        let content = item.content.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let parts = content.components(separatedBy: ". 示例")
        if item.title.hasPrefix("Demo "), parts.count == 2 {
            sentences.append(zh ? "示例" + parts[1] : parts[0] + ".")
        } else {
            let excerpt = content.isEmpty ? item.title : content
            sentences.append(String(excerpt.prefix(230)) + (excerpt.count > 230 ? "…" : ""))
        }
        if found.count > 1 { sentences.append(zh ? "屏幕上还有其他匹配结果。" : "There are more matches on screen.") }
        return sentences.joined(separator: " ")
    }

    // memory_search matches any term. Don't send filler such as "what" or
    // "my" on its own, or speak an unrelated match to a short question.
    static func query(_ question: String) -> String {
        let lower = question.lowercased()
        let topics = [
            ["咖啡", "拿铁", "拿鐵", "coffee", "latte"],
            ["行李", "打包", "packing", "pack", "luggage"],
            ["行程", "itinerary"],
            ["座位", "座席", "靠窗", "过道", "過道", "走道", "seat", "aisle"]
        ]
        let stop: Set<String> = ["a","about","an","and","are","can","did","do","does","find","for","from",
            "get","have","i","in","is","it","like","look","me","memories","memory","my","of","on","please",
            "recall","remember","said","say","search","show","tell","that","the","to","up","was","what",
            "when","where","which","who","would","you","s"]
        let pieces = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let keywords = pieces.filter { !stop.contains($0) }
        let matches = topics.filter { group in group.contains { word in
            word.first!.isASCII ? pieces.contains(word) : lower.contains(word)
        } }
        let terms = matches.isEmpty ? keywords : matches.flatMap { $0 }
        return terms.prefix(12).joined(separator: " ")
    }
}

extension NiuMemoClient {
    func recall(_ question: String, in workspace: MemoWorkspace) async throws -> [MemoEntry] {
        let terms = MemoVoiceIntent.query(question)
        guard !terms.isEmpty else { return [] }
        return try await search(terms, in: workspace)
    }
}
