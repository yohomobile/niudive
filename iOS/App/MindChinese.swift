import Foundation

/// Requests in Chinese, and the words on Chinese screens. The English rules
/// stand as they are: everything here first checks that the words are Chinese,
/// and says nothing about anything else.
///
/// Chinese has no spaces and no word edges, so words are found by what a text
/// contains, never inside the English patterns. Where it isn't clear, the
/// answer is the slower one: the picture, and a question to the owner.
enum MindChinese {
    // MARK: What is Chinese

    static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2EBEF, 0x30000...0x3134F: true
        default: false
        }
    }
    /// How many Chinese characters it has.
    static func han(_ text: some StringProtocol) -> Int { text.unicodeScalars.count(where: isHan) }
    /// At least as many Chinese characters as words in Latin letters: "打开Wi-Fi设置" is Chinese, "Open Bluetooth" isn't.
    static func isChinese(_ text: String) -> Bool {
        let chars = han(text)
        guard chars > 0 else { return false }
        return chars >= text.split { !($0.isASCII && $0.isLetter) }.count
    }

    /// Full-width letters and signs as half-width, traditional characters as
    /// simplified. Only to compare: what is shown and told keeps its own form.
    static func fold(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0xFF01...0xFF5E).contains(scalar.value), let half = Unicode.Scalar(scalar.value - 0xFEE0) { scalars.append(half) } else if scalar.value == 0x3000 { scalars.append(" ") } else { scalars.append(scalar) }
        }
        let half = String(scalars)
        guard han(half) > 0 else { return half }
        return half.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? half
    }
    /// Folded, in small letters, without spaces and signs.
    static func compact(_ text: String) -> String { String(fold(text).lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// Without "好的，", "请帮我" in front and "一下吧", "吗" at the end.
    static func core(_ text: String) -> String {
        var rest = fold(text).trimmingCharacters(in: .whitespacesAndNewlines)
        rest = rest.replacingOccurrences(of: lead, with: "", options: [.regularExpression, .caseInsensitive])
        rest = rest.replacingOccurrences(of: tail, with: "", options: .regularExpression)
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static let lead = "^(?:[\\s，,。.!！、~～]+|(?:好的|好吧|好啊|好|嗯+|哦|噢|喔|行|OK|okay|喂|嘿|那么)[\\s，,。.!！、~～]+|请你|请|麻烦你|麻烦|帮我|帮忙|给我|能不能|能否|可不可以|可以|能|你|我想要|我想|我要|现在|马上)+"
    private static let tail = "(?:[\\s，,。.!！?？~～]|一下吧|一下|吧|呀|啊|哦|嘛|呢|啦|好吗|好不好|可以吗|行吗|行不行|谢谢你|谢谢|吗)+$"
    private static func has(_ text: String, _ words: [String]) -> Bool { words.contains { text.contains($0) } }
    /// Any of these words, in English, as whole words.
    private static func english(_ words: String, _ text: String) -> Bool { text.range(of: "\\b(\(words))\\b", options: [.regularExpression, .caseInsensitive]) != nil }

    // MARK: What a request is

    /// Whole sentences that stop what is going on. "点击取消" is a request, "取消" alone stops.
    static func stops(_ words: String) -> Bool {
        guard isChinese(words) else { return false }
        let parts = fold(words).split { "，,。.!！?？;；、 ".contains($0) }.map { String($0).replacingOccurrences(of: "(?:吧|啊|呀|嘛|哦)+$", with: "", options: .regularExpression) }.filter { !$0.isEmpty }
        // "点击蓝牙，不对，停" is taken back.
        guard let last = parts.last else { return false }
        return halts.contains(last)
    }
    private static let halts: Set<String> = ["停", "停下", "停止", "停下来", "停一下", "停停", "快停", "别点了", "别弄了", "别做了", "别动", "不要了", "算了", "不用了", "取消", "住手", "不要点了", "先别弄了"]

    /// Said while it is at work: a request, a question or a correction, not
    /// talk in the room. In a call every sentence used to end what was going on.
    static func meant(_ words: String) -> Bool {
        guard isChinese(words) else { return false }
        let text = fold(words), start = core(words)
        return asks(words) || has(text, fixes) || has(text, deeds) || starts.contains { start.hasPrefix($0) }
    }
    private static let fixes = ["不是", "不对", "错了", "换一个", "重来", "重新"]
    private static let deeds = ["点击", "点一下", "点开", "点进", "点按", "轻点", "按一下", "按下", "打开", "关闭", "关掉", "关上", "开启", "启用", "禁用", "停用", "返回", "回到", "退出", "进入", "前往", "往下", "往上", "向下", "向上", "滚动", "搜索", "搜一下", "查一下", "查查", "查询", "查看", "找一下", "帮我找", "输入", "打字", "发送", "发给", "发个", "发消息", "发信息", "删除", "删掉", "播放", "暂停", "继续", "选择", "选中", "切换", "调高", "调低", "调大", "调小", "拍照", "截图", "录音", "录屏", "打电话", "拨打", "告诉我", "帮我", "给我", "请", "设置", "看看", "看一下", "读一下", "念一下"]
    /// One character in front is enough for these. "开心" and "回来" are talk.
    private static let starts = ["点", "按", "搜", "查", "找", "翻", "选", "把"]

    /// "蓝牙开着吗？" and "现在几点" want an answer. "能帮我打开蓝牙吗" wants a deed.
    static func asks(_ request: String) -> Bool {
        guard isChinese(request) else { return false }
        let text = fold(request).trimmingCharacters(in: .whitespacesAndNewlines), start = core(request)
        if actions.contains(where: start.hasPrefix), text.range(of: "(?:了吗|了没|了没有|没有)[?？\\s]*$", options: .regularExpression) == nil { return false }
        return text.range(of: "(?:吗|嘛|呢)?[?？]+$|(?:吗|嘛|呢)$", options: .regularExpression) != nil || has(text, questions)
    }
    private static let questions = ["什么", "多少", "几点", "几个", "几号", "几度", "几岁", "怎么", "怎样", "如何", "是否", "是不是", "有没有", "开着吗", "哪个", "哪些", "哪里", "哪儿", "谁", "为什么", "告诉我", "读一下", "念一下", "读给我", "念给我"]
    /// Words a request for one tap, one switch or one page begins with.
    private static let taps = ["点击", "点按", "轻点", "轻触", "点一下", "点开", "点进", "按一下", "选择", "选中", "触摸", "点", "按"]
    private static let actions = taps + ["打开", "关闭", "关掉", "关上", "开启", "启用", "禁用", "停用", "进入", "前往", "去", "跳到", "转到", "切换", "返回", "回到", "把"]

    /// It wants more than one thing.
    static func several(_ request: String) -> Bool {
        isChinese(request) && has(fold(request), ["然后", "接着", "之后", "以后", "再", "并且", "并", "和", "以及", "还有", "顺便", "如果", "直到", "每", "所有", "全部", "都", "先"])
    }
    /// "不要打开蓝牙", "别点": not what it says.
    static func negated(_ request: String) -> Bool { has(fold(request), ["不要", "别", "不用", "不必", "不想", "不是"]) }

    /// What a request about one switch wants of it. Nil if it says neither,
    /// wants more, or names a page: "打开蓝牙设置" opens one.
    static func wants(_ request: String) -> Bool? {
        guard isChinese(request), !several(request), !negated(request), !asks(request) else { return nil }
        let text = core(request)
        guard text.range(of: "(?:设置|设定|页面|界面)$", options: .regularExpression) == nil else { return nil }
        let on = has(text, ["打开", "开启", "启用", "开一下", "激活", "开开"]), off = has(text, ["关闭", "关掉", "关上", "关了", "禁用", "停用", "关一下"])
        return on == off ? nil : on
    }

    /// A Chinese name was said in full: two characters are enough. "设置" and
    /// "返回" name a place, like "Settings" and "Back". Nil when the name isn't Chinese.
    static func said(_ label: String, in request: String) -> Bool? {
        let folded = fold(label)
        guard han(folded) > 0 else { return nil }
        let name = compact(folded.split(separator: ",").first.map(String.init) ?? folded), all = compact(request)
        guard name.count >= 2, !small.contains(name), let found = all.range(of: name) else { return false }
        // "不要点蓝牙".
        return !has(String(all[..<found.lowerBound].suffix(3)), ["不要", "别", "不用", "不是"])
    }
    private static let small: Set<String> = ["设置", "设定", "返回", "页面", "界面", "屏幕", "主页", "打开", "关闭", "点击"]

    /// "进入辅助功能里的缩放" is over once both were tapped. "打开蓝牙" usually
    /// means to turn it on, so "打开" counts only with "设置", "页面" or "里的".
    /// Nil when the request isn't Chinese.
    static func arrived(_ request: String, _ places: [String]) -> Bool? {
        guard isChinese(request) else { return nil }
        let text = core(request)
        guard let verb = ["进入", "前往", "跳到", "转到", "切换到", "带我去", "去", "到", "打开", "显示"].first(where: text.hasPrefix) else { return false }
        var rest = String(text.dropFirst(verb.count)).replacingOccurrences(of: "^一下", with: "", options: .regularExpression)
        let plain = ["打开", "显示"].contains(verb)
        if plain, rest.range(of: "(?:设置|设定|页面|页|界面)$", options: .regularExpression) == nil, !has(rest, ["里的", "中的", "里面的"]) { return false }
        rest = rest.replacingOccurrences(of: "(?:的)?(?:设置|设定)?(?:页面|页|界面)?$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^(?:手机|iPhone)?的?(?:设置|设定)(?:里面|里|中)?的?", with: "", options: [.regularExpression, .caseInsensitive])
        // Not at a lone "中": "控制中心" is one name.
        let wanted = rest.components(separatedBy: CharacterSet(charactersIn: ">→")).flatMap { $0.replacingOccurrences(of: "里面的|里的|中的|里面|里|的", with: "\u{1}", options: .regularExpression).split(separator: "\u{1}") }.map { compact(String($0)) }.filter { !$0.isEmpty }
        guard !wanted.isEmpty, wanted.allSatisfy({ $0.count >= 2 }) else { return false }
        let been = places.map(compact)
        return wanted.allSatisfy { one in been.contains { $0.contains(one) } }
    }

    // MARK: Without the model

    /// "点击完成" and "打开蓝牙设置": one tap or one page of Settings, nothing
    /// else. Nil for all that needs eyes, a yes, or more than one step.
    static func read(_ words: String, calculator: Bool) -> Direct? {
        guard isChinese(words), !sensitive(words), !several(words), !negated(words), !asks(words) else { return nil }
        let text = core(words)
        guard !text.isEmpty, text.count < 40 else { return nil }
        if let page = page(text) { return .page(page.0, page.1) }
        guard let verb = taps.first(where: text.hasPrefix) else { return nil }
        var name = String(text.dropFirst(verb.count)).replacingOccurrences(of: "^一下", with: "", options: .regularExpression)
        // "按下确定" presses "确定". "点下一步" taps "下一步".
        if ["点", "按"].contains(verb), name.hasPrefix("下"), !name.hasPrefix("下一") { name.removeFirst() }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’「」『』《》【】"))
        name = name.replacingOccurrences(of: "的?(?:按钮|按键|选项|链接|图标|标签页|标签|键|那一项|这一项|一项)$", with: "", options: .regularExpression)
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’「」『』《》【】"))
        // "点这个", "点第二个", "点下一个", "点上面的", "点三次" and a switch need eyes. "下一步" is a button.
        guard (1...16).contains(name.count), !has(name, ["这", "那", "它", "第", "下一个", "上一个", "最后", "上面", "下面", "左边", "右边", "旁边", "左上", "右上", "左下", "右下", "里的", "中的", "开关"]),
              name.range(of: "[0-9一二两三四五六七八九十几]\\s*(?:次|遍|下)$", options: .regularExpression) == nil else { return nil }
        let letters = name.filter { $0.isLetter || $0.isNumber }, chars = han(letters)
        guard chars >= 2 || chars == 0 && !letters.isEmpty else { return nil }
        if calculator {
            let keys = name.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "等于", with: "=").replacingOccurrences(of: "加", with: "+").replacingOccurrences(of: "减", with: "-").replacingOccurrences(of: "乘", with: "*").replacingOccurrences(of: "除", with: "/")
            if !keys.isEmpty, keys.allSatisfy({ "0123456789.+-*/%=".contains($0) }) { return .keys(keys) }
        }
        return .tap(name)
    }
    /// "点击通用，然后点击关于本机": each part as its own request, or nil if one
    /// of them needs the model. A part without a way has English words that `PhoneMove.instant` reads.
    static func chain(_ words: String, calculator: Bool) -> [(words: String, way: Direct?)]? {
        guard isChinese(words), !sensitive(words), !negated(words) else { return nil }
        let marked = core(words).replacingOccurrences(of: "\\s*[，,。;；、]?\\s*(?:然后再|然后|接着|之后再|之后|再|并且|并|和)\\s*|\\s*[，,。;；、]\\s*", with: "\u{1}", options: .regularExpression)
        let parts = marked.split(separator: "\u{1}").map { core(String($0)) }.filter { !$0.isEmpty }
        guard (2...5).contains(parts.count) else { return nil }
        var found = [(words: String, way: Direct?)]()
        for part in parts {
            var part = part
            // "点击A和B" taps both.
            if case .tap = found.last?.way, !actions.contains(where: part.hasPrefix) { part = "点击" + part }
            if let way = read(part, calculator: calculator) { found.append((part, way)); continue }
            guard let moved = move(part) else { return nil }
            found.append((moved, nil))
        }
        return found
    }
    /// Home, back and scrolling, in the words of `PhoneMove.instant`. "上滑" is
    /// left out: a finger moving up, or the page.
    private static func move(_ part: String) -> String? {
        switch compact(part) {
        case "回到主屏幕", "回主屏幕", "返回主屏幕", "回到主屏幕界面", "回到桌面", "回桌面", "返回桌面": "go home"
        case "返回", "返回上一页", "返回上一级", "后退", "回到上一页", "上一页": "go back"
        case "往下翻", "向下翻", "往下滚", "往下滚动", "向下滚动", "翻到下面": "scroll down"
        case "往上翻", "向上翻", "往上滚", "往上滚动", "向上滚动", "翻到上面": "scroll up"
        default: nil
        }
    }

    /// A page of Settings named in Chinese, as `PhoneSetting.page` knows it.
    /// "打开蓝牙" is left alone: it usually means to turn it on.
    private static func page(_ text: String) -> (String, String)? {
        let go = "(?:打开|进入|去|到|前往|跳到|转到|切换到|带我去|显示|看看|看一下)(?:一下)?"
        let shapes = ["^\(go)(?:手机|iPhone)?的?(?:设置|设定)(?:里面|里|中)?的?(.+?)的?(?:设置|设定)?(?:页面|页|界面)?$", "^\(go)(.+?)的?(?:设置|设定)(?:页面|页|界面)?$", "^\(go)(.+?)的?(?:页面|界面)$"]
        if text.range(of: "^(?:检查|查看|看看)(?:一下)?(?:有没有)?(?:软件)?更新$", options: .regularExpression) != nil { return PhoneSetting.page("open the software update settings") }
        for shape in shapes {
            guard let name = OwnerWords.match(shape, text), let key = pages[compact(name)] else { continue }
            return PhoneSetting.page("open the \(key) settings")
        }
        return nil
    }
    private static let pages: [String: String] = [
        "蓝牙": "bluetooth", "无线局域网": "wifi", "无线网络": "wifi", "无线网": "wifi", "wifi": "wifi", "wlan": "wifi", "电池": "battery",
        "显示与亮度": "display", "显示和亮度": "display", "亮度": "display", "显示": "display", "声音与触感": "sounds", "声音": "sounds",
        "通知": "notifications", "蜂窝网络": "cellular", "蜂窝数据": "cellular", "移动数据": "cellular", "移动网络": "cellular", "个人热点": "hotspot", "热点": "hotspot",
        "通用": "general", "专注模式": "focus", "勿扰模式": "focus", "专注": "focus", "iphone储存空间": "storage", "iphone存储空间": "storage", "储存空间": "storage", "存储空间": "storage",
        "软件更新": "software update", "关于本机": "about", "辅助功能": "accessibility", "无障碍": "accessibility", "定位服务": "location", "定位": "location",
        "墙纸": "wallpaper", "壁纸": "wallpaper", "控制中心": "control center", "siri": "siri",
    ]

    /// "东京的天气怎么样" and "iPhone 18多少钱" on the Home Screen or in Safari:
    /// the results usually say it. Nil for the page in front or more than one thing.
    static func lookup(_ words: String, browser: Bool) -> String? {
        guard isChinese(words), !several(words) else { return nil }
        var rest = core(words).replacingOccurrences(of: "^(?:打开Safari(?:浏览器)?|在Safari(?:浏览器)?(?:里|中|上)?|用Safari(?:浏览器)?)[\\s，,]*", with: "", options: [.regularExpression, .caseInsensitive])
        rest = core(rest)
        guard !rest.isEmpty, !has(rest, ["这", "那", "它", "页面", "链接", "按钮", "标签", "菜单", "我的", "屏幕"]) else { return nil }
        let verbs = "(?:帮我查|查一下|查查|查询|查|搜一下|搜索|搜|看看|看一下|告诉我|上网查|在网上查|在网上搜|问一下)"
        if let thing = OwnerWords.match("^\(verbs)?(.+?)(?:是)?多少钱(?:一个|一台|一部)?$", rest) { return results(thing + " 价格") }
        if browser, let thing = OwnerWords.match("^(?:搜索|搜一下|搜|查一下|查查|查询|百度一下|谷歌一下|上网查|在网上搜|在网上查)(.+)$", rest) { return results(thing) }
        guard let thing = OwnerWords.match("^\(verbs)?(.+?)(?:怎么样|如何|是多少|是什么|是几点|多少|几度|是)?$", rest),
              has(thing, ["天气", "气温", "温度", "天气预报", "价格", "价钱", "售价", "汇率", "地址", "电话号码", "营业时间", "开门时间", "发布日期", "上市时间", "发售时间", "比分", "人口"]) else { return nil }
        return results(thing)
    }
    /// `WebPlace.results` leaves Chinese characters as they are, and iOS takes only ASCII addresses.
    static func results(_ query: String) -> String? {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let escaped = query.addingPercentEncoding(withAllowedCharacters: ascii), escaped.utf8.count <= 400 else { return nil }
        return "https://www.google.com/search?q=" + escaped
    }
    private static let ascii = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    /// The controls named by iOS may answer a Chinese request in half a second:
    /// only one that clearly asks for a tap, a switch or a page, without money,
    /// deleting or sending in it, and no question.
    static func picks(_ words: String) -> Bool {
        guard isChinese(words), !sensitive(words), !negated(words), !asks(words) else { return false }
        let text = core(words)
        return text.count <= 30 && actions.contains(where: text.hasPrefix)
    }

    // MARK: Asking first

    /// Money always needs a yes, whoever named it. "支付宝" is an app and "订阅号" a list, so they are no reason.
    static func costs(_ name: String) -> Bool {
        var text = fold(name)
        for app in ["支付宝", "支付寶", "订阅号", "訂閱號"] { text = text.replacingOccurrences(of: app, with: "") }
        return has(text, money) || text.range(of: "[¥￥]\\s*\\d|\\d\\s*元(?!素)", options: .regularExpression) != nil
    }
    /// Both forms, so that a missing transform can't let one through.
    private static let money = ["支付", "付款", "付费", "购买", "下单", "提交订单", "转账", "转帐", "充值", "订阅", "开通", "结算", "买单", "红包", "确认收货", "续费", "打赏", "捐款", "捐赠", "提现", "还款", "缴费", "抢购", "拼单", "打款", "汇款",
                                "付費", "購買", "下單", "提交訂單", "轉賬", "轉帳", "訂閱", "開通", "結算", "買單", "紅包", "確認收貨", "續費", "打賞", "捐贈", "提現", "還款", "繳費", "搶購", "拼單", "匯款"]
    private static let erase = ["删除", "移除", "清除", "清空", "抹掉", "抹除", "还原", "重置", "退出登录", "登出", "注销", "卸载", "解绑", "解除绑定", "刪除", "還原", "重設", "退出登錄", "註銷", "卸載", "解綁"]
    private static let erased = ["删", "刪", "移除", "清除", "清空", "清理", "抹", "还原", "還原", "重置", "重設", "去掉", "扔", "退出", "登出", "注销", "註銷", "卸载", "卸載", "解绑", "解綁"]
    private static let post = ["发送", "发布", "发表", "发出", "分享", "转发", "拨打", "呼叫", "评论", "回复", "邀请", "發送", "發布", "發表", "發出", "轉發", "撥打", "評論", "回覆", "邀請"]
    private static let posted = ["发", "發", "告诉", "告訴", "回复", "回覆", "回个", "回一下", "回他", "回她", "说", "說", "分享", "转发", "轉發", "打电话", "打給", "打给", "拨", "撥", "呼叫", "评论", "評論", "写", "寫", "邀请", "邀請", "问他", "问她", "问一下", "问问", "留言", "通知他", "通知她"]
    /// Money, deleting or sending, which the quick ways leave to the model and its question.
    static func sensitive(_ words: String) -> Bool { costs(words) || has(fold(words), erase + erased + post) }

    /// What to ask the owner first, after the English rules found nothing. Its
    /// own sentence may name a Chinese button. Money always needs a yes.
    /// Deleting and sending only when the owner's own words didn't ask for it:
    /// what was asked before "Now I say:" is no permission.
    static func question(_ say: String, for request: String) -> String? {
        let own = request.range(of: "Now I say: ", options: .backwards).map { String(request[$0.upperBound...]) } ?? request
        let words = fold(say), asked = fold(own)
        if costs(say) { return say }
        if has(words, erase), !has(asked, erased), !english("delete|erase|remove|clear|reset|trash|cancel|get rid|sign out|log out", own) { return say }
        if has(words, post) {
            // "玛雅写了什么？" is no permission to write.
            let reads = asks(own) || own.range(of: "^\\s*(看看|看一下|查看|读|念|显示|检查)", options: .regularExpression) != nil
                || own.range(of: "^(what|who|when|where|which|did|does|is|are|has|read|show|check|look)\\b", options: [.regularExpression, .caseInsensitive]) != nil
            let mentioned = has(asked, posted) || english("send|text|message|tell|reply|answer|email|mail|post|publish|call|ring|share|ask|write|invite|facetime|say|let|dictate|comment", own)
            if reads || !mentioned { return say }
        }
        return nil
    }
}
