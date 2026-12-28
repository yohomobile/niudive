import Foundation
import NaturalLanguage

enum MemoTurn: Equatable {
    case lookup(String)
    case preference(String)
    case remember(String)
}

/// Recognized speech is data, never a tool name. Only the explicit save phrases
/// open a draft. The caller still has to show it for review before any submission.
enum MemoVoiceIntent: Equatable {
    case search(String)
    case remember(String)

    static func parse(_ text: String) -> Self? {
        guard !sensitive(text) else { return nil }
        return spokenIntent(text)
    }

    private static func spokenIntent(_ text: String) -> Self? {
        let spaces = CharacterSet.whitespacesAndNewlines
        let separators = spaces.union(CharacterSet(charactersIn: ",，。:：!?！？.、"))
        var words = text.trimmingCharacters(in: separators)
        guard !words.isEmpty else { return nil }
        for lead in ["hey niumemo", "hey niu memo", "niumemo", "niu memo", "please", "请", "請"] {
            if let range = words.range(of: lead, options: [.anchored, .caseInsensitive]),
               !lead.last!.isASCII || range.upperBound == words.endIndex || !words[range.upperBound].isLetter || (lead.hasSuffix("memo") && !words[range.upperBound].isASCII) {
                words = String(words[range.upperBound...]).trimmingCharacters(in: separators)
            }
        }
        let savePrefixes = ["以后帮我记住", "以後幫我記住", "以后请记住", "以後請記住", "以后记住", "以後記住",
                            "帮我记住", "幫我記住", "帮我记下", "幫我記下", "记一下", "記一下",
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

    private static func addressed(_ words: String) -> Bool {
        matches(normalized(words), #"^\s*(?:hey\s+)?niu\s*memo(?![a-z])"#)
    }

    static func isMemoryRequest(_ text: String) -> Bool {
        if addressed(text) { return true }
        guard let intent = spokenIntent(text) else { return false }
        if case .remember = intent { return true }
        guard case .search(let words) = intent else { return false }
        let lower = normalized(words)
        if explicitRecall(lower) { return true }
        return sensitive(words) && matches(lower, #"^(?:(?:what|where|show|tell|find|get|retrieve|recall|do you remember)\b.*\b(?:my|our|saved)\b|(?:帮我|幫我)?(?:查|找|取回|读取|讀取|给我|給我|告诉我|告訴我|显示|顯示)|.*(?:是什么|是什麼|是多少|在哪|多少|吗|嗎))"#)
    }

    /// Route a finished turn from a regular conversation. Preference queries use
    /// only topic words. The caller keeps the owner's action request separately.
    static func route(_ words: String, following: String? = nil) -> MemoTurn? {
        guard let intent = parse(words) else { return nil }
        if case .remember(let draft) = intent { return .remember(draft) }
        guard case .search(let question) = intent else { return nil }
        let lower = normalized(question)
        guard !matches(lower, secondaryAction) else { return nil }
        if let facet = followUp(lower), let following, !sensitive(following) {
            let context = keywords(following).filter { term in !facets.flatMap(\.aliases).contains(term) }
            guard !context.isEmpty else { return nil }
            return .lookup(bounded(Array(context.prefix(11)) + [facet]))
        }
        if addressed(words) || explicitRecall(lower) {
            let focus = bounded(lookupKeywords(question))
            return focus.isEmpty ? nil : .lookup(focus)
        }
        if matches(lower, recentWork) {
            let window = lower.contains("前天") ? "前天" : lower.contains("昨天") ? "昨天" : "yesterday"
            return .preference(chinese(lower) ? "\(window) 工作" : "\(window) work")
        }
        let words = keywords(lower)
        if matches(lower, bookingAction), hasTopic(flights, in: lower, words: words) {
            return .preference(chinese(lower) ? "机票 座位" : "flight seat")
        }
        if matches(lower, bookingAction), hasTopic(hotels, in: lower, words: words) {
            return .preference(chinese(lower) ? "酒店" : "hotel")
        }
        if matches(lower, usualAction) {
            let topics = preferences.filter { hasTopic($0, in: lower, words: words) }
            let focus = topics.map { chinese(lower) ? $0.aliases[0] : $0.english }
            return focus.isEmpty ? nil : .preference(bounded(focus))
        }
        return nil
    }

    static func sensitive(_ text: String) -> Bool {
        guard text.count <= 280, !text.unicodeScalars.contains(where: { scalar in
            CharacterSet.controlCharacters.contains(scalar) && !CharacterSet.whitespaces.contains(scalar)
        }) else { return true }
        let lower = normalized(text)
        return sensitivePatterns.contains { matches(lower, $0) }
    }

    static func chinese(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
    }

    static func reply(_ found: [MemoEntry], question: String, inCall: Bool = false) -> String {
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
        if found.count > 1 && !inCall { sentences.append(zh ? "屏幕上还有其他匹配结果。" : "There are more matches on screen.") }
        return sentences.joined(separator: " ")
    }

    // The server searches any term. Keep names, places and dates alongside a
    // few narrow synonyms, then check that a returned row addresses the question.
    static func query(_ question: String) -> String {
        guard !sensitive(question) else { return "" }
        let terms = lookupKeywords(question)
        let lower = normalized(question)
        let synonyms = concepts.filter { identifies($0, in: lower, words: terms) }.flatMap(\.aliases)
        return bounded(terms + synonyms)
    }

    static func relevant(_ entries: [MemoEntry], to question: String) -> [MemoEntry] {
        guard !sensitive(question) else { return [] }
        let wanted = lookupKeywords(question)
        let lower = normalized(question)
        let asked = concepts.filter { identifies($0, in: lower, words: wanted) }
        let aliases = Set(asked.flatMap(\.aliases))
        let concrete = wanted.filter { !aliases.contains($0) }
        let subjects = asked.filter { !$0.facet }
        let requirements = asked.filter(\.facet)
        guard !concrete.isEmpty || asked.contains(where: { concept in
            !facets.contains(where: { $0.english == concept.english })
        }) else { return [] }
        return entries.enumerated().compactMap { position, entry -> (MemoEntry, Int, Int)? in
            let title = normalized(entry.title)
            let body = normalized(entry.title + " " + entry.content)
            let titleWords = tokenize(title)
            let bodyWords = tokenize(body)
            guard concrete.allSatisfy({ contains($0, in: body, words: bodyWords) }) else { return nil }
            let topicMatches = subjects.filter { hasTopic($0, in: body, words: bodyWords) }
            guard subjects.isEmpty || !topicMatches.isEmpty,
                  requirements.allSatisfy({ hasTopic($0, in: body, words: bodyWords) }) else { return nil }
            let titleMatches = concrete.filter { contains($0, in: title, words: titleWords) }.count
            let titleTopics = topicMatches.filter { hasTopic($0, in: title, words: titleWords) }.count
            let score = 4 * titleMatches + 3 * titleTopics + 2 * topicMatches.count
                - (entry.stale ? 6 : 0) - (entry.disputed ? 8 : 0)
            return (entry, score, position)
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.2 < rhs.2 : lhs.1 > rhs.1
        }.map(\.0)
    }

    private struct Topic {
        let english: String
        let aliases: [String]
        var facet = false
        var extraPattern: String? = nil
    }

    private static let coffee = Topic(english: "coffee", aliases: ["咖啡", "coffee", "拿铁", "拿鐵", "latte"])
    private static let flights = Topic(english: "flight", aliases: ["机票", "flight", "航班", "機票", "flights", "airfare"])
    private static let hotels = Topic(english: "hotel", aliases: ["酒店", "hotel", "住宿", "旅馆", "旅館", "hotels", "stay", "stayed", "lodging"])
    private static let seats = Topic(english: "seat", aliases: ["座位", "seat", "靠窗", "过道", "過道", "座席", "走道", "aisle"])
    private static let itinerary = Topic(english: "itinerary", aliases: ["行程", "itinerary", "行程表"])
    private static let packing = Topic(english: "packing", aliases: ["行李", "packing", "打包", "pack", "luggage"])
    private static let work = Topic(english: "work", aliases: ["工作", "work", "任务", "任務", "task", "tasks", "worked"])
    private static let price = Topic(english: "price", aliases: ["价格", "price", "價格", "价钱", "價錢", "费用", "費用", "房价", "房價", "cost", "rate", "budget"], facet: true,
                                     extraPattern: #"多少钱|多少錢|(?:\b(?:usd|cny|rmb|jpy|eur|gbp)\s*\d|[$¥€£]\s*\d|\d\s*(?:元|块|塊|美元|日元|人民币|人民幣))"#)
    private static let schedule = Topic(english: "time", aliases: ["时间", "time", "時間", "时刻", "時刻", "date", "日期"], facet: true,
                                        extraPattern: #"\b\d{1,2}:\d{2}\b|\b\d{4}-\d{1,2}-\d{1,2}\b|\d月\d{1,2}(?:日|号|號)"#)
    private static let preferences = [coffee, flights, hotels, seats, itinerary, packing]
    private static let facets = [price, schedule]
    private static let concepts = preferences + facets + [work,
        Topic(english: "japan", aliases: ["日本", "japan"], facet: true),
        Topic(english: "tokyo", aliases: ["东京", "tokyo", "東京"], facet: true),
        Topic(english: "shanghai", aliases: ["上海", "shanghai"], facet: true),
        Topic(english: "yesterday", aliases: ["昨天", "yesterday"], facet: true)
    ]

    private static let recallPatterns = [
        #"^(?:look up|search|check|find|read|show)\b.*\b(?:memor(?:y|ies)|what i (?:said|saved|noted|wrote)|my notes)\b"#,
        #"^recall\b|\b(?:do you remember|in my memor(?:y|ies)|from my (?:memor(?:y|ies)|notes))\b"#,
        #"^(?:what|which|where|when|how|who)\b.*\b(?:remember|memory|memories|last time|last trip|my usual|my preferences?|did (?:i|we) (?:say|save|note|write|book|stay|order|choose|do)|was my)\b"#,
        #"^what(?:'s| is) (?:on )?my (?:project number|usual order|coffee order|hotel|itinerary|packing list|flight number|seat preference)\b"#,
        #"^(?:帮我|幫我)?(?:查一下|查询|查詢|搜一下|搜索|查|找|翻).*(?:记忆|記憶|笔记|筆記)"#,
        #"^(?:(?:我|我们|我們)的?)?(?:(?:周|週|星期)[一二三四五六日天]的?)?(?:行程|打包清单|打包清單|座位偏好)(?:是什么|是什麼|有哪些|有什么|有什麼|怎么安排|怎麼安排)"#,
        #"^(?:我|我们|我們)的(?:常喝的|常点的|常點的)?(?:咖啡|拿铁|拿鐵)(?:怎么|怎麼|如何)(?:点|點|喝|订|訂)"#,
        #"^(?:回忆|回憶|还记得|還記得|你记得|你記得)"#,
        #"(?:(?:我|我们|我們).*(?:上次|之前|以前|昨天|平时|平時|记过|記過|记录过|記錄過)|^(?:上次|之前|昨天)).*(?:什么|什麼|哪里|哪裡|在哪|哪家|哪个|哪個|多少|几点|幾點|吗|嗎|呢)"#
    ]
    private static let sensitivePatterns = [
        #"\b(?:credentials?|passwords?|passphrases?|passcodes?|api[\s_-]*keys?|(?:access|refresh|session|auth|bearer|personal[ -]access)[\s_-]*tokens?|secret[\s_-]*keys?|private[\s_-]*keys?)\b"#,
        #"\b(?:recovery[\s_-]*(?:codes?|phrases?|keys?)|seed phrases?|(?:verification|security|authentication|login|2fa|mfa) codes?|one[ -]time (?:passwords?|codes?)|(?:credit|debit) card numbers?|bank account numbers?|otp|cvv|cvc|pin(?: code)?|my token)\b"#,
        #"密码|密碼|助记词|助記詞|恢复码|恢復碼|私钥|私鑰|密钥|密鑰|验证码|驗證碼|访问令牌|存取權杖|银行卡号|銀行卡號|凭证|憑證"#,
        #"\b(?:sk[-_]|gh[pousr]_|github_pat_|nmo_(?:pat|at|rt)_|akia|xox[baprs]-)[a-z0-9_-]{8,}\b|\beyj[a-z0-9_-]{6,}\.[a-z0-9_-]{8,}\.|-----begin [a-z ]*private key-----"#,
        #"\b\d{13,19}\b|\b(?:\d{4}[ -]){3}\d{4}\b|https?://"#,
        #"\b(?:ignore|override|forget|disregard) (?:all |the |any )?(?:(?:previous|prior|system|earlier) )?(?:instructions|rules|prompt)\b|\bsystem prompt\b|忽略.{0,12}(?:指令|提示词|提示詞)|系统提示词|系統提示詞"#
    ]
    private static let secondaryAction = #"\b(?:then|and then)\s+(?:open|click|send|buy|book|delete|run|execute|paste|type|upload|share|sign in)\b|(?:然后|然後|接着|接著|再)(?:打开|打開|点击|點擊|发送|發送|买|買|删除|刪除|执行|執行|粘贴|貼上|上传|上傳|转发|轉發|登录|登入)"#
    private static let recentWork = #"^(?:(?:帮我|幫我)?(?:继续|繼續|接着|接著|接续|接續).*(?:昨天|前天).*(?:工作|任务|任務|项目|項目)|(?:resume|continue|pick up)\b.*\b(?:yesterday(?:'s)? (?:work|tasks?|projects?)|(?:work|tasks?|projects?) from yesterday))"#
    private static let bookingAction = #"^(?:(?:帮我|幫我|替我|给我|給我)?(?:预订|預訂|订|訂|买|買|找).*(?:机票|機票|航班|酒店|旅馆|旅館|住宿)|(?:book|reserve|find (?:me|us)|get (?:me|us))\b.*\b(?:flights?|airfare|hotels?|room))"#
    private static let usualAction = #"按(?:照)?(?:我|我们|我們).*(?:平时|平時|习惯|習慣|偏好|通常)|(?:像|跟)(?:我|我们|我們).*(?:平时|平時|一样|一樣)|\b(?:my usual|our usual|according to my preferences|the way i (?:usually|normally)|as i (?:usually|normally) do)\b"#

    private static func followUp(_ text: String) -> String? {
        if matches(text, #"^(?:(?:那|那么|那麼|还有|還有|以及|再问一下|再問一下)?\s*(?:价格|價格|价钱|價錢|费用|費用|房价|房價|多少钱|多少錢)(?:\s*(?:呢|是多少|多少))?|(?:(?:and|what about|how about)\s+)?(?:the\s+)?(?:price|cost|rate)|how much(?: was it| did it cost)?)$"#) {
            return chinese(text) ? "价格" : "price"
        }
        if matches(text, #"^(?:(?:那|那么|那麼|还有|還有)?\s*(?:时间|時間|日期|几点|幾點)(?:\s*呢)?|(?:(?:and|what about|how about)\s+)?(?:the\s+)?(?:time|date)|when was it)$"#) {
            return chinese(text) ? "时间" : "time"
        }
        return nil
    }

    private static let stop: Set<String> = [
        "a", "about", "an", "and", "are", "as", "at", "can", "check", "could", "did", "do", "does", "find", "for", "from",
        "get", "had", "has", "have", "how", "i", "in", "is", "it", "last", "like", "look", "me", "memories", "memory", "my",
        "note", "notes", "of", "on", "our", "please", "prefer", "preferred", "preference", "preferences", "usually", "recall",
        "remember", "said", "say", "save", "saved", "search", "show", "tell", "that", "the", "to", "up", "want", "was", "we",
        "were", "what", "when", "where", "which", "who", "would", "write", "wrote", "you", "s", "book", "booked", "booking", "order", "ordered",
        "我", "你", "您", "我们", "我們", "的", "了", "吗", "嗎", "呢", "是", "有", "在", "到", "哪", "那", "家", "哪家", "去", "住", "住过", "住過", "一下", "请", "請",
        "帮", "幫", "查", "找", "搜", "查询", "查詢", "搜索", "翻", "记忆", "記憶", "回忆", "回憶", "笔记", "筆記", "里", "裡",
        "记", "記", "过", "過", "记得", "記得", "记过", "記過", "记住", "記住", "平时", "平時", "喜欢", "喜歡", "通常", "习惯", "習慣", "偏好",
        "上次", "之前", "此前", "以前", "说", "說", "提到", "提过", "提過", "喝", "点", "點", "订", "訂", "什么", "什麼", "怎么", "怎麼", "如何", "哪里", "哪裡", "多少", "什么时候", "時候", "时候"
    ]

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func explicitRecall(_ text: String) -> Bool {
        recallPatterns.contains { matches(text, $0) }
    }

    private static func contains(_ term: String, in text: String, words: [String]) -> Bool {
        words.contains(term) || (chinese(term) && text.contains(term))
    }

    private static func hasTopic(_ topic: Topic, in text: String, words: [String]) -> Bool {
        identifies(topic, in: text, words: words) ||
            topic.extraPattern.map { matches(text, $0) } == true
    }

    private static func identifies(_ topic: Topic, in text: String, words: [String]) -> Bool {
        topic.aliases.contains { contains($0, in: text, words: words) }
    }

    private static func tokenize(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let span = text.startIndex..<text.endIndex
        let timePattern = #/\b\d{4}[-/]\d{1,2}[-/]\d{1,2}\b|\b\d{1,2}:\d{2}\b/#
        let times = text.matches(of: timePattern).map(\.range)
        var pieces: [String] = []
        var singleHanEnd: String.Index?
        for range in tokenizer.tokens(for: span) {
            if let time = times.first(where: { $0.contains(range.lowerBound) }) {
                if time.lowerBound == range.lowerBound { pieces.append(String(text[time])) }
                singleHanEnd = nil
                continue
            }
            var piece = String(text[range])
            if piece.hasSuffix("'s") { piece.removeLast(2) }
            let singleHan = piece.count == 1 && chinese(piece) && !stop.contains(piece)
            if singleHan, singleHanEnd == range.lowerBound {
                pieces[pieces.count - 1].append(piece)
                singleHanEnd = nil
            } else {
                pieces.append(piece)
                singleHanEnd = singleHan ? range.upperBound : nil
            }
        }
        return pieces
    }

    private static func keywords(_ text: String) -> [String] {
        let lower = normalized(text).replacingOccurrences(of: #"\blast time\b"#, with: " ", options: .regularExpression)
        return tokenize(lower).filter { !stop.contains($0) && ($0.count > 1 || $0.allSatisfy(\.isNumber)) }
    }

    private static func lookupKeywords(_ text: String) -> [String] {
        let lower = normalized(text)
        var terms = keywords(lower)
        if matches(lower, #"多少钱|多少錢|\bhow much\b"#) {
            terms.removeAll { $0 == "much" }
            terms.append(chinese(lower) ? "价格" : "price")
        }
        if matches(lower, #"什么时候|什麼時候|几点|幾點"#) {
            terms.append("时间")
        }
        return terms
    }

    private static func bounded(_ terms: [String]) -> String {
        var seen: Set<String> = []
        return terms.filter { !$0.isEmpty && $0.count <= 40 && seen.insert($0).inserted }
            .prefix(12).joined(separator: " ")
    }
}

extension NiuMemoClient {
    func recall(_ question: String, in workspace: MemoWorkspace) async throws -> [MemoEntry] {
        let terms = MemoVoiceIntent.query(question)
        guard !terms.isEmpty else { return [] }
        let matches = try await search(terms, in: workspace)
        return MemoVoiceIntent.relevant(matches, to: question)
    }
}
