import Foundation
import NaturalLanguage

enum MemoTurn: Equatable {
    case status
    case recent
    case lookup(String)
    case preference(String)
    case remember(String)
}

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
    private static let brand = compile(memoryName)

    private static func memoryAddress(in words: String) -> Range<String.Index>? {
        guard let match = address.firstMatch(in: words, range: NSRange(location: 0, length: words.utf16.count)) else { return nil }
        return Range(match.range, in: words)
    }

    static func unaddressed(_ words: String) -> String {
        guard let address = memoryAddress(in: words) else { return words }
        return String(words[address.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static func addressed(_ words: String) -> Bool {
        memoryAddress(in: words) != nil
    }

    static func isMemoryRequest(_ text: String) -> Bool {
        if addressed(text) { return true }
        guard let intent = spokenIntent(text) else { return false }
        if case .remember = intent { return true }
        guard case .search(let words) = intent else { return false }
        let lower = normalized(words)
        let firstClause = lower.range(of: secondaryAction, options: .regularExpression)
            .map { String(lower[..<$0.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
            ?? lower
        if overview(firstClause) != nil || scopedLookup(lower) || activity(lower) != nil || isResume(lower) { return true }
        if explicitRecall(lower) { return true }
        return sensitive(words) && matches(lower, #"^(?:(?:what|where|show|tell|find|get|retrieve|recall|do you remember)\b.*\b(?:my|our|saved)\b|(?:帮我|幫我)?(?:查|找|取回|读取|讀取|给我|給我|告诉我|告訴我|显示|顯示)|.*(?:是什么|是什麼|是多少|在哪|多少|吗|嗎))"#)
    }

    /// Route a finished turn from a regular conversation. Preference queries use
    /// only topic words. The caller keeps the owner's action request separately.
    static func route(_ words: String, following: String? = nil) -> MemoTurn? {
        guard let intent = parse(words) else {
            if !sensitive(words), addressed(words) { return .status }
            return nil
        }
        if case .remember(let draft) = intent {
            guard !uncertain(words), !matches(normalized(draft), secondaryAction) else { return nil }
            return .remember(draft)
        }
        guard case .search(let question) = intent else { return nil }
        let lower = normalized(question)
        guard !matches(lower, secondaryAction) else { return nil }
        // The wake phrase is also the subject in “NiuMemo 里有什么？”. Try
        // both forms, retaining its role as a noun before extracting keywords.
        let invoked = addressed(words)
        if let overview = overview(lower) { return overview }
        if invoked, let overview = overview("niumemo " + lower) ?? overview(lower + " niumemo") { return overview }
        if let facet = followUp(lower), let following, !sensitive(following) {
            let context = keywords(following).filter { term in !facets.flatMap(\.aliases).contains(term) }
            guard !context.isEmpty else { return nil }
            return .lookup(bounded(Array(context.prefix(11)) + [facet]))
        }
        if let ongoing = activity(lower) { return .lookup(ongoing) }
        if isResume(lower) {
            let window = ["前天", "昨天", "yesterday"].first(where: lower.contains)
            let isProject = hasTopic(project, in: lower, words: lexicalTokens(lower))
            let object = isProject ? (chinese(lower) ? "项目" : "project") :
                (lower.contains("趟") ? "行程" : (chinese(lower) ? "工作" : "work"))
            let terms = [window, namedProject(lower), object].compactMap { $0 }
            return .preference(bounded(terms))
        }
        if invoked || explicitRecall(lower) || scopedLookup(lower) {
            let focus = bounded(lookupKeywords(question))
            return focus.isEmpty ? nil : .lookup(focus)
        }
        // Avoid running a natural language tokenizer on every regular turn.
        guard matches(lower, bookingAction) || matches(lower, usualAction) else { return nil }
        let words = keywords(lower)
        if matches(lower, bookingAction), (hasTopic(flights, in: lower, words: words) || hasTopic(seats, in: lower, words: words)) {
            return .preference(chinese(lower) ? "机票 座位" : "flight seat")
        }
        if matches(lower, bookingAction), hasTopic(hotels, in: lower, words: words) {
            let place = focus(question).first { chinese($0) == chinese(lower) }
            return .preference(bounded([chinese(lower) ? "酒店" : "hotel", place].compactMap { $0 }))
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

    static func reply(_ found: [MemoEntry], question: String, focus: String? = nil) -> String {
        let zh = chinese(question)
        guard let item = found.lazy.compactMap(MemoPrivacy.playable).first else {
            return zh ? "没查到匹配的已批准记忆。" : "No approved memory matched your search."
        }
        var sentences: [String] = []
        if item.stale { sentences.append(zh ? "这条记忆可能已经过时。" : "This memory may be out of date.") }
        if item.disputed { sentences.append(zh ? "这条记忆存在争议。" : "This memory is disputed.") }
        if item.state == "unknown" {
            sentences.append(zh ? "上次操作结果未知，请先核实，别重复提交。" :
                "The last outcome is unknown. Check the result before trying again.")
        }
        // Keep paired translations in the sample workspace readable in either language.
        let content = item.content.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let parts = content.components(separatedBy: ". 示例")
        if item.title.hasPrefix("Demo "), parts.count == 2, content.count <= 230 {
            sentences.append(zh ? "示例" + parts[1] : parts[0] + ".")
        } else {
            let body = content.isEmpty ? item.title : content
            let excerpt = focusedExcerpt(body, for: focus ?? question)
            sentences.append(excerpt)
        }
        return sentences.joined(separator: " ")
    }

    private static func focusedExcerpt(_ body: String, for question: String) -> String {
        guard body.count > 230 else { return body }
        let terms = lookupKeywords(question)
        let lowerQuestion = normalized(question)
        let details = facets.filter { identifies($0, in: lowerQuestion, words: terms) }
        let location = places.first { identifies($0, in: lowerQuestion, words: terms) }
        // Keep decimal amounts intact.
        let lines = body.replacingOccurrences(of: ". ", with: "。").split(whereSeparator: { "。！？!?".contains($0) })
        var best: (score: Int, line: Substring)?
        for line in lines {
            let lower = normalized(String(line))
            let atPlace = location.map { matches(lower, $0.matcher) } ?? false
            if location != nil && !atPlace && places.contains(where: { matches(lower, $0.matcher) }) { continue }
            let score = terms.filter { lower.range(of: $0, options: .literal) != nil }.count + (atPlace ? 1 : 0) +
                details.filter { matches(lower, $0.matcher) }.count * 2
            if score > (best?.score ?? 0) { best = (score, line) }
        }
        if let line = best?.line, line.count <= 230 { return String(line) }
        return String(body.prefix(230)) + "…"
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

    private static let recallPatterns = [
        #"^(?:我(?:的)?(?:名字|姓名|生日).*(?:什[么麼]|哪|多少|[吗嗎]|[几幾])|我叫什[么麼](?:名字)?|我(?:平[时時]|最)?喜[欢歡].*(?:什[么麼]|哪|怎[么麼]|[还還]是)|我(?:的)?(?:咖啡|航班|座位|酒店|机票|機票|口味).*偏好.*什[么麼])"#,
        #"^(?:你|您)?(?:还|還)?(?:记不记得|記不記得|记得|記得|记住了|記住了|知道)(?:我|我们|我們|上次|之前)"#,
        #"^(?:(?:帮我|幫我|麻烦|麻煩|给我|給我)?(?:回顾|回顧|回想|查下|查查|查找|看看|调取|調取|找找|读取|讀取|读出|讀出|说说|說說|念出|念念|总结|總結)).*(?:记忆|記憶|筆記|笔记)"#,
        #"^(?:(?:我|我們|我们)(?:以前|之前|上次|曾经|曾經)?(?:告诉|告訴|跟|对|對)?(?:过|過)?你)?.*(?:告诉过你|告訴過你|跟你说过|跟你說過).*(?:什么|什麼|哪|怎么|怎麼|吗|嗎|多少)"#,
        #"^(?:我|我们|我們)(?:的|平时|平時|通常|习惯|習慣|最|喜欢|喜歡).*(?:猫|貓|咖啡|座位|偏好|习惯|習慣|行程|航班|机票|機票|酒店|拿铁|拿鐵).*(?:什么|什麼|怎[么麼]|哪|多少|几点|幾點|吗|嗎|呢)"#,
        #"^(?:上次|之前|那次|我上次|我们上次|我們上次).*(?:多少|什[么麼]|[几幾]点|哪|怎[么麼]|吗|嗎|呢)"#,
        #"^(?:what(?:'s| is)|where(?:'s| is)|how (?:do|did)) (?:my (?:name|usual|favorite|preferred|cat|coffee|seat|flight|hotel)|i (?:usually|normally))\b"#,

        #"^(?:(?:can|could|would) you )?(?:look up|search|check|find|read|show|see|access)\b.*\b(?:memor(?:y|ies)|what i (?:said|saved|noted|wrote)|my notes)\b"#,
        #"^recall\b|\b(?:do you remember|in my memor(?:y|ies)|from my (?:memor(?:y|ies)|notes))\b"#,
        #"^(?:what|which|where|when|how|who)\b.*\b(?:remember|memory|memories|last time|last trip|my usual|my preferences?|did (?:i|we) (?:say|save|note|write|book|stay|order|choose|do)|was my)\b"#,
        #"^what(?:'s| is) (?:on )?my (?:project number|usual order|coffee order|hotel|itinerary|packing list|flight number|seat preference)\b"#,
        #"^(?:帮我|幫我|你(?:能|可以))?(?:查一下|查询|查詢|搜一下|搜索|查|找|翻|读一下|讀一下|读取|讀取|看到|访问|訪問|存取).*(?:记忆|記憶|笔记|筆記)"#,
        #"^(?:(?:我|我们|我們)的?)?(?:(?:周|週|星期)[一二三四五六日天]的?)?(?:行程|打包清单|打包清單|座位偏好)(?:是什么|是什麼|有哪些|有什么|有什麼|怎么安排|怎麼安排)"#,
        #"^(?:我|我们|我們)的(?:常喝的|常点的|常點的)?(?:咖啡|拿铁|拿鐵)(?:怎么|怎麼|如何)(?:点|點|喝|订|訂)"#,
        #"^(?:回忆|回憶|还记得|還記得|你记得|你記得)"#,
        #"(?:(?:我|我们|我們).*(?:上次|之前|以前|昨天|平时|平時|记过|記過|记录过|記錄過)|^(?:上次|之前|昨天)).*(?:什么|什麼|哪里|哪裡|在哪|哪家|哪个|哪個|多少|几点|幾點|吗|嗎|呢)"#
    ].map { compile($0) }
    private static let statusPatterns = [
        // Connection questions are answered by the app after checking the
        // current grant. Do not search for the tool name or list titles.
        #"^(?:你|[这這]次[会會][话話]|本次通[话話])?(?:有|有[没沒]有|能用)niumemomcp(?:工具)?[吗嗎]?$"#,
        #"^(?:do you have|can you use) (?:the )?niumemo mcp(?: tool)?$"#,
        #"^(?:现在|現在|目前)?[你您]?(?:现在|現在|目前|真的)?(?:能不能|可不可以|能否|是否|已经|已經|可以|有[没沒]有|能|能[够夠])?(?:正常|成功|直接)?(?:访问|訪問|看|[读讀]取?|查|[连連]上|[连連]接|[调調]取|[调調]用|用)(?:得到|到|[见見]|了|上|成功)?我?[们們]?的?(?:已[经經]?)?(?:关联|關聯|保存|[连連链鏈]接|[连連]上|接入)?[好了]?的?(?:niumemo)?(?:[里裡]面?|中|[内內])?的?(?:任何|所有|全部)?(?:记忆|記憶|niumemo)[库庫]?(?:的?[内內]容|数据|資料)?了?(?:[吗嗎么麼呢]|[没沒]有)$"#,
        #"^(?:我的)?(?:niumemo|记忆库|記憶庫)(?:现在|現在|目前)?(?:已|已经|已經|有沒有|有没有|是否)?(?:连上|連上|连接|連接|接入|关联|關聯|可用|开通|開通)(?:上|好|成功|正常)?(?:了)?(?:吗|嗎|么|麼|呢|没有|沒有)?$"#,
        #"^(?:check |test )?(?:my )?niumemo (?:status|connection|access)$"#,
        #"^niumemo(?:你)?(?:能不能|能|可以|是否可以|是否能)?(?:读|讀|读取|讀取|看|访问|訪問|连|連)(?:到|得到|上|见|見|了)?(?:吗|嗎|么|麼|呢|没有|沒有)$"#,

        #"^(?:你|您)?(?:现在|現在|目前)?(?:有(?:没有|沒有)?权限|有(?:没有|沒有)?權限|能不能|可以|能|有没有|有沒有|是否|已经|已經)(?:查到|查看|读取到|讀取到|读到|讀到|访问|訪問|连接|連接|连上|連上|接入)(?:了|到)?(?:我的?)?(?:连接的|連接的|已连接的|已連接的)?(?:记忆|記憶|niumemo)(?:库|庫)?(?:的?内容|的?內容)?(?:了|成功)?(?:吗|嗎|么|麼|呢)?$"#,
        #"^(?:can|could|may|do) (?:you|i) (?:currently |now )?(?:have access to|read|see|view|access|use) (?:any of |the |my |our )?(?:saved |linked |connected |stored |approved )?(?:memor(?:y|ies)(?: library)?|memo library|niumemo)(?: (?:right )?now| yet| here)?$"#,
        #"^(?:is|are) (?:the |my |our )?(?:saved |linked |connected )?(?:memor(?:y|ies)(?: library)?|memo library|niumemo) (?:currently )?(?:connected|linked|available|accessible)(?: (?:right )?now| yet| here)?$"#,
        #"^(?:你|您)?(?:现在|現在)?(?:能不能|可不可以|能够|能夠|能|可以|是否能)(?:读得到|讀得到|读到|讀到|读得出|讀得出|读|讀|读取|讀取|看得到|看得见|看得見|看到|看见|看見|看|访问|訪問|存取|读得了|讀得了)(?:我|我們|我们)?(?:的)?(?:已经|已經|已)?(?:连接|連接|链接|鏈接|联接|聯接|连结|連結|连着|連著|接入|关联|關聯|保存|存下|存的)?(?:的)?(?:记忆|記憶)(?:库|庫|内容|內容)?(?:吗|嗎|么|麼|呢)?$"#,
        #"^(?:你|您)?(?:现在|現在)?(?:能不能|可不可以|能够|能夠|能|可以|是否能)(?:读到|讀到|读取|讀取|看得到|看得见|看得見|看到|看见|看見|看|访问|訪問|存取)(?:我|我們|我们)?(?:的)?\s*niumemo\s*(?:吗|嗎|么|麼|呢)?$"#,
        #"^(?:你|您)?(?:现在|現在)?(?:读得到|讀得到|读到|讀到|看得到|看得见|看得見|看到|访问|訪問|存取)(?:我(?:的)?)?(?:(?:连接|連接|链接|鏈接|连着|連著|保存)的?)?(?:记忆(?:库)?|記憶(?:庫)?|\s*niumemo\s*)(?:吗|嗎|么|麼)$"#,
        #"^(?:我|我们|我們)?(?:的)?(?:记忆(?:库)?|記憶(?:庫)?|niumemo)(?:现在|現在)?(?:有没有(?:连接|链接|连上|接入|关联)|有沒有(?:連接|鏈接|連上|接入|關聯)|(?:是否|已经|已經)?(?:连接|連接|链接|鏈接|连上|連上|接入|关联|關聯)(?:了)?(?:吗|嗎|么|麼|呢))$"#
    ].map { compile($0) }
    private static let recentPatterns = [
        #"^(?:(?:can|could|would) you )?(?:read|show|tell)(?: me)? (?:the )?(?:(?:last |latest |recent )?memor(?:y|ies) (?:i (?:have|saved) )?|what i (?:have |)saved )(?:in|from) (?:my )?niumemo$"#,
        #"^(?:(?:can|could|would) you )?(?:read|show|list)(?: me)? (?:the |my )?(?:last |latest |recent )memor(?:y|ies)(?: i saved)?$"#,

        #"^(?:你|您)(?:还|還|都|现在|現在|目前)?(?:记得|記得|记住了|記住了|知道|了解)(?:关于|關於)?我(?:的)?(?:哪些|什么|什麼|多少)(?:事情|事|信息|资讯|資訊|记忆|記憶)?(?:呢|吗|嗎)?$"#,
        #"^(?:show(?: me)?|list|read)(?: the)? memor(?:y|ies) i (?:have|saved) in (?:my )?niumemo$"#,
        #"^(?:what(?:'s| is) in|what (?:do i have|did i save|have i saved) in|list|show(?: me)?|read(?: me| out)?|tell me) (?:my |the )?(?:saved |recent )?niumemo(?: (?:memories|notes|contents|records))?$"#,

        #"^(?:(?:请|請|你|您|帮我|幫我|麻烦你|麻煩你)\s*)*(?:读|讀|读取|讀取|查看|列出|说说|說說|念|查)(?:一下|一遍|一下子)?(?:我(?:的)?)?(?:连接的|連接的|保存的|最近的)?(?:记忆|記憶|niumemo)(?:库|庫)?(?:的?内容|的?內容|列表)?(?:吧|好吗|好嗎)?$"#,
        #"^(?:我(?:的)?)?(?:连接的|連接的)?(?:记忆|記憶|niumemo)(?:库|庫)?(?:里|裡|里面|裡面|中)?(?:保存了|存了|记录了|記錄了|有)(?:什么|什麼|哪些)(?:记忆|記憶|内容|內容|记录|記錄)?(?:吗|嗎|呢)?$"#,
        #"^what (?:do you remember(?: about me)?|(?:memories )?(?:did i save|have i saved)|(?:saved )?memories (?:do i have|are saved))$"#,
        #"^what(?:'s| is) in (?:the |my |our )(?:recent |saved |linked |connected )?memor(?:y|ies)$|^tell me (?:everything |all )you remember about me$"#,
        #"^(?:(?:can|could|would) you )?(?:read(?: out)?|list|show(?: me)?|tell me|preview|browse) (?:some of |a few of |all of |all )?(?:the |my |our )?(?:recent |saved |linked |connected |approved )?(?:memor(?:y|ies)(?: contents?)?|what i (?:saved|remembered)|what you remember about me)(?: aloud)?$"#,
        #"^(?:帮我|幫我|你能|你可以)?(?:读一下|讀一下|读一读|讀一讀|念一下|念一念|查一下|看一下|看看|列出|列一下|浏览|瀏覽|告诉我|告訴我|读|讀|查|看)(?:我|我们|我們)?(?:的)?(?:连接|連接|链接|鏈接|联接|聯接|连着|連著|接入|保存|最近)?(?:的)?(?:记忆|記憶)(?:内容|內容|列表|有哪些|里有什么|裡有什麼)?(?:吗|嗎|呢)?$"#,
        #"^(?:查一下|看一下|看看|告诉我|告訴我|列出|列一下)?(?:我|我们|我們)(?:目前|现在|現在|之前)?(?:(?:有|保存了|存了|记了|記了|记下了|記下了|保存过|保存過)(?:哪些|什么|什麼|些|几条|幾條)(?:条|條)?(?:记忆|記憶)(?:吗|嗎|呢)?|(?:保存|记|記)了些什么)$"#
    ].map { compile($0) }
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
    private static let resume = compile(#"^(?:(?:帮我|幫我)?(?:继续|繼續|接着|接著|接续|接續|恢复|恢復)(?:(?:上次|昨天|前天|之前|上[个個]月|上[周週]|未完成|上回|那[个個]|我).*(?:那趟|那件事|工作|任务|任務|项目|項目|行程|做)|.+(?:项目|項目|任务|任務))|(?:resume|continue|pick up)\b.*\b(?:work|tasks?|projects?|yesterday|where we left off)\b)"#)
    private static let bookingAction = #"^(?:(?:帮我|幫我|替我|给我|給我)?(?:(?:像|跟|和|按)(?:上次|之前)(?:一样|一樣)?)?(?:预订|預訂|订|訂|买|買|找|挑|选|選|看下|看一下|看看).*(?:机票|機票|航班|酒店|旅馆|旅館|住宿|座位)|(?:帮我|幫我)?(?:选座|選座)|(?:book|reserve|choose|pick|find (?:me|us)|get (?:me|us))\b.*\b(?:flights?|airfare|hotels?|room|seats?))"#
    private static let usualAction = #"(?:像|跟|和|按)(?:上次|之前)(?:一样|一樣)|\b(?:same as last time|like last time|as before)\b|按(?:照)?(?:我|我们|我們).*(?:平时|平時|习惯|習慣|偏好|通常)|(?:像|跟)(?:我|我们|我們).*(?:平时|平時|一样|一樣)|\b(?:my usual|our usual|according to my preferences|the way i (?:usually|normally)|as i (?:usually|normally) do)\b"#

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

    private static func explicitRecall(_ text: String) -> Bool {
        matches(text, recallPatterns)
    }

    static func isResume(_ text: String) -> Bool {
        matches(text.lowercased(), resume)
    }

    private static let scopedRequest = compile(#"查|看|搜|找|列[一下出]|调取|調取|读取|讀取|读|讀|记忆|記憶|存|[什甚][么麼]|哪|告诉|告訴|访问|訪問|\b(?:show|search|look up|read|recall|find|saved|remember|have|know|access|connected)\b"#)
    private static func scopedLookup(_ text: String) -> Bool {
        matches(text, brand) && matches(text, scopedRequest)
    }

    private static let activityCue = compile(#"项目|項目|承诺|承諾|答[应應]|待[办辦]|[约約]定|忙什|任[务務]|\b(?:projects?|tasks?|commitments?|promises?|promised|working on)\b"#)
    private static let personalActivity = compile(#"我|[记記][忆憶]|上[周週]|本[周週]|[这這][周週]|上[个個]月|去年|今年|昨天|前天|[过過]去一年|\b(?:i|we|my|our|mine|saved|yesterday|last week|this week)\b"#)
    private static let activityQuestion = compile(#"哪些|多少|[什甚][么麼]|到哪|[怎如][么麼何]|[进進]度|[总總][结結]|回[顾顧]|提醒我|列出|[还還][有没沒]|[吗嗎呢]$|\b(?:what|which|remind|summari[zs]e|list|show)\b"#)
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

    private static func activity(_ text: String) -> String? {
        guard matches(text, activityCue), matches(text, activityQuestion), !isResume(text),
              !matches(text, #"^(?:(?:帮我|幫我)?(?:打开|打開|编辑|編輯|发送|發送|新建|建立|复制|複製)|(?:open|create|edit|send|copy)\b)"#),
              !matches(text, #"\bproject (?:number|id)\b|项目编号|項目編號"#) else { return nil }
        // General questions such as “What is a project?” and questions
        // about the screen or assistant must not read the owner's records.
        let name = namedProject(text)
        guard name != nil || matches(text, personalActivity),
              !matches(text, #"^(?:你|您)(?:最近|[这這][周週]|昨天)?在忙|什[么麼]是(?:项目|項目|任[务務]|承[诺諾])|(?:项目|項目|任[务務]|承[诺諾])是什[么麼]意思|\bwhat is (?:a|an) (?:project|task|commitment)\b"#) else { return nil }
        let zh = chinese(text)
        let words = lexicalTokens(text)
        var terms = [String]()
        if let name { terms.append(name) }
        if hasTopic(project, in: text, words: words) { terms.append(zh ? "项目" : "project") }
        if hasTopic(commitment, in: text, words: words) {
            terms.append(zh ? "承诺" : "commitment")
        } else if terms.isEmpty {
            terms.append(zh ? "工作" : "work")
        }
        return bounded(terms)
    }

    private static let overviewVerb = compile(#"念|查|读|讀|列出|看|[调調]取|告[诉訴]|[什甚][么麼]|哪些|[几幾]条"#)
    private static let overviewNoun = compile(#"[记記][忆憶]|niumemo"#)
    // Token removal avoids ambiguous nested repetitions on long ASR strings.
    private static let overviewWords = compile(#"niumemo|[记記][忆憶][库庫]?|[长長]期|[内內]容|[连連][接结結]|[链鏈]接|已[经經]|关联|[记記][录錄]|保存|最近|目前|最新|所有|全部|[这這]些|[哪几幾]些|一些|什[么麼]|多少|[调調]取|[调調]用|[读讀]取|[读讀]出|[查詢询]看|列出|展示|介绍|告[诉訴]|念[给給]|出[来來]|[里裡]面|[帮幫]忙|一下|可以|不能|一遍|[几幾]条|[这這]些|信息|数据|資料|[能请請否您你我給给帮幫都在已查找看念读讀的有里裡中些条條几幾存了吗嗎么麼呢吧听聽]"#)
    private static let memoryCue = compile(#"记忆|記憶|保存|我[存记記]|[记記][住得]|了解我|知道我|memor|remember|sav(?:e|ed)"#)
    private static func overview(_ text: String) -> MemoTurn? {
        guard matches(text, memoryCue) || matches(text, brand) else { return nil }
        var words = brand.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: "niumemo")
        if chinese(words) {
            words = words.filter { !$0.isWhitespace && !"，、,".contains($0) }
        }
        // Broad phrases are limited to access/read vocabulary. Never turn
        // a named query with a failed match into a listing of private notes.
        if chinese(words) {
            words = words.replacingOccurrences(of: #"(?:(?:[长長]期|[长長][远遠])(?=[记記][忆憶])|[终終]究|到底|所有(?=内容|內容)|[详詳細细]{2}(?=介[绍紹]))"#, with: "", options: .regularExpression)
        }
        if matches(words, statusPatterns) { return .status }
        if matches(words, recentPatterns) { return .recent }
        if matches(words, overviewVerb), matches(words, overviewNoun),
           overviewWords.stringByReplacingMatches(in: words, range: NSRange(location: 0, length: words.utf16.count), withTemplate: "").isEmpty {
            return .recent
        }
        return nil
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
