import Foundation

/// A few facts about the owner, read from their notes when a call begins, so
/// that "what's my name" needs no search and no model. Only lines that say what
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

    /// Only a bare question about one of these. "用我的邮箱登录" is work for the phone.
    func answer(_ words: String) -> String? {
        let text = words.lowercased().filter { !"，,。.!！?？、’'".contains($0) }.trimmingCharacters(in: .whitespaces)
        guard text.count <= 40 else { return nil }
        let zh = MemoVoiceIntent.chinese(words)
        func asks(_ chinese: String, _ english: String) -> Bool {
            Self.matches(text, zh ? "^(?:请问|請問|告诉我|告訴我|你?(?:还|還)?(?:知道|记得|記得))?(?:" + chinese + ")(?:吗|嗎|呢|呀|来着)?$"
                                  : "^(?:(?:please )?(?:tell me|do you (?:know|remember)) )?(?:" + english + ")$")
        }
        let what = #"(?:是|叫)?(?:什么|什麼|啥|多少|哪个|哪個|哪里|哪裡|几号|幾號)"#
        func say(_ names: [(String, String, String)]) -> String? {
            let lines = names.compactMap { name, zhLabel, enLabel in value(name).map { zh ? "你的\(zhLabel)是 \($0)" : "Your \(enLabel) is \($0)" } }
            return lines.isEmpty ? nil : lines.joined(separator: zh ? "，" : ". ") + (zh ? "。" : ".")
        }
        if asks("我的?(?:名字|姓名|全名)" + what + "|我叫(?:什么|什麼|啥)(?:名字)?|我是(?:谁|誰)", "what(?:s| is) my (?:full )?name|who am i|who i am|my name") {
            return say([("me.name", "名字", "name")])
        }
        let mail = "(?:电子|電子)?(?:邮箱|郵箱|邮件|郵件|email|gmail)(?:地址|账号|賬號)?" + what
        let personal = ("me.email.personal", "个人邮箱", "personal email"), work = ("me.email.work", "工作邮箱", "work email"), any = ("me.email", "邮箱", "email")
        if asks("我的?(?:个人|個人|私人)的?" + mail, "what(?:s| is) my (?:personal|private) e-?mail(?: address)?") { return say([personal]) ?? say([any]) }
        if asks("我的?(?:工作|公司)的?" + mail, "what(?:s| is) my (?:work|office) e-?mail(?: address)?") { return say([work]) }
        if asks("我的?" + mail, "what(?:s| is) my e-?mail(?: address)?") { return say([personal, work]) ?? say([any]) }
        if asks("我的?(?:手机|手機|电话|電話)(?:号码?|號碼?)?" + what, "what(?:s| is) my (?:phone|mobile)(?: number)?") { return say([("me.phone", "手机号", "phone number")]) }
        if asks("我的?(?:家庭)?(?:地址|住址)" + what + "|我家(?:地址" + what + "|在哪里?)", "what(?:s| is) my (?:home )?address|where do i live") { return say([("me.address.home", "家庭地址", "home address")]) }
        if asks("我的?公司地址" + what, "what(?:s| is) my (?:work|office) address") { return say([("me.address.work", "公司地址", "work address")]) }
        if asks("我的?生日" + what + "|我(?:什么时候|哪天|几号)(?:生日|出生)", "when(?:s| is) my birthday|when was i born") { return say([("me.birthday", "生日", "birthday")]) }
        return nil
    }

    // MARK: Typing it

    /// What a model may ask to have typed. It gets these names and never the values.
    var names: [String] { facts.map(\.name) }
    static func label(_ name: String, zh: Bool) -> String {
        switch name {
        case "me.name": zh ? "名字" : "name"
        case "me.phone": zh ? "手机号" : "phone number"
        case "me.birthday": zh ? "生日" : "birthday"
        case "me.email.work": zh ? "工作邮箱" : "work email"
        case "me.address.home": zh ? "家庭地址" : "home address"
        case "me.address.work": zh ? "公司地址" : "work address"
        default: zh ? "邮箱" : "email"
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
        // Told to give it, not only about it: "看看我的邮箱" is no leave to type it.
        let gives = Self.matches(words, #"用|填|输入|輸入|写上|寫上|登录|登錄|注册|註冊|寄|送|留|发给|發給|\b(?:use|using|with|enter|type|fill|sign (?:in|up)|log ?in|register|deliver|ship|send|put)\b"#)
        // These words are about how to reach someone, and nothing more.
        let form = Self.matches(words, #"填.{0,6}(?:联系方式|聯繫方式|个人信息|個人資料|个人资料|我的信息|我的资料)|\b(?:use|with|enter|type|fill in) my (?:details|info(?:rmation)?|contact)"#)
            && used.allSatisfy { $0 == "me.name" || $0 == "me.phone" || $0.hasPrefix("me.email") }
        return form || gives && used.allSatisfy { name in
            let word = switch name {
            case "me.name": #"我的?名字|姓名|\bmy (?:full )?name\b"#
            case "me.phone": #"手机号|手機號|我的手机|我的手機|电话号码|電話號碼|我的电话|我的電話|\bmy (?:phone|mobile|number)\b"#
            case "me.birthday": #"我的?生日|出生日期|\bmy (?:birthday|date of birth)\b"#
            case "me.address.work": #"公司地址|寄到公司|送到公司|\b(?:my work address|to (?:my|the) office)\b"#
            case let name where name.hasPrefix("me.address"): #"我的地址|家庭地址|住址|我家|到家|\b(?:my (?:home )?address|to my (?:home|house|place))\b"#
            default: #"我的?.{0,4}(?:邮箱|郵箱|邮件|郵件|e-?mail)|\bmy (?:personal |work )?e-?mail\b"#
            }
            return Self.matches(words, word)
        }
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
