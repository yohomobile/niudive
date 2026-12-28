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

    private static let memoryName = #"(?:niu[\s-]*me[\s-]*mo|(?:[牛纽紐]牛?|尼[乌烏])\s*memo|[牛纽紐](?:米莫|米默|咪莫|迷莫|米摩|密莫))"#

    private static func memoryAddress(in words: String) -> Range<String.Index>? {
        words.range(of: #"^\s*(?:(?:hey|hi|hello)[\s,]+|[嘿嗨][\s,，、]*)?"# + memoryName + #"(?![a-z])"#,
                    options: [.regularExpression, .caseInsensitive])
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
        if overview(firstClause) != nil { return true }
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
        if let overview = overview(lower) { return overview }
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

    /// A broad request gets an overview, with no body text, identifiers, or long titles.
    static func recentTitles(_ entries: [MemoEntry]) -> [String] {
        var seen: Set<String> = []
        var titles: [String] = []
        for entry in entries {
            let title = entry.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !entry.stale, !entry.disputed, !title.isEmpty, title.count <= 60,
                  !sensitive(entry.title), !sensitive(entry.content), seen.insert(normalized(title)).inserted else { continue }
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
        #"^(?:(?:can|could|would) you )?(?:look up|search|check|find|read|show|see|access)\b.*\b(?:memor(?:y|ies)|what i (?:said|saved|noted|wrote)|my notes)\b"#,
        #"^recall\b|\b(?:do you remember|in my memor(?:y|ies)|from my (?:memor(?:y|ies)|notes))\b"#,
        #"^(?:what|which|where|when|how|who)\b.*\b(?:remember|memory|memories|last time|last trip|my usual|my preferences?|did (?:i|we) (?:say|save|note|write|book|stay|order|choose|do)|was my)\b"#,
        #"^what(?:'s| is) (?:on )?my (?:project number|usual order|coffee order|hotel|itinerary|packing list|flight number|seat preference)\b"#,
        #"^(?:帮我|幫我|你(?:能|可以))?(?:查一下|查询|查詢|搜一下|搜索|查|找|翻|读一下|讀一下|读取|讀取|看到|访问|訪問|存取).*(?:记忆|記憶|笔记|筆記)"#,
        #"^(?:(?:我|我们|我們)的?)?(?:(?:周|週|星期)[一二三四五六日天]的?)?(?:行程|打包清单|打包清單|座位偏好)(?:是什么|是什麼|有哪些|有什么|有什麼|怎么安排|怎麼安排)"#,
        #"^(?:我|我们|我們)的(?:常喝的|常点的|常點的)?(?:咖啡|拿铁|拿鐵)(?:怎么|怎麼|如何)(?:点|點|喝|订|訂)"#,
        #"^(?:回忆|回憶|还记得|還記得|你记得|你記得)"#,
        #"(?:(?:我|我们|我們).*(?:上次|之前|以前|昨天|平时|平時|记过|記過|记录过|記錄過)|^(?:上次|之前|昨天)).*(?:什么|什麼|哪里|哪裡|在哪|哪家|哪个|哪個|多少|几点|幾點|吗|嗎|呢)"#
    ]
    private static let statusPatterns = [
        #"^(?:你|您)?(?:现在|現在|目前)?(?:有(?:没有|沒有)?权限|有(?:没有|沒有)?權限|能不能|可以|能|有没有|有沒有|是否|已经|已經)(?:查到|查看|读取到|讀取到|读到|讀到|访问|訪問|连接|連接|连上|連上|接入)(?:了|到)?(?:我的?)?(?:连接的|連接的|已连接的|已連接的)?(?:记忆|記憶|niumemo)(?:库|庫)?(?:的?内容|的?內容)?(?:了|成功)?(?:吗|嗎|么|麼|呢)?$"#,
        #"^(?:can|could|may|do) (?:you|i) (?:currently |now )?(?:have access to|read|see|view|access|use) (?:any of |the |my |our )?(?:saved |linked |connected |stored |approved )?(?:memor(?:y|ies)(?: library)?|memo library|niumemo)(?: (?:right )?now| yet| here)?$"#,
        #"^(?:is|are) (?:the |my |our )?(?:saved |linked |connected )?(?:memor(?:y|ies)(?: library)?|memo library|niumemo) (?:currently )?(?:connected|linked|available|accessible)(?: (?:right )?now| yet| here)?$"#,
        #"^(?:你|您)?(?:现在|現在)?(?:能不能|可不可以|能够|能夠|能|可以|是否能)(?:读得到|讀得到|读到|讀到|读得出|讀得出|读|讀|读取|讀取|看得到|看得见|看得見|看到|看见|看見|看|访问|訪問|存取|读得了|讀得了)(?:我|我們|我们)?(?:的)?(?:已经|已經|已)?(?:连接|連接|链接|鏈接|联接|聯接|连结|連結|连着|連著|接入|关联|關聯|保存|存下|存的)?(?:的)?(?:记忆|記憶)(?:库|庫|内容|內容)?(?:吗|嗎|么|麼|呢)?$"#,
        #"^(?:你|您)?(?:现在|現在)?(?:能不能|可不可以|能够|能夠|能|可以|是否能)(?:读到|讀到|读取|讀取|看得到|看得见|看得見|看到|看见|看見|看|访问|訪問|存取)(?:我|我們|我们)?(?:的)?\s*niumemo\s*(?:吗|嗎|么|麼|呢)?$"#,
        #"^(?:你|您)?(?:现在|現在)?(?:读得到|讀得到|读到|讀到|看得到|看得见|看得見|看到|访问|訪問|存取)(?:我(?:的)?)?(?:(?:连接|連接|链接|鏈接|连着|連著|保存)的?)?(?:记忆(?:库)?|記憶(?:庫)?|\s*niumemo\s*)(?:吗|嗎|么|麼)$"#,
        #"^(?:我|我们|我們)?(?:的)?(?:记忆(?:库)?|記憶(?:庫)?|niumemo)(?:现在|現在)?(?:有没有(?:连接|链接|连上|接入|关联)|有沒有(?:連接|鏈接|連上|接入|關聯)|(?:是否|已经|已經)?(?:连接|連接|链接|鏈接|连上|連上|接入|关联|關聯)(?:了)?(?:吗|嗎|么|麼|呢))$"#
    ]
    private static let recentPatterns = [
        #"^(?:(?:请|請|你|您|帮我|幫我|麻烦你|麻煩你)\s*)*(?:读|讀|读取|讀取|查看|列出|说说|說說|念|查)(?:一下|一遍|一下子)?(?:我(?:的)?)?(?:连接的|連接的|保存的|最近的)?(?:记忆|記憶|niumemo)(?:库|庫)?(?:的?内容|的?內容|列表)?(?:吧|好吗|好嗎)?$"#,
        #"^(?:我(?:的)?)?(?:连接的|連接的)?(?:记忆|記憶|niumemo)(?:库|庫)?(?:里|裡|里面|裡面|中)?(?:保存了|存了|记录了|記錄了|有)(?:什么|什麼|哪些)(?:记忆|記憶|内容|內容|记录|記錄)?(?:吗|嗎|呢)?$"#,
        #"^what (?:do you remember(?: about me)?|(?:memories )?(?:did i save|have i saved)|(?:saved )?memories (?:do i have|are saved))$"#,
        #"^what(?:'s| is) in (?:the |my |our )(?:recent |saved |linked |connected )?memor(?:y|ies)$|^tell me (?:everything |all )you remember about me$"#,
        #"^(?:(?:can|could|would) you )?(?:read(?: out)?|list|show(?: me)?|tell me|preview|browse) (?:some of |a few of |all of |all )?(?:the |my |our )?(?:recent |saved |linked |connected |approved )?(?:memor(?:y|ies)(?: contents?)?|what i (?:saved|remembered)|what you remember about me)(?: aloud)?$"#,
        #"^(?:帮我|幫我|你能|你可以)?(?:读一下|讀一下|读一读|讀一讀|念一下|念一念|查一下|看一下|看看|列出|列一下|浏览|瀏覽|告诉我|告訴我|读|讀|查|看)(?:我|我们|我們)?(?:的)?(?:连接|連接|链接|鏈接|联接|聯接|连着|連著|接入|保存|最近)?(?:的)?(?:记忆|記憶)(?:内容|內容|列表|有哪些|里有什么|裡有什麼)?(?:吗|嗎|呢)?$"#,
        #"^(?:查一下|看一下|看看|告诉我|告訴我|列出|列一下)?(?:我|我们|我們)(?:目前|现在|現在|之前)?(?:(?:有|保存了|存了|记了|記了|记下了|記下了|保存过|保存過)(?:哪些|什么|什麼|些|几条|幾條)(?:条|條)?(?:记忆|記憶)(?:吗|嗎|呢)?|(?:保存|记|記)了些什么)$"#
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
        "access", "read", "see", "view", "connected", "linked", "stored", "approved", "content", "contents", "library",
        "remember", "said", "say", "save", "saved", "search", "show", "tell", "that", "the", "to", "up", "want", "was", "we",
        "were", "what", "when", "where", "which", "who", "would", "write", "wrote", "you", "s", "book", "booked", "booking", "order", "ordered",
        "我", "你", "您", "我们", "我們", "的", "了", "吗", "嗎", "呢", "是", "有", "在", "到", "哪", "那", "家", "哪家", "去", "住", "住过", "住過", "一下", "请", "請",
        "帮", "幫", "查", "找", "搜", "查询", "查詢", "搜索", "翻", "记忆", "記憶", "回忆", "回憶", "笔记", "筆記", "里", "裡",
        "可以", "不能", "读到", "讀到", "读取", "讀取", "看到", "看见", "看見", "访问", "訪問", "连接", "連接", "链接", "鏈接", "保存", "内容", "內容", "关于", "關於", "哪些",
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

    private static func overview(_ text: String) -> MemoTurn? {
        let words = text.replacingOccurrences(of: memoryName + #"|\bnew memo\b"#, with: "niumemo", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\p{Han})[\s,，、]+(?=\p{Han})"#, with: "", options: .regularExpression)
        if statusPatterns.contains(where: { matches(words, $0) }) { return .status }
        if recentPatterns.contains(where: { matches(words, $0) }) { return .recent }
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
            .replacingOccurrences(of: memoryName, with: " ", options: .regularExpression)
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
