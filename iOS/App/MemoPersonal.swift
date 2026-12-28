import Foundation

/// The phone owns the current turn. Each stored change is scoped to a grant,
/// workspace, immutable key and exact server version, and needs a second turn.
enum MemoPersonal {
    static let seat = "travel.seat", coffee = "food.coffee"

    enum Command {
        case save(MemoPersonalEdit), forget(String, String), confirm(Bool), cancel, explain
        case chooseSeat(String?), resume(String), history(String)
    }

    static func parse(_ utterance: String) -> Command? {
        guard utterance.utf8.count <= 1120 else { return nil }
        let words = MemoVoiceIntent.unaddressed(utterance)
        let lower = words.lowercased()
        // Fast rejection for ordinary commands. Never run a query on partial speech.
        guard ["记","記","更新","取消","确认","確認","保存","忘","删除","座","坐","窗","过道","走道","過道","项目","任务","进度","工作","承诺","决定","忙什么","为什么","知道","继续","接着","以后","上次","昨天","recent","confirm","forget","cancel","remember","save","project","task","decision","commitment","from now","resume","continue","pick up","seat","window","aisle","why that","how do"].contains(where: lower.contains) else { return nil }
        let edge = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let text = lower.trimmingCharacters(in: edge)
        guard !text.isEmpty, text.count <= 280 else { return nil }
        switch text {
        case "确认保存", "確認保存", "confirm save": return .confirm(false)
        case "确认忘记", "確認忘記", "confirm forget": return .confirm(true)
        case "取消保存", "取消忘记", "别记了", "cancel save", "cancel forget": return .cancel
        case "为什么这么选", "你怎么知道的", "为什么这么选的", "why that choice", "how do you know": return .explain
        default: break
        }
        guard !["打开", "打開", "搜索网页", "启动", "open ", "launch ", "tap "].contains(where: text.hasPrefix) else { return nil }
        let zh = MemoVoiceIntent.chinese(text)
        let window = text.contains("靠窗") || text.contains("window")
        let aisle = text.contains("过道") || text.contains("走道") || text.contains("過道") || text.contains("aisle")
        let flight = window || aisle || text.contains("座位") || text.contains("机票") || text.contains("座偏好") || text.contains("seat")
        let drink = text.contains("咖啡") || text.contains("拿铁") || text.contains("coffee") || text.contains("latte")
        let forget = ["忘掉", "忘记我的", "忘記我的", "删除我的", "刪除我的", "forget my "].first(where: text.hasPrefix)
        if let forget {
            guard !uncertain(words) else { return .cancel }
            if flight && !drink { return .forget("preference", seat) }
            if drink && !flight { return .forget("preference", coffee) }
            let subject = String(text.dropFirst(forget.count))
            if !forget.hasPrefix("删"), !forget.hasPrefix("刪"), let key = noteKey(subject) {
                return .forget("note", key)
            }
            return .forget("", "")
        }
        if ["帮我挑座位","帮我挑一个座位","帮我选座位","帮我选个座位","帮我选座","按我的习惯选座","pick my seat","choose my seat","choose a seat for me"].contains(text) {
            return .chooseSeat(nil)
        }
        if text.range(of: #"^(?:这次|這次|本次|这一次|这回)(?:就|我)?(?:坐|选|要|想坐|改成|改|换成)?(?:靠)?(?:窗|过道|走道|過道)(?:的座位|吧)?$|^(?:window|aisle)(?: seat)? this time$"#, options: .regularExpression) != nil, window != aisle {
            return .chooseSeat(window ? "window" : "aisle")
        }
        if ["继续","接着","接續","resume ","continue ","pick up "].contains(where: text.hasPrefix),
           ["项目","任务","进度","工作","上次","昨天","计划","承诺","project","task","yesterday","last time","where we left off"].contains(where: text.contains) {
            return .resume(text)
        }
        if ["上周","本周","这周","去年","上个月","最近","过去一年","今年","last week","this week","last year","last month","past year"].contains(where: text.contains),
           ["项目","承诺","进度","工作","忙什么","任务","决定","project","commitment","task","decision"].contains(where: text.contains),
           case .lookup = MemoVoiceIntent.route(words) {
            return .history(text)
        }
        let explicit = ["记住","请记住","帮我记住","更新","记录","记一下","保存","以后","remember ","save ","update ","from now on ",
                        "記住","請記住","幫我記住","記一下","please remember "].contains(where: text.hasPrefix)
        guard explicit else { return nil }
        if text.contains("这次") || text.contains("本次") || text.contains("this time") || text.contains("别记") || text.contains("不要记") { return .cancel }
        if let range = text.range(of: #"^(?:(?:请|帮我)?(?:记住|记录|保存|更新)一下|(?:请|帮我)?(?:记住|记录|保存|更新)|save |remember |update )[\s，,：:]*(?:我的)?(.{1,36}?)(?:项目进度|项目|任务|决定|承诺| project| task| decision| commitment)(?:是|为|到| is |[ :：,，]+)"#, options: .regularExpression) {
            let head = String(text[range]).trimmingCharacters(in: edge)
            let content = String(words.trimmingCharacters(in: edge).dropFirst(text.distance(from: text.startIndex, to: range.upperBound))).trimmingCharacters(in: edge)
            let name = head.replacingOccurrences(of: #"^(?:(?:请|帮我)?(?:记住|记录|保存|更新|记一下)(?:一下)?|save |remember |update )[\s，,：:]*(?:我的)?"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?:项目进度|项目|任务|决定|承诺| project| task| decision| commitment)(?:是|为|到| is)?$"#, with: "", options: .regularExpression).trimmingCharacters(in: edge)
            guard !name.isEmpty, !content.isEmpty else { return nil }
            let kind = head.contains("项目") || head.contains("project") ? "project" : head.contains("决定") || head.contains("decision") ? "decision" : "task"
            let label = zh ? (kind == "project" ? "项目" : kind == "decision" ? "决定" : "任务") : " " + kind
            let state: String? = kind == "decision" ? nil : taskState(content.lowercased())
            return .save(.init(kind: kind, key: MemoPersonalEdit.canonical(name), title: name + label, content: content, state: state))
        }
        if case .remember(let fact) = MemoVoiceIntent.parse(words) {
            guard !uncertain(words) else { return .cancel }
            if let edit = namedFact(fact) { return .save(edit) }
        }
        if flight && !drink && window != aisle && !text.contains("酒店") && !text.contains("hotel") && !text.contains("餐厅") &&
            text.range(of: #"不|别|不要|讨厌|避免|从未|吗|\?|？|\b(?:no|not|avoid|never|hate|don't|dislike)\b"#, options: .regularExpression) == nil {
            let content = zh ? (window ? "飞机座位偏好：靠窗" : "飞机座位偏好：靠过道") : (window ? "Flight preference: window seat" : "Flight preference: aisle seat")
            return .save(.init(kind: "preference", key: seat, title: zh ? "飞机座位偏好" : "Flight seat preference", content: content))
        }
        if drink && !flight && !text.contains("改天") && !text.contains("多少钱") && !text.contains("吗") {
            return .save(.init(kind: "preference", key: coffee, title: zh ? "咖啡偏好" : "Coffee preference", content: words))
        }
        return nil
    }

    // Personal notes only accept explicit dictation with a bounded subject
    // and a value. Keep the full fact for recall, and use the same subject
    // when correcting or forgetting it. No model can manufacture an edit.
    private static func namedFact(_ fact: String) -> MemoPersonalEdit? {
        guard let relation = fact.range(of: #"(?:的名字叫|的名字是|叫做|叫作|叫|是|[为為]|[：:]|['’]s name is | is (?:named |called )?| are )"#,
                                        options: [.regularExpression, .caseInsensitive]) else { return nil }
        let title = fact[..<relation.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let value = fact[relation.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !value.isEmpty, let key = noteKey(title),
              !["咖啡","拿铁","拿鐵","座位","机票","機票","coffee","latte","seat"].contains(where: key.contains) else { return nil }
        return MemoPersonalEdit(kind: "note", key: key, title: title, content: fact)
    }

    private static func noteKey(_ name: String) -> String? {
        let key = MemoPersonalEdit.canonical(name)
            .replacingOccurrences(of: #"^(?:我的\s*|my )"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?:的名字|['’]s name)$"#, with: "", options: .regularExpression)
        guard (1...48).contains(key.count), key.utf16.count <= 120,
              key.range(of: #"^[\p{L}\p{N}][\p{L}\p{M}\p{N} '’\-]*$"#, options: .regularExpression) != nil,
              !["我", "我的", "你", "所有", "全部", "记忆", "記憶", "i", "my", "you", "all", "memories"].contains(key) else { return nil }
        return key
    }

    private static func uncertain(_ words: String) -> Bool {
        words.range(of: #"[?？吗嗎]|是不是|什么|什麼|可能|也许|也許|好像|大概|不确定|不確定|不是|不叫|不要|未必|不一定|暂时|暫時|别记|別記|这次|這次|这一次|這一次|本次|然后|然後|并且|並且|\b(?:maybe|might|possibly|probably|perhaps|unsure|not|never|temporarily|if|whether|this time|and then|don't|don’t|isn't|isn’t)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func taskState(_ s: String) -> String {
        if ["结果未知","不确定","待核实","待确认","unknown","unverified","uncertain"].contains(where: s.contains) { return "unknown" }
        if ["已取消","取消了","cancelled","canceled"].contains(s) { return "cancelled" }
        if ["已完成","已经完成","完成了","done","completed"].contains(s) { return "done" }
        return "open"
    }

    static func filter(_ words: String, query: String, at now: Date = Date(), calendar: Calendar = .current) -> MemoSearchFilter {
        let s = words.lowercased()
        var f = MemoSearchFilter(focus: MemoVoiceIntent.focus(query))
        let unit: Calendar.Component
        let offset: Int
        if s.contains("上周") || s.contains("上星期") || s.contains("last week") { unit = .weekOfYear; offset = -1 }
        else if s.contains("这周") || s.contains("本周") || s.contains("this week") { unit = .weekOfYear; offset = 0 }
        else if s.contains("上个月") || s.contains("上月") || s.contains("last month") { unit = .month; offset = -1 }
        else if s.contains("去年") || s.contains("last year") { unit = .year; offset = -1 }
        else if s.contains("今年") || s.contains("this year") { unit = .year; offset = 0 }
        else if s.contains("昨天") || s.contains("yesterday") { unit = .day; offset = -1 }
        else if s.contains("过去一年") || s.contains("past year") {
            f.from = calendar.date(byAdding: .year, value: -1, to: now).map { ISO8601DateFormatter().string(from: $0) }
            return f
        } else { return f }
        if let date = calendar.date(byAdding: unit, value: offset, to: now),
           let interval = calendar.dateInterval(of: unit, for: date) {
            let formatter = ISO8601DateFormatter()
            f.from = formatter.string(from: interval.start)
            f.to = formatter.string(from: interval.end)
        }
        return f
    }
}
