import Foundation

/// A few facts about the owner, read from their notes before a call, that a
/// model can use by name without having them. Only lines that say what
/// they are count, and nothing about anyone else. Kept for one call, in memory.
struct MemoCard: Equatable {
    struct Fact: Equatable { let name, value: String; let source: UUID }
    private(set) var facts = [Fact]()

    init(_ rows: [MemoEntry]) {
        var found = [Fact]()
        for row in rows where !row.stale && !row.disputed && (row.category == "profile" || row.kind == "note" || row.kind == "preference") {
            guard let clean = MemoPrivacy.playable(row), !Self.matches(row.title, Self.strangers) else { continue }
            let mine = Self.matches(row.title, #"个人|個人|我的|本人|邮箱|郵箱|手机号|手機號|\b(?:my|personal|e-?mail|phone)\b"#)
            let own = Self.matches(row.title, #"身份|个人(?:基本)?资料|個人(?:基本)?資料|基本资料|关于我|關於我|联系方式|聯繫方式|\b(?:profile|identity|about me|contact)\b"#)
            for line in clean.content.components(separatedBy: .newlines) where !Self.matches(line, Self.others) {
                found += Self.read(line, own: own || row.isPersonal, mine: mine).map { Fact(name: $0.0, value: $0.1, source: row.id) }
            }
        }
        // The first of each kind: rows come newest first.
        var seen = Set<String>()
        facts = found.filter { seen.insert($0.name).inserted }
    }
    func value(_ name: String) -> String? { facts.first { $0.name == name }?.value }

    // MARK: Reading a line

    private static let strangers = others + #"|客户|客戶|供应商|供應商|酒店|旅馆|旅館|餐厅|餐廳|公司|机构|機構|医生|醫生|房东|老师|联系人|聯繫人|\b(?:hotels?|restaurants?|company|suppliers?|clients?|customers?|doctor|landlord|contacts)\b"#
    private static let others = #"女儿|女兒|儿子|兒子|孩子|小孩|太太|妻|老婆|先生|老公|丈夫|妈|媽|爸|父|母|哥|姐|弟|妹|同事|客户|客戶|客服|供应商|朋友|猫|貓|狗|宠物|公司名|\b(?:wife|husband|son|daughter|kids?|child\w*|mother|father|mom|dad|brother|sister|colleague|client|friend|cat|dog|pet)\b"#
    private static func read(_ line: String, own: Bool, mine: Bool) -> [(String, String)] {
        let text = line.replacingOccurrences(of: #"^[\s\-*•#]+"#, with: "", options: .regularExpression).replacingOccurrences(of: "`", with: "")
        var all = [(String, String)]()
        let me = #"^(?:(?:用户|用戶|本人|我|机主)的?|(?:the )?(?:owner|user)(?:['’]s)? |my )"#
        // "姓名：" alone could be anyone's, unless the note is about its owner.
        if let value = first(text, (own ? me + "?" : me) + #"(?:(?:中文|英文|真实|真實)?(?:姓名|名字|全名|本名)|叫|(?:full )?name)\s*(?:是|叫|为|為|[:：]|is)?\s*([^（(，,。；;、|\n]{2,40})"#) {
            all.append(("me.name", value))
        }
        for match in ranges(text, #"[A-Z0-9][A-Z0-9._%+-]*@[A-Z0-9-]+(?:\.[A-Z0-9-]+)*\.[A-Z]{2,}"#) {
            let before = String(text[..<match.lowerBound]), near = String(before.suffix(26).split(whereSeparator: { "，,；;、@".contains($0) }).last ?? "")
            guard own || matches(text, me) || mine && matches(before, #"邮箱|郵箱|邮件|郵件|e-?mail|gmail"#) else { continue }
            let kind = matches(near, #"工作|公司|企业|企業|\b(?:work|company|office)\b"#) ? ".work" : matches(near, #"个人|個人|私人|\b(?:personal|private)\b"#) ? ".personal" : ""
            all.append(("me.email" + kind, String(text[match])))
        }
        if let value = first(text, (own || mine ? me + "?" : me) + #"(?:常用|主要|个人|個人)?(?:手机号码?|手機號碼?|手机|手機|电话号码|電話號碼|电话|電話|(?:mobile|phone)(?: number)?)\s*(?:是|为|為|[:：]|is)[^\d+]{0,16}(\+?\d(?:[ -]?\d){6,14})"#) {
            all.append(("me.phone", value))
        }
        if let value = first(text, (own ? me + "?" : me) + #"(?:家庭地址|家庭住址|住址|家里地址|home address)\s*(?:是|为|為|[:：]|is)\s*([^。；;\n]{4,120})"#) { all.append(("me.address.home", value)) }
        if let value = first(text, (own ? me + "?" : me) + #"(?:公司地址|办公地址|辦公地址|work address|office address)\s*(?:是|为|為|[:：]|is)\s*([^。；;\n]{4,120})"#) { all.append(("me.address.work", value)) }
        if own, let value = first(text, me + #"?(?:生日|出生日期|birthday|date of birth)\s*(?:是|为|為|[:：]|is)\s*([^（(，,。；;\n]{4,24})"#) { all.append(("me.birthday", value)) }
        return all.map { ($0.0, $0.1.trimmingCharacters(in: .whitespaces)) }.filter { !$0.1.isEmpty && !$0.1.contains("〔") && !$0.1.contains("[hidden]") }
    }

    // MARK: Saying it

    /// The words are about this detail, so an answer may have it.
    func asked(_ words: String, _ name: String) -> Bool {
        let about = switch name {
        case "me.name": #"名字|姓名|全名|叫什么|叫什麼|叫啥|我是谁|我是誰|\bname\b|\bwho (?:am i|i am)\b"#
        case "me.phone": #"手机|手機|电话|電話|号码|號碼|\b(?:phone|mobile|number)\b"#
        case "me.birthday": #"生日|出生|\b(?:birthday|birth|born)\b"#
        case let name where name.hasPrefix("me.address"): #"地址|住址|住哪|住在|我家|\b(?:address|live)\b"#
        default: #"邮箱|郵箱|邮件|郵件|\b(?:e-?mail|gmail)\b"#
        }
        return Self.matches(words, about + #"|联系方式|聯繫方式|个人信息|個人信息|个人资料|個人資料|关于我|關於我|了解我|\b(?:contact|my (?:details|info(?:rmation)?|profile)|about me)\b"#)
    }
    /// An answer with the details that the owner asked about, and only the labels of others.
    func told(_ text: String, _ words: String) -> String {
        facts.reduce(text) { rest, fact in
            let shown = asked(words, fact.name) ? fact.value : "〔" + Self.label(fact.name, zh: MemoVoiceIntent.chinese(text)) + "〕"
            return rest.replacingOccurrences(of: #"\{\{\s*"# + NSRegularExpression.escapedPattern(for: fact.name) + #"\s*\}\}"#,
                                             with: NSRegularExpression.escapedTemplate(for: shown), options: .regularExpression)
        }
    }
    /// A note for a model, with a placeholder where the owner's name is.
    func veiled(_ text: String) -> String {
        guard let name = value("me.name"), name.count >= 2 else { return text }
        return text.replacingOccurrences(of: #"(?<![A-Z])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![A-Z])"#,
                                         with: "{{me.name}}", options: [.regularExpression, .caseInsensitive])
    }

    // MARK: Typing it

    /// What a model may ask to have typed. It gets these names and never the values.
    var names: [String] { facts.map(\.name) }
    static func label(_ name: String, zh: Bool) -> String {
        switch name {
        case "me.name": zh ? "名字" : String(localized: "name")
        case "me.phone": zh ? "手机号" : String(localized: "phone number")
        case "me.birthday": zh ? "生日" : String(localized: "birthday")
        case "me.email.work": zh ? "工作邮箱" : String(localized: "work email")
        case "me.address.home": zh ? "家庭地址" : String(localized: "home address")
        case "me.address.work": zh ? "公司地址" : String(localized: "work address")
        default: zh ? "邮箱" : String(localized: "email")
        }
    }
    enum Fill: Equatable { case filled(String, used: [String]), unknown(String) }
    func fill(_ text: String) -> Fill {
        var rest = text[...], out = "", used = [String]()
        while let match = rest.range(of: #"\{\{[^{}]*\}\}"#, options: .regularExpression) {
            let name = rest[match].trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
            guard let value = value(name) else { return .unknown(name) }
            out += rest[..<match.lowerBound] + value
            used.append(name)
            rest = rest[match.upperBound...]
        }
        return .filled(out + rest, used: used)
    }
    /// The owner's own words call for these details. Otherwise they are asked
    /// first, because a page can ask for an address that nobody meant to give.
    func wanted(_ words: String, _ used: [String]) -> Bool {
        // Any "don't" is asked about, whatever it was meant for.
        guard !Self.matches(words, #"别|不|勿|没|沒|無|无需|\b(?:don'?t|do not|never|not|without|no)\b"#) else { return false }
        // These words are about how to reach someone, and nothing more.
        if Self.matches(words, #"填.{0,6}(?:联系方式|聯繫方式|个人信息|個人資料|个人资料|我的信息|我的资料)|\b(?:use|with|enter|type|fill in) my (?:details|info(?:rmation)?|contact)"#),
           used.allSatisfy({ $0 == "me.name" || $0 == "me.phone" || $0.hasPrefix("me.email") }) { return true }
        return used.allSatisfy { Self.matches(words, Self.giving($0)) }
    }
    /// Told to give exactly this. "Open my email and send Bob the report" and
    /// "用浏览器看看我的邮箱" have such a verb too, but for something else.
    private static func giving(_ name: String) -> String {
        let (zh, en) = switch name {
        case "me.name": (#"(?:名字|姓名|全名|真名)"#, #"(?:full )?name"#)
        case "me.phone": (#"(?:手机号码?|手機號碼?|电话号码?|電話號碼?)"#, #"(?:(?:phone|mobile) number|number)"#)
        case "me.birthday": (#"(?:生日|出生日期)"#, #"(?:birthday|date of birth)"#)
        case "me.address.work": (#"(?:公司|办公|辦公)(?:的)?地址"#, #"(?:work|office) address"#)
        case let name where name.hasPrefix("me.address"): (#"(?:家庭)?(?:地址|住址)"#, #"(?:home )?address"#)
        case "me.email.work": (#"(?:工作|公司)?的?(?:电子|電子)?(?:邮箱|郵箱|邮件地址|e-?mail)"#, #"(?:work |office )?e-?mail(?: address)?"#)
        default: (#"(?:个人|個人|私人|常用)?的?(?:电子|電子)?(?:邮箱|郵箱|邮件地址|e-?mail|gmail)"#, #"(?:personal |private )?(?:e-?mail|gmail)(?: address)?"#)
        }
        let own = #"(?:我的?|本人的?)"#
        let direct = #"(?:用|填|填上|填写|填寫|填入|输入|輸入|写上|寫上|写|寫|留|留下)(?:一下)?"# + own + "?" + zh + #"(?!\s*(?:app|应用|應用|客户端|里|裡|看|查|发|發|给|給))"#
        let moved = "把" + own + zh + #".{0,2}(?:填|写|寫|发|發|留|输|輸|给|給|放)"#
        let typed = #"\b(?:use|using|with|enter|type|type in|fill in|put|put in|give|provide|send|share)\s+(?:\w+\s+)?my\s+"# + en + #"\b(?!\s+(?:app|inbox|to (?:send|write|check|find|read|look|see|reply)))"#
        let place = switch name {
        case "me.name": #"|\b(?:in|under) my (?:full )?name\b"#
        case "me.address.work": #"|(?:寄|送)(?:到|去|回)(?:我的?)?(?:公司|办公室|辦公室)|\b(?:ship|deliver|send|mail|order)\b.{0,40}\bto (?:my|the) (?:office|work address)\b"#
        case let name where name.hasPrefix("me.address"): #"|(?:寄|送|快递|快遞)(?:到|去|回)(?:我家|家里|家裡|我的?(?:家庭)?(?:地址|住址))|\b(?:ship|deliver|send|mail|order)\b.{0,40}\bto my (?:home|house|place|address)\b"#
        case let name where name.hasPrefix("me.email"): #"|(?:发|發|寄)(?:到|给|給)"# + own + zh
        default: ""
        }
        return "(?:" + direct + "|" + moved + "|" + typed + place + ")"
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    private static func first(_ text: String, _ pattern: String) -> String? {
        guard let match = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: match.numberOfRanges - 1), in: text) else { return nil }
        return String(text[range])
    }
    private static func ranges(_ text: String, _ pattern: String) -> [Range<String.Index>] {
        ((try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap { Range($0.range, in: text) }
    }
}
