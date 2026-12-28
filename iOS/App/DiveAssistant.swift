import Foundation

/// A call has one local decision maker. A model can select a read or propose
/// a classification, but never generates a device command or authorizes a write.
@MainActor final class DiveAssistant {
    struct Models {
        var decide: (String, String?) async throws -> DiveDecision? = DiveDialogue.decide
        var chat: (String, String?) async throws -> String? = DiveDialogue.chat
        var read: MemoEvidence.Read = MemoReader.answer
        static var offline: Self { Self(decide: { _,_ in nil }, chat: { _,_ in nil }, read: { _,_,_ in nil }) }
    }

    enum Plan: Equatable {
        case phone, local(MemoTurn), understand, blocked, confirmChoice, cancelChoice
        var foreground: Bool {
            switch self {
            case .local(.remember), .local(.preference), .phone, .confirmChoice: false
            default: true
            }
        }
    }

    enum Result {
        case speech(String)
        case conversation(String)
        case phone
        case preview(MemoResponse.Preference)
        case ignored
    }

    private let memory: MemoConversation
    private let models: Models
    private let now: () -> TimeInterval
    private var last: (question: String, personal: Bool, at: TimeInterval)?
    private var choice: (words: String, value: MemoResponse.Preference, at: TimeInterval)?
    private var generation = 0
    private let evidence = MemoEvidence()
    private var context: (question: String, personal: Bool, at: TimeInterval)? {
        guard let last, now() - last.at < 90, memory.enabled else { return nil }
        return last
    }

    init(memory: MemoConversation, models: Models = Models(),
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.memory = memory
        self.models = models
        self.now = now
    }

    func prepare() {
        evidence.warm(memory)
    }

    func cancel(clear: Bool) {
        generation &+= 1
        memory.cancelTurn(clearTopic: clear)
        if clear { last = nil; choice = nil }
    }

    func close() {
        cancel(clear: true)
        evidence.clear()
    }

    // An explicit phone instruction never starts model inference. Memory
    // references, sensitive content and confirmation phrases take precedence.
    private static let device = try! NSRegularExpression(pattern:
        #"^(?:(?:请|請|帮我|幫我|麻烦|麻煩|我想|我要|先|再|然后|然後)\s*)*(?:打[开開]|[启啟][动動]|[点點][击擊]?|按下|滑[动動]|[滚滾][动動]|[上下左右]滑|返回|回到|切[换換]|[关關][闭閉]|[调調][高低]|播放|暂停|暫停|搜索|搜尋|打[电電][话話]|拨打|撥打|输入|輸入|发送|發送|复制|複製|粘贴|截图|帮我操作|[看读讀]一下屏幕|[这這][个個]屏幕|屏幕上|[挂掛][断斷]|停止操作)|^(?:(?:please|then|now|can you|could you)\s+)*(?:open|launch|call|dial|tap|press|click|swipe|scroll|switch|go back|return to|play|pause|resume playback|search for|look up|navigate|type|send|paste|copy|close|show the screen|hang up|stop|select|choose|turn on|turn off|add|subtract|multiply|divide)\b"#, options: [.caseInsensitive])
    private static let personal = try! NSRegularExpression(pattern:
        #"上[次回周個个月]|我[的们們家]|我[在去想说說住要喜欢]|以前|之前|平[时時]|[记記][忆憶得住]|[偏爱]好|照[旧舊]|个人|個人|昨天|(?:周|星期|[礼禮]拜)[一二三四五六日天末]|[行日]程|安排|[约約]定|下[个個]月|明天|niumemo|niu memo|\b(?:my|mine|our|we|i|previously|last time|yesterday|tomorrow|weekend|schedule|plans|usual|remember|saved|memories)\b"#, options: [.caseInsensitive])

    private static func matches(_ regex: NSRegularExpression, _ words: String) -> Bool {
        regex.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)) != nil
    }

    func plan(_ words: String, answeringPhone: Bool = false) -> Plan {
        let short = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if ["确认预选","確認預選","confirm preview"].contains(short) { return .confirmChoice }
        if ["取消预选","取消預選","cancel preview"].contains(short) { return .cancelChoice }
        if MemoVoiceIntent.sensitive(words) { return .blocked }
        if let turn = memory.plan(words) { return .local(turn) }
        // Short selections only belong to Skydive when it asked a question.
        // A permission prompt still requires the separate approval UI.
        if answeringPhone, short.count <= 24,
           short.range(of: #"^(?:好的?|是的?|不[是要用了]?|对|取消|就这个|第?[一二三四五六七八九十0-9]+[个個]?|[0-9]{1,2}[:：][0-9]{2}(?:\s?[ap]m)?|yes|no|ok(?:ay)?|cancel|(?:the )?(?:first|second|third|last)(?: one)?)$"#, options: .regularExpression) != nil { return .phone }
        if Self.matches(Self.device, words), !MemoResponse.requiresPreference(words) { return .phone }
        return .understand
    }

    func resolve(_ plan: Plan, words: String, localOnly: Bool, typed: Bool = false) async throws -> Result {
        let id = generation
        let zh = MemoVoiceIntent.chinese(words)
        let continuing = words.count <= 68 && words.range(of: #"^(?:那|[还還]有|然后|接着|后来|[几幾]点|多少|哪|and\b|what about|how much|where|when|then)"#, options: [.regularExpression, .caseInsensitive]) != nil
        let prior = continuing ? context : nil
        func check() throws {
            try Task.checkCancellation()
            guard id == generation else { throw CancellationError() }
        }
        let unavailable = zh ? "当前无法读取记忆，请检查 NiuMemo 连接。" : "I can't access your memories right now."
        let clarify = zh ? "能再说具体一点吗？" : "Could you be a little more specific?"
        let pending = choice
        choice = nil
        if localOnly && !plan.foreground { return .ignored }
        var semantic = false
        var terms = ""
        var topic: String?
        var preference = false

        switch plan {
        case .phone: return .phone
        case .blocked: return .speech(zh ? "这句话含有敏感信息或过长，未发送。" : "That was sensitive or too long. I didn't send it.")
        case .cancelChoice: return .speech(zh ? "已取消预选。" : "Preview cancelled.")
        case .confirmChoice:
            guard let pending, now() - pending.at < 45, memory.allowsHints, memory.enabled else {
                return .speech(zh ? "没有待确认的预选。" : "There is no pending preview.")
            }
            let next = await memory.respond(to: pending.words)
            try check()
            guard memory.enabled, memory.allowsHints, next?.preference == pending.value else {
                return .speech(zh ? "偏好已变化或不可用，没有执行。" : "The preference changed or is unavailable. Nothing was done.")
            }
            return .preview(pending.value)
        case .local(let turn):
            switch turn {
            case .lookup(let query) where !query.isEmpty:
                semantic = true
                topic = query
            case .preference: preference = true
            default: break
            }
        case .understand:
            if localOnly && Self.actionRequest(words) && MemoResponse.requiresPreference(words) { return .ignored }
            let personal = Self.matches(Self.personal, words)
            let followUp = prior?.personal == true
            let decision: DiveDecision?
            if followUp {
                decision = .memory(MemoVoiceIntent.query(prior?.question ?? ""))
            } else {
                decision = try await models.decide(words, prior?.question)
            }
            try check()
            switch decision {
            case .memory(let expansion): terms = expansion
            case .phone where !personal && !followUp:
                // No generated text is executed. Only an explicit owner
                // instruction can be passed to the phone controller.
                guard !localOnly || typed else { return .ignored }
                return Self.actionRequest(words) ? .phone : .speech(clarify)
            case .chat where !personal && !followUp:
                if let text = try await models.chat(words, prior?.personal == false ? prior?.question : nil) {
                    try check()
                    last = (words, false, now())
                    return .conversation(text)
                }
                return .speech(clarify)
            case nil where !personal && !followUp:
                return .speech(zh ? "本机对话模型暂不可用。" : "Local conversation is unavailable.")
            case .clarify where !personal && !followUp: return .speech(clarify)
            default: break
            }
            semantic = true
        }

        let reader = semantic ? evidence.reader(question: words, prior: prior?.personal == true ? prior?.question : nil,
                                                expansion: terms, topic: topic, read: models.read) : nil
        let response = await memory.respond(to: words, reader: reader)
        try check()
        guard let response else { return .speech(unavailable) }
        if semantic, case .matched = memory.status { last = (words, true, now()) }
        else if !semantic { last = nil }
        if preference, response.continueTask, !localOnly {
            if let value = response.preference, memory.allowsHints, memory.enabled {
                choice = (words, value, now())
                return .speech(value.offer(zh: zh))
            }
            if !MemoResponse.requiresPreference(words), memory.enabled, memory.status == .missing {
                return .phone
            }
        }
        return .speech(response.speech)
    }

    private static func actionRequest(_ text: String) -> Bool {
        text.range(of: #"屏幕|[页頁]面|[点點][击擊]|[应應]用|帮我|幫我|把.+[发發]给|[导導]航|[选選]中|[预預][订訂]|\b(?:screen|app|button|page|navigate|book|order|tap|find|show|call|message)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}

extension MemoResponse.Preference {
    private var chinese: String {
        switch self {
        case .window: "靠窗座位"
        case .aisle: "过道座位"
        case .hotOatNoSyrup: "热燕麦奶拿铁，不加糖浆"
        case .oat: "燕麦拿铁"
        case .latte: "拿铁"
        case .espresso: "意式浓缩"
        case .americano: "美式咖啡"
        case .cappuccino: "卡布奇诺"
        }
    }

    func offer(zh: Bool) -> String {
        zh ? "根据偏好，让 Skydive 在当前页面预选\(chinese)，不提交。说“确认预选”或“取消预选”。" :
            "Have Skydive preview \(rawValue) on this page without submitting? Say confirm preview or cancel preview."
    }

    /// The confirmed command is a closed set of app-defined previews. No
    /// model-generated text, memory body or credential can enter this channel.
    var preview: String {
        "Preview \(rawValue) on the current screen only. Stop before submitting, booking, ordering or paying."
    }
}
