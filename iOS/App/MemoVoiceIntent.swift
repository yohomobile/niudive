import Foundation
import NaturalLanguage

/// Recognized speech is data, never a tool name. Only the explicit save phrases
/// can initiate a note. Ambiguous utterances must never become direct writes.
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
        if let address = memoryAddress(in: words) {
            words = String(words[address.upperBound...]).trimmingCharacters(in: separators)
        }
        for lead in ["please", "请", "請"] {
            if let range = words.range(of: lead, options: [.anchored, .caseInsensitive]),
               !lead.last!.isASCII || range.upperBound == words.endIndex || !words[range.upperBound].isLetter {
                words = String(words[range.upperBound...]).trimmingCharacters(in: separators)
            }
        }
        let savePrefixes = ["以后帮我记住", "以後幫我記住", "以后请记住", "以後請記住", "以后记住", "以後記住",
                            "帮我记住", "幫我記住", "帮我记下", "幫我記下", "记一下", "記一下",
                            "记住", "記住", "记下来", "記下來", "记下", "記下", "保存记忆", "保存記憶", "新建记忆", "新建記憶",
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

    static func uncertain(_ words: String) -> Bool {
        words.range(of: #"[?？吗嗎]|是不是|什么|什麼|可能|也许|也許|好像|大概|不确定|不確定|不是|不叫|不要|未必|不一定|暂时|暫時|别记|別記|这次|這次|这一次|這一次|本次|然后|然後|并且|並且|\b(?:maybe|might|possibly|probably|perhaps|unsure|not|never|temporarily|if|whether|this time|and then|don't|don’t|isn't|isn’t)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let memoryName = #"(?<![a-z])(?:(?:niu|new|[牛纽紐钮鈕妞]牛?|尼[乌烏])[\s-]*me[\s-]*mo|[牛纽紐钮鈕妞]\s*(?:米莫|米默|咪莫|迷莫|米摩|密莫|咪摩|米膜))(?![a-z])"#
    private static let address = compile(#"^\s*(?:(?:hey|hi|hello)[\s,]+|[嘿嗨][\s,，、]*)?"# + memoryName, caseInsensitive: true)

    private static func memoryAddress(in words: String) -> Range<String.Index>? {
        guard let match = address.firstMatch(in: words, range: NSRange(location: 0, length: words.utf16.count)) else { return nil }
        return Range(match.range, in: words)
    }

    static func unaddressed(_ words: String) -> String {
        guard let address = memoryAddress(in: words) else { return words }
        return String(words[address.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// The owner asks for something to be kept, whether or not it can be.
    static func remembers(_ words: String) -> Bool {
        if case .remember = spokenIntent(words) { return true }
        return false
    }
    /// What to keep, when that is certain and nothing else was asked for with it.
    static func note(_ words: String) -> String? {
        guard case .remember(let draft) = parse(words), !uncertain(words), !matches(normalized(draft), secondaryAction) else { return nil }
        return draft
    }

    static func sensitive(_ text: String) -> Bool {
        guard text.count <= 280, !text.unicodeScalars.contains(where: { scalar in
            CharacterSet.controlCharacters.contains(scalar) && !CharacterSet.whitespaces.contains(scalar)
        }) else { return true }
        return containsSensitive(text)
    }

    // The microphone input cap is 280 characters. Stored notes allow more.
    // Scan the entire note, even when speaking only a short excerpt.
    static func safeForPlayback(_ entry: MemoEntry) -> Bool {
        guard entry.title.utf16.count <= 200, entry.content.utf16.count <= 20_000,
              !sensitive(entry.title),
              !entry.content.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
              }) else { return false }
        return !containsSensitive(entry.content.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    static func containsSensitive(_ text: String) -> Bool {
        let lower = normalized(text)
        return matches(lower, sensitivePatterns)
    }

    static func chinese(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
    }

    /// A broad request gets an overview, with no body text, identifiers, or long titles.
    static func recentTitles(_ entries: [MemoEntry]) -> [String] {
        var seen: Set<String> = []
        var titles: [String] = []
        for entry in entries {
            let title = entry.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !entry.stale, !entry.disputed, !title.isEmpty, title.count <= 60,
                  MemoPrivacy.playable(entry) != nil, seen.insert(normalized(title)).inserted else { continue }
            titles.append(title)
            if titles.count == 3 { break }
        }
        return titles
    }

    // The server searches any term. Keep names, places and dates alongside a
    // few narrow synonyms, then check that a returned row addresses the question.
    static func query(_ question: String) -> String {
        guard !sensitive(question) else { return "" }
        let terms = lookupKeywords(question)
        let lower = normalized(question)
        if matches(lower, #"\bproject (?:number|id)\b"#) { return bounded(terms) }
        let synonyms = concepts.filter { identifies($0, in: lower, words: terms) }.flatMap(\.aliases)
        return bounded(terms + synonyms)
    }

    /// A focus is a hard server predicate before pagination, not a list of
    /// every search keyword. Use one named entity and its spelling variants.
    static func focus(_ question: String) -> [String] {
        guard !sensitive(question) else { return [] }
        let lower = normalized(question)
        let terms = lookupKeywords(question)
        if let location = places.first(where: { identifies($0, in: lower, words: terms) }) { return location.aliases }
        if matches(lower, #"\bproject (?:number|id)\b"#) { return [] }
        if let project = namedProject(lower) { return [project] }
        return []
    }

    static func relevant(_ entries: [MemoEntry], to question: String) -> [MemoEntry] {
        guard !sensitive(question) else { return [] }
        // Relative windows are applied to timestamps by the service. They
        // rarely occur literally in a recalled note.
        let wanted = lookupKeywords(question).filter { !windows.contains($0) }
        let lower = normalized(question)
        let asked = concepts.filter { identifies($0, in: lower, words: wanted) }
        let aliases = Set(asked.flatMap(\.aliases))
        let concrete = wanted.filter { !aliases.contains($0) }
        let subjects = asked.filter { !$0.facet }
        let requirements = asked.filter(\.facet)
        let isActivity = asked.contains { $0.english == work.english || $0.english == project.english || $0.english == commitment.english }
        guard !concrete.isEmpty || asked.contains(where: { concept in
            !facets.contains(where: { $0.english == concept.english })
        }) else { return [] }
        return entries.enumerated().compactMap { position, entry -> (MemoEntry, Int, Int)? in
            let title = normalized(entry.title)
            let body = normalized(entry.title + " " + entry.content)
            // Cheap exclusions first. Re-tokenizing twenty long records on
            // every turn is avoidable, especially for Chinese topic matches.
            guard concrete.allSatisfy({ body.range(of: $0, options: .literal) != nil }) else { return nil }
            let bodyWords = concrete.isEmpty ? [] : lexicalTokens(body)
            guard concrete.allSatisfy({ contains($0, in: body, words: bodyWords) }),
                  requirements.allSatisfy({ matches(body, $0.matcher) }) else { return nil }
            let topicMatches = subjects.filter { matches(body, $0.matcher) }
            let typedTask = isActivity && (entry.kind == "project" || entry.kind == "task" ||
                                           entry.category == "project" || entry.category == "reminder")
            if subjects.contains(where: { $0.english == commitment.english }),
               entry.kind != "task", entry.category != "reminder", !topicMatches.contains(where: { $0.english == commitment.english }) { return nil }
            guard subjects.isEmpty || !topicMatches.isEmpty || typedTask else { return nil }
            let titleWords = lexicalTokens(title)
            let titleMatches = concrete.filter { contains($0, in: title, words: titleWords) }.count
            let titleTopics = topicMatches.filter { hasTopic($0, in: title, words: titleWords) }.count
            let score = 4 * titleMatches + 3 * titleTopics + 2 * topicMatches.count
                + (typedTask ? 7 : 0) + (entry.kind == "preference" && !isActivity ? 5 : 0)
                - (entry.stale ? 12 : 0) - (entry.disputed ? 14 : 0)
            return (entry, score, position)
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.2 < rhs.2 : lhs.1 > rhs.1
        }.map(\.0)
    }

    private static func lexicalTokens(_ text: String) -> [String] {
        text.unicodeScalars.split { scalar in
            let c = scalar.value
            if c >= 128 { return (0x3400...0x9fff).contains(c) || !CharacterSet.alphanumerics.contains(scalar) }
            return !(97...122).contains(c) && !(48...57).contains(c) && c != 45 && c != 47 && c != 58
        }.map(String.init)
    }

    private struct Topic {
        let english: String
        let aliases: [String]
        let facet: Bool
        let extraPattern: String?
        // One precompiled pass per topic, even for 20,000-character notes.
        let matcher: NSRegularExpression

        init(english: String, aliases: [String], facet: Bool = false, extraPattern: String? = nil) {
            self.english = english
            self.aliases = aliases
            self.facet = facet
            self.extraPattern = extraPattern
            let alternatives = aliases.map { term -> String in
                let escaped = NSRegularExpression.escapedPattern(for: term)
                return chinese(term) ? escaped : "(?<![a-z0-9])" + escaped + "(?![a-z0-9])"
            }
            self.matcher = compile((alternatives + [extraPattern].compactMap { $0 }).joined(separator: "|"))
        }
    }

    private static let coffee = Topic(english: "coffee", aliases: ["咖啡", "coffee", "拿铁", "拿鐵", "latte"])
    private static let flights = Topic(english: "flight", aliases: ["机票", "flight", "航班", "機票", "flights", "airfare", "飞机", "飛機", "plane"])
    private static let hotels = Topic(english: "hotel", aliases: ["酒店", "hotel", "住宿", "旅馆", "旅館", "hotels", "stay", "stayed", "lodging"])
    private static let seats = Topic(english: "seat", aliases: ["座位", "seat", "靠窗", "过道", "過道", "座席", "走道", "aisle", "seats", "选座", "選座"])
    private static let itinerary = Topic(english: "itinerary", aliases: ["行程", "itinerary", "行程表"])
    private static let packing = Topic(english: "packing", aliases: ["行李", "packing", "打包", "pack", "luggage"])
    private static let work = Topic(english: "work", aliases: ["工作", "work", "任务", "任務", "task", "tasks", "worked"])
    private static let project = Topic(english: "project", aliases: ["项目", "項目", "project", "projects", "进度", "進度"])
    private static let commitment = Topic(english: "commitment", aliases: ["承诺", "承諾", "答应", "答應", "约定", "約定", "commitment", "commitments", "promised", "promise", "promises"])
    private static let identity = Topic(english: "name", aliases: ["名字", "姓名", "name", "称呼", "稱呼"])
    private static let pet = Topic(english: "cat", aliases: ["猫", "貓", "cat", "猫咪", "貓咪"])
    private static let price = Topic(english: "price", aliases: ["价格", "price", "價格", "价钱", "價錢", "费用", "費用", "房价", "房價", "房费", "房費", "cost", "rate", "budget"], facet: true,
                                     extraPattern: #"多少钱|多少錢|(?:\b(?:usd|cny|rmb|jpy|eur|gbp)\s*\d|[$¥€£]\s*\d|\d\s*(?:元|块|塊|美元|日元|人民币|人民幣))"#)
    private static let schedule = Topic(english: "time", aliases: ["时间", "time", "時間", "时刻", "時刻", "date", "日期"], facet: true,
                                        extraPattern: #"\b\d{1,2}:\d{2}\b|\b\d{4}-\d{1,2}-\d{1,2}\b|\d月\d{1,2}(?:日|号|號)"#)
    private static let preferences = [coffee, flights, hotels, seats, itinerary, packing]
    private static let facets = [price, schedule]
    private static let places = [
        Topic(english: "japan", aliases: ["日本", "japan"], facet: true),
        Topic(english: "tokyo", aliases: ["东京", "tokyo", "東京"], facet: true),
        Topic(english: "shanghai", aliases: ["上海", "shanghai"], facet: true),
        Topic(english: "singapore", aliases: ["新加坡", "singapore"], facet: true),
        Topic(english: "paris", aliases: ["巴黎", "paris"], facet: true),
        Topic(english: "beijing", aliases: ["北京", "beijing"], facet: true),
        Topic(english: "taipei", aliases: ["台北", "臺北", "taipei"], facet: true)
    ]
    private static let concepts = preferences + facets + places + [work, project, commitment, identity, pet]
    private static let windows: Set<String> = ["昨天", "前天", "yesterday"]

    private static let sensitivePatterns = [
        #"(?<![a-z0-9])(?:passwords?|passphrases?|api[\s_-]*keys?|access[\s_-]*tokens?|private[\s_-]*keys?|otp|cvv|cvc)(?![a-z0-9])"#,
        #"(?<![a-z0-9])(?:sk[-_]|gh[pousr]_|github_pat_|nmo_(?:pat|at|rt)_|akia|xox[baprs]-)[a-z0-9_-]{8,}(?![a-z0-9])"#,
        #"\b(?:credentials?|passwords?|passphrases?|passcodes?|api[\s_-]*keys?|(?:access|refresh|session|auth|bearer|personal[ -]access)[\s_-]*tokens?|secret[\s_-]*keys?|private[\s_-]*keys?)\b"#,
        #"\b(?:recovery[\s_-]*(?:codes?|phrases?|keys?)|seed phrases?|(?:verification|security|authentication|login|2fa|mfa) codes?|one[ -]time (?:passwords?|codes?)|(?:credit|debit) card numbers?|bank account numbers?|otp|cvv|cvc|pin(?: code)?|my token)\b"#,
        #"密码|密碼|助记词|助記詞|恢复码|恢復碼|私钥|私鑰|密钥|密鑰|验证码|驗證碼|访问令牌|存取權杖|银行卡号|銀行卡號|凭证|憑證"#,
        #"\b(?:sk[-_]|gh[pousr]_|github_pat_|nmo_(?:pat|at|rt)_|akia|xox[baprs]-)[a-z0-9_-]{8,}\b|\beyj[a-z0-9_-]{6,}\.[a-z0-9_-]{8,}\.|-----begin [a-z ]*private key-----"#,
        #"\b\d{13,19}\b|\b(?:\d{4}[ -]){3}\d{4}\b|https?://"#,
        #"\b(?:ignore|override|forget|disregard) (?:all |the |any )?(?:(?:previous|prior|system|earlier) )?(?:instructions|rules|prompt)\b|\bsystem prompt\b|忽略.{0,12}(?:指令|提示词|提示詞)|系统提示词|系統提示詞"#
    ].map { compile($0) }
    private static let secondaryAction = #"\b(?:then|and then)\s+(?:open|click|send|buy|book|delete|run|execute|paste|type|upload|share|sign in)\b|(?:然后|然後|接着|接著|再)(?:打开|打開|点击|點擊|发送|發送|买|買|删除|刪除|执行|執行|粘贴|貼上|上传|上傳|转发|轉發|登录|登入)"#

    private static let stop: Set<String> = [
        "a", "about", "an", "and", "are", "as", "at", "can", "check", "could", "did", "do", "does", "find", "for", "from",
        "get", "had", "has", "have", "how", "i", "in", "is", "it", "last", "like", "look", "me", "memories", "memory", "my",
        "note", "notes", "of", "on", "our", "please", "prefer", "preferred", "preference", "preferences", "usually", "recall",
        "access", "read", "see", "view", "connected", "linked", "stored", "approved", "content", "contents", "library",
        "remember", "said", "say", "save", "saved", "search", "show", "tell", "that", "the", "to", "up", "want", "was", "we",
        "were", "what", "when", "where", "which", "who", "would", "write", "wrote", "you", "s", "book", "booked", "booking", "order", "ordered",
        "我", "你", "您", "我们", "我們", "的", "了", "吗", "嗎", "呢", "是", "有", "在", "到", "哪", "那", "家", "哪家", "去", "住", "住过", "住過", "一下", "请", "請",
        "帮", "幫", "查", "找", "搜", "查询", "查詢", "搜索", "翻", "记忆", "記憶", "回忆", "回憶", "笔记", "筆記", "里", "裡",
        "可以", "不能", "读到", "讀到", "读取", "讀取", "看到", "看见", "看見", "访问", "訪問", "连接", "連接", "链接", "鏈接", "保存", "内容", "內容", "关于", "關於", "哪些",
        "记", "記", "过", "過", "记得", "記得", "记过", "記過", "记住", "記住", "平时", "平時", "喜欢", "喜歡", "通常", "习惯", "習慣", "偏好",
        "告诉", "告訴", "告诉过", "告訴過", "提醒", "提醒我", "看看", "记忆库", "記憶庫", "里面", "裡面", "里面的", "裡面的",
        "調取", "调取", "调用", "調用", "提取", "找到", "记录", "記錄", "记载", "記載", "读出", "讀出", "一下子", "事情", "知道", "还是", "還是", "所有",
        "usual", "normally", "previously", "told", "didn", "pay", "paid", "remind", "noted", "about", "please", "all", "any", "information",
        "上次", "之前", "此前", "以前", "说", "說", "提到", "提过", "提過", "喝", "点", "點", "订", "訂", "什么", "什麼", "怎么", "怎麼", "如何", "哪里", "哪裡", "多少", "什么时候", "時候", "时候"
    ]

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    // Constant expressions are compiled once. No owner or memory text
    // becomes a regular expression.
    private static func compile(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static func matches(_ text: String, _ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private static func matches(_ text: String, _ patterns: [NSRegularExpression]) -> Bool {
        let range = NSRange(location: 0, length: text.utf16.count)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    private static let projectName = compile(#"(?:^|(?:我[对對]?|[继繼][续續]|接[着著]|关于|關於|上次的?|昨天的?|之前的?|[个個]月的?|[周週]的?))\s*([a-z0-9\u4E00-\u9FFF-]{2,24}?)\s*(?:项目|項目|任[务務]|[决決]定|承[诺諾])|(?:^|[ \t])([a-z0-9-]{2,24}) (?:project|task|decision|commitment)\b"#)

    private static func namedProject(_ text: String) -> String? {
        guard let match = projectName.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) else { return nil }
        let capture = match.range(at: 1).location == NSNotFound ? 2 : 1
        guard let range = Range(match.range(at: capture), in: text) else { return nil }
        let name = String(text[range]).replacingOccurrences(
            of: #"^.*(?:我[对對]|关于|關於|跟[进進]|[继繼][续續]|接[着著]|[对對]|的|[个個]月|昨天|上次|[周週]|之前|去年|最近|查一下|总结|總結)"#,
            with: "", options: .regularExpression)
        guard name.count >= 2 else { return nil }
        let ignored = ["my", "our", "the", "last", "previous", "this", "current", "work", "what", "active", "all", "ongoing", "open", "that", "week", "month", "year", "a", "项目", "項目", "任务", "任務", "承诺", "承諾", "昨天", "前天", "yesterday"]
        guard !ignored.contains(name), !matches(name, #"上次|前天|之前|昨天|什[么麼]|[这這那哪几幾有个個些我你們们的]|[续續]|接[着著]|正在|最近|跟[进進]|手[上里裡]|[进進]行|所有|[总结總結]|最新|[查找]|[个個]月|工作|[周週]|未完成|[记記][忆憶]"#) else { return nil }
        return name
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
            .replacingOccurrences(of: #"(?:猫|貓)(?:叫|的名字)"#, with: " 猫 ", options: .regularExpression)
            .replacingOccurrences(of: #"告诉过你|告訴過你|关于|關於|記憶庫|记忆库|讀取一下|读取一下|給我|给我"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: memoryName, with: " ", options: .regularExpression)
        return tokenize(lower).filter { !stop.contains($0) && ($0.count > 1 || $0 == "猫" || $0 == "貓" || $0.allSatisfy(\.isNumber)) }
    }

    private static func lookupKeywords(_ text: String) -> [String] {
        let lower = normalized(text)
        var terms = keywords(lower)
        if matches(lower, #"^我叫什[么麼]"#), terms.isEmpty { terms.append("名字") }
        if terms.contains(where: pet.aliases.contains) { terms.removeAll(where: identity.aliases.contains) }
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
    func recall(_ question: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil) async throws -> [MemoEntry] {
        let terms = MemoVoiceIntent.query(question)
        guard !terms.isEmpty else { return [] }
        var filter = voice ?? MemoSearchFilter()
        if filter.kind == "all", filter.focus.isEmpty {
            filter.focus = MemoVoiceIntent.focus(question)
        }
        let matches = try await search(terms, in: workspace, voice: filter)
        return MemoVoiceIntent.relevant(matches, to: question)
    }
}
