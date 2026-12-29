import Foundation

/// What of a note may be read out, and the smaller part that may leave this
/// phone. One password used to hide a whole page about its owner, while a bank
/// account on another page was read aloud. So this works on sentences, and
/// masks numbers that identify an account or a person.
enum MemoPrivacy {
    /// The note without its secrets. Nil when its title is one or nothing is left.
    static func playable(_ entry: MemoEntry) -> MemoEntry? {
        guard entry.title.utf16.count <= 200, entry.content.utf16.count <= 20_000, !MemoVoiceIntent.sensitive(entry.title),
              !entry.content.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
              }) else { return nil }
        let content = clean(entry.content)
        guard !content.isEmpty || entry.content.isEmpty else { return nil }
        guard content != entry.content else { return entry }
        var copy = entry
        copy.content = content
        return copy
    }

    /// Text for a model in the cloud: no health, money or contact details.
    /// Those are named by a placeholder instead, or stay here. It goes by words,
    /// so it can't know every way to put something private. That is why the
    /// owner has to turn this on, and why only a few short notes go.
    static func cloud(_ entry: MemoEntry) -> String? {
        guard !personal(entry.title), let clean = playable(entry) else { return nil }
        let kept = strip(clean.content, hides: personal)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? nil : kept
    }
    private static func personal(_ text: String) -> Bool { matches(text, delicate) || matches(text, contact) || matches(text, digits) || matches(text, opens) }

    private static func clean(_ content: String) -> String {
        // An address can carry a key. What is said around it is still worth keeping.
        let text = content.replacingOccurrences(of: #"(?i)\bhttps?://[^\s，。；、）)】」]+"#, with: "", options: .regularExpression)
        let secret = MemoVoiceIntent.containsSensitive(flat(text))
        guard secret else {
            let masked = masked(text)
            return masked == content ? content : masked.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let kept = strip(text) { MemoVoiceIntent.containsSensitive($0) || matches($0, token) || matches($0, lone) }
        let whole = masked(kept).trimmingCharacters(in: .whitespacesAndNewlines)
        // Something that is only a secret across two lines.
        return MemoVoiceIntent.containsSensitive(flat(whole)) ? "" : whole
    }
    /// Without the sentences that `hides` names, and without what they are the
    /// heading of: a section, the points under a point, or the lines after a colon.
    private static func strip(_ text: String, hides: (String) -> Bool) -> String {
        enum Scope { case section(Int), item(Int), next(Bool) }
        var kept = [String](), scope: Scope?
        for line in text.components(separatedBy: "\n") {
            let bare = line.trimmingCharacters(in: .whitespaces)
            let level = bare.prefix { $0 == "#" }.count, indent = line.prefix { $0 == " " || $0 == "\t" }.count
            let bullet = bare.range(of: #"^(?:[-*•]|\d+[.、)])\s"#, options: .regularExpression) != nil
            switch scope {
            case .section(let above) where level > 0 && level <= above: scope = nil
            case .item(let outer) where level > 0 || !bare.isEmpty && indent <= outer: scope = nil
            case .next(let found) where level > 0 || bare.isEmpty && found: scope = nil
            case .next where !bare.isEmpty: scope = .next(true)
            default: break
            }
            guard scope == nil else { continue }
            var rest = "", hid = false
            for part in sentences(line) {
                if hides(part) {
                    hid = true
                    if level > 0 { scope = .section(level) } else if label(part) { scope = bullet ? .item(indent) : .next(false) }
                } else if scope == nil { rest += part }
            }
            guard !hid || !rest.trimmingCharacters(in: blank).isEmpty else { continue }
            kept.append(rest)
        }
        return kept.joined(separator: "\n")
    }
    private static func label(_ sentence: String) -> Bool {
        let bare = sentence.trimmingCharacters(in: .whitespaces)
        return bare.hasSuffix(":") || bare.hasSuffix("：") || matches(bare, pointing) || bare.count <= 12 && !bare.contains(where: \.isNumber)
    }
    private static let blank = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)

    /// Each keeps its own ending, so that joined they are the line again.
    private static func sentences(_ line: String) -> [String] {
        var parts = [String](), part = ""
        for character in line {
            // An English sentence ends with a full stop and a space.
            if character == " ", part.hasSuffix("."), part.dropLast().last?.isLetter == true || part.dropLast().last?.isNumber == true, part.count > 6 { parts.append(part + " "); part = ""; continue }
            part.append(character)
            if "。！？；;".contains(character) { parts.append(part); part = "" }
        }
        return part.isEmpty ? parts : parts + [part]
    }

    /// A number can be on the line after the word that says what it is.
    private static func masked(_ text: String) -> String {
        var before = ""
        return text.components(separatedBy: "\n").map { line in
            defer { if !line.trimmingCharacters(in: .whitespaces).isEmpty { before = line } }
            return mask(line, under: label(before) ? before : "")
        }.joined(separator: "\n")
    }
    private static func mask(_ line: String, under title: String) -> String {
        var text = line
        let hidden = MemoVoiceIntent.chinese(title + line) ? "〔已隐藏〕" : "[hidden]"
        func hide(_ pattern: NSRegularExpression) { text = pattern.stringByReplacingMatches(in: text, range: range(text), withTemplate: hidden) }
        // These have a shape of their own, whatever is said around them.
        hide(shaped)
        if matches(title + "\n" + line, bank) { hide(digits) }
        if matches(title + "\n" + line, paper) { hide(spaced); hide(code) }
        return text
    }

    private static func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    private static func range(_ text: String) -> NSRange { NSRange(text.startIndex..., in: text) }
    private static func matches(_ text: String, _ pattern: NSRegularExpression) -> Bool { pattern.firstMatch(in: text, range: range(text)) != nil }
    private static func compile(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }

    private static let bankWords = #"银行|銀行|账户|賬戶|帐户|帳戶|账号|賬號|帐号|帳號|户口|卡号|卡號|\b(?:bank|accounts?|acct|iban|swift|routing)\b"#
    private static let paperWords = #"护照|護照|身份证|身份證|证件|證件|驾照|駕照|税号|稅號|社保|\b(?:passport|nric|fin|ssn|uen|tax id|driver.?s licen[cs]e|national id)\b"#
    private static let bank = compile(bankWords), paper = compile(paperWords)
    /// Identity cards of Singapore, China and the US, and payment cards.
    private static let shaped = compile(#"(?<![A-Z0-9])[STFGM]\d{7}[A-Z](?![A-Z0-9])|(?<!\d)\d{17}[\dX](?![A-Z0-9])|(?<![\d-])\d{3}-\d{2}-\d{4}(?![\d-])|(?<!\d)\d{4}(?:[ .-]?\d{4}){3}(?!\d)"#)
    private static let spaced = compile(#"(?<![A-Z0-9])[A-Z]{1,2}[ -]?\d{3,}(?:[ -]\d{3,})+(?![A-Z0-9])"#)
    /// Six digits or more, in groups. A date isn't one.
    private static let digits = compile(#"(?<![\d.])(?!(?:19|20)\d\d-\d\d?-\d\d?(?![\d-]))\d(?:[ -]?\d){5,}(?!\.\d)|(?<![\d.])\d{2,4}(?:\.\d{3,4}){2,}(?!\d)|(?<![\d.])\d{4}\.\d{4}(?![\d.])"#)
    private static let code = compile(#"(?<![A-Z0-9])(?=[A-Z0-9]*\d{4})[A-Z0-9]{6,}(?![A-Z0-9])"#)
    /// Letters and digits in one long word, but not the front of an email address.
    private static let token = compile(#"(?<![A-Z0-9@._-])(?=[A-Z0-9_!#$%^&*-]*\d)(?=[A-Z0-9_!#$%^&*-]*[A-Z])[A-Z0-9_!#$%^&*-]{8,}(?![A-Z0-9@._-])"#)
    /// A value on its own, in a note that has a secret somewhere.
    private static let lone = compile(#"^[\s\-*•`'"]*(?=\S*\d)[A-Z0-9_!@#$%^&*.\-]{4,}[\s`'"。.，,]*$"#)
    private static let pointing = compile(#"如下|以下|下面|见下|\b(?:below|as follows|next line|following)\b|(?:\b(?:is|are)|是|为|為|=)$"#)
    private static let contact = compile(#"[^\s@]+@[^\s@]+\.[a-z]{2,}|(?:手机|手機|电话|電話|住址|家庭地址|\b(?:phone|mobile|tel|whatsapp|telegram|wechat|home address|birthday|date of birth|born|my name|call me|i am called)\b)|\b\S+\s*[(\[]\s*at\s*[)\]]\s*\S+|地址|姓名|生日|出生|我叫|我的名字|我家|我住|家住|住在.{0,12}(?:号|室|栋|路|街)|叫我|微信号|微信|QQ|寄到|送到|(?:路|街|道|巷|弄)\s*\d+\s*号|\d+\s*(?:号楼|号院|室|栋|弄)|\b\d+[A-Z]?\s+(?:[A-Z][\w']*\s+){1,3}(?:street|st|road|rd|avenue|ave|lane|drive|crescent|blvd|boulevard|way|court|place|close|terrace)\b|\b(?:apt|apartment|unit|suite|flat)\.?\s*#?\d"#)
    /// What opens a door or a network, also without the word "password".
    private static let opens = compile(#"口令|暗号|暗號|门禁|門禁|密码锁|密碼鎖|开门码|開門碼|wi-?fi|无线网|無線網|\b(?:gate|door|entry|access|alarm|lock|safe) ?code\b|\b(?:guest )?network\b.{0,60}/|\S+\s*/\s*(?=[^\s/]*\d)(?=[^\s/]*[A-Z])[^\s/]{6,}(?=\s|$)"#)
    private static let delicate = compile("银行|銀行|账户|賬戶|帐户|余额|餘額|存款|贷款|貸款|房贷|房貸|欠款|债|債|工资|工資|薪|收入|资产|資產|投资|投資|股票|基金|保险|保險|税|稅|信用卡|银行卡|銀行卡|公司卡|储蓄卡|借记卡|退款|财务|財務|"
        + "欠.{0,8}(?:钱|元|块|塊|千|万|萬)|降压|降壓|血脂|胆固醇|膽固醇|毫克|每天.{0,4}(?:片|粒|颗)|药|藥|病|症|诊|診|医院|醫院|医生|醫生|体检|體檢|血压|血壓|血糖|过敏|過敏|手术|手術|怀孕|懷孕|健康|疫苗|处方|處方|心理|失眠|起疹|糖尿|抑郁|抑鬱|焦虑|焦慮|哮喘|癌|肿瘤|腫瘤|患有|服用|艾滋|精神科|"
        + "持有|月入|年入|净值|比特币|比特幣|加密货币|加密貨幣|"
        + "护照|護照|身份证|身份證|证件|證件|签证|簽證|"
        + #"\b(?:bank|accounts?|balance|loans?|mortgage|debts?|salary|income|assets?|invest\w*|stocks?|insurance|tax(?:es)?|credit cards?|refunds?|medic\w*|drugs?|pills?|illness|disease|diagnos\w*|doctor|hospital|clinic|blood|allerg\w*|surgery|pregnan\w*|health|vaccin\w*|diabet\w*|insulin|hiv|aids|depress\w*|anxiety|asthma\w*|cancer|tumou?rs?|adhd|autis\w*|epilep\w*|owe[sd]?|wages?|net worth|bitcoin|btc|eth|usdt|crypto\w*|prescri\w*|therap\w*|psych\w*|co?eliac\w*|insomnia\w*|migraines?|symptoms?|passport|nric|visa)\b"#)
}
