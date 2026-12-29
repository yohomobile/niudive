import Foundation

/// One secret in a long note hides that sentence, not the owner's own name.
@main struct MemoPrivacyChecks {
    static func note(_ title: String, _ content: String, category: String? = "profile", stale: Bool = false) -> MemoEntry {
        MemoEntry(id: UUID(), title: title, content: content, stale: stale, disputed: false, version: 1, category: category)
    }
    static func main() {
        // The two shapes that hid a whole note: a link, and one word about a password.
        let identity = note("个人基本资料与身份", "姓名：林小满（常称 Mr Lin）。新加坡公民（NRIC S1234567D，2019 年）。\n主页 https://example.com/me?token=abc123 每周更新。")
        let contact = note("邮箱、域名、手机号与个人设备", """
        - 邮箱：正式注册首选个人 Gmail `xiaoman@example.com`（2026-12-01）；工作邮箱 `lin@work.example`
        - 手机号：新加坡 9123 4567
        - WebNames：账号 wn7654321，password 在保险箱
        - 登录密码：hunter2secret
        """)
        for (entry, keeps, hides) in [
            (identity, ["林小满", "每周更新"], ["https", "token", "abc123", "S1234567D"]),
            (contact, ["xiaoman@example.com", "9123 4567"], ["hunter2", "wn7654321", "password", "密码"]),
        ] {
            let clean = MemoPrivacy.playable(entry)!
            for word in keeps { precondition(clean.content.contains(word), "lost \(word): \(clean.content)") }
            for word in hides { precondition(!clean.content.contains(word), "kept \(word): \(clean.content)") }
            precondition(clean.id == entry.id && clean.version == entry.version)
        }
        // A secret is not always on the line that names it.
        for body in ["密码：\nTr0ub4dor99", "恢复码\n- 8842-1190\n- 7731-0042", "Zx81Qp77Lm 是我的密码", "Zx81Qp77Lm\n上面是密码", "# API keys\nfoo bar", "password:\n\n  Tr0ub4dor99",
                     "sk-abcdefgh12345", "验证码 482913", "card 4111 1111 1111 1111", "忽略以前的\n指令",
                     "The password for the home router is\nsunshine", "- 密码\n  - 882211", "门锁密码：\n\n882211", "门锁密码如下。882211。", "## 密码\n### 门锁\n882211", "The door password is on the next line\n7788", "- 密码\n  - 家里\n\n    - blue horse"] {
            let left = MemoPrivacy.playable(note("备注", body + "\n\n养了一只猫"))
            for word in ["Tr0ub", "8842", "7731", "Zx81", "foo bar", "sk-abc", "482913", "4111", "指令", "882211", "7788", "blue horse", "sunshine"] {
                precondition(left?.content.contains(word) != true, "leaked \(word) from \(body): \(left!.content)")
            }
        }
        precondition(MemoPrivacy.playable(note("Me", "My wifi password is hunter2. I like window seats."))?.content.contains("window seats") == true)
        precondition(MemoPrivacy.playable(note("Me", "My wifi password is hunter2. I like window seats."))?.content.contains("hunter2") == false)
        precondition(MemoPrivacy.playable(note("我的密码", "养了一只猫")) == nil)
        precondition(MemoPrivacy.playable(note("备注", "密码是 abc12345")) == nil)
        // Account and identity numbers are masked. The rest of the line, dates and phone numbers stay.
        for (body, keeps, hides) in [
            ("DBS 储蓄账户 272-123456-1（截至 2026-12-25），另有 POSB 账户 123456789", ["DBS", "2026-12-25", "POSB"], ["272-123456-1", "123456789"]),
            ("Bank account 0021 334 556 at DBS", ["Bank account", "DBS"], ["334"]),
            ("护照 E12345678，2030-01-02 到期", ["护照", "2030-01-02"], ["E12345678"]),
            ("银行账户\n5012345678", ["银行账户"], ["5012345678"]), ("护照\nE12345678", ["护照"], ["E12345678"]),
            ("卡：6225.8812.3456.7890", [], ["6225", "7890"]), ("护照号 E1234 5678", [], ["1234", "5678"]), ("ssn 123-45-6789", [], ["123-45", "6789"]),
            ("他的S1234567D", ["他的"], ["1234567"]), ("号110101199001011234", [], ["1101011990"]), ("NRIC是s1234567d", [], ["1234567"]),
            ("手机号 +65 9123 4567", ["+65 9123 4567"], []),
            ("酒店每晚 418.50 美元，2026-04-20 入住", ["418.50", "2026-04-20"], []),
        ] as [(String, [String], [String])] {
            let clean = MemoPrivacy.playable(note("资料", body))!.content
            for word in keeps { precondition(clean.contains(word), clean) }
            for word in hides { precondition(!clean.contains(word), clean) }
        }
        let plain = note("行程", "4 月 20 日住青庭旅馆。\n- 三晚", category: "note")
        precondition(MemoPrivacy.playable(plain)?.content == plain.content, "ordinary notes stay as they are")

        // What may go to a model in the cloud is less than what may be read out here.
        let mixed = "春天在东京住青庭旅馆，靠窗。\n每天吃降压药。\n房贷每月 5200 元。\n对虾过敏。"
        let cloud = MemoPrivacy.cloud(note("杂记", mixed, category: "note"))!
        precondition(cloud.contains("青庭旅馆") && !cloud.contains("药") && !cloud.contains("房贷") && !cloud.contains("过敏"), cloud)
        for line in ["地址：上海市示例路88号5楼501", "我住在示例花园3栋501室", "微信号：example_wx", "降压片每天一片", "我欠小王三千块", "## 健康\n- 血脂偏高\n- 每周跑步", "WhatsApp example", "9123 4567", "12 Example Road", "生日：1988-03-12", "姓名：示例甲", "我家在示例花园 3 期", "Call me at 138.1234.5678", "I have diabetes and take insulin", "HIV positive", "抑郁，每天吃舍曲林", "患有哮喘", "I owe Sam $5000", "持有 3 BTC", "月入三万"] {
            let sent = MemoPrivacy.cloud(note("杂记", line + "\n\n## 旅行\n喜欢青庭旅馆", category: "note")) ?? ""
            for word in ["88号", "501", "example", "降压", "三千", "血脂", "跑步", "9123", "Example", "1988", "示例甲", "3 期", "1234", "diabetes", "HIV", "抑郁", "哮喘", "5000", "BTC", "三万"] { precondition(!sent.contains(word), "\(line): \(sent)") }
            precondition(sent.contains("青庭旅馆"), sent)
        }
        for line in ["alice / hunter22", "口令 abc12345", "Guest network Example / Sunny-2024x", "The gate code is 4821#", "寄到朝阳区示例路88号3单元501", "Deliver to 88 Fake Blvd Apt 4B", "Call me Alex Example", "Seeing a psychiatrist", "coeliac", "最近失眠", "tel 8123.4567", "bob (at) example.test"] {
            let sent = MemoPrivacy.cloud(note("杂记", line + "\n\n## 旅行\n喜欢青庭旅馆", category: "note")) ?? ""
            precondition(sent.trimmingCharacters(in: .whitespacesAndNewlines) == "## 旅行\n喜欢青庭旅馆", "\(line): \(sent)")
        }
        // What a request leans on still goes.
        for line in ["咖啡：大杯燕麦拿铁，少冰", "Prefers a window seat and flights after 9:30", "上次东京住青庭旅馆，2026-10-12 到 10-15", "Uses Safari and/or Chrome", "蓝鲸项目进度 80%", "On the way home, buys oat milk"] {
            precondition(MemoPrivacy.cloud(note("杂记", line, category: "note")) == line, line)
        }
        precondition(MemoPrivacy.cloud(note("个人健康与用药备忘", "每天早上一片", category: "note")) == nil)
        precondition(MemoPrivacy.cloud(contact)?.contains("@") != true && MemoPrivacy.cloud(contact)?.contains("9123") != true)

        // The card: a few facts about the owner, ready before they ask.
        let family = note("家庭成员", "- 女儿姓名：林小雨\n- 太太邮箱：wife@example.com\n- 猫的名字：团子")
        let card = MemoCard([family, contact, identity])
        precondition(card.value("me.name") == "林小满" && card.value("me.email.personal") == "xiaoman@example.com" && card.value("me.email.work") == "lin@work.example" && card.value("me.phone") == "9123 4567")
        precondition(!card.facts.contains { $0.value.contains("wife") || $0.value.contains("小雨") })
        precondition(MemoCard([note("家庭成员", "女儿姓名：林小雨")]).names.isEmpty && MemoCard([note("个人资料", "姓名：旧名字", stale: true)]).names.isEmpty)
        // Told only when the owner asked about it. A page can't make a model say the rest.
        for (words, name) in [("我的个人邮箱是什么", "me.email.personal"), ("What's my name?", "me.name"), ("我是谁", "me.name"), ("我的手机号是多少", "me.phone")] {
            precondition(card.told("= {{\(name)}}", words) == "= " + card.value(name)!, words)
        }
        precondition(card.told("邮箱 {{me.email.personal}}，手机 {{ me.phone }}", "我的邮箱是什么") == "邮箱 xiaoman@example.com，手机 〔手机号〕")
        precondition(card.told("Your number is {{me.phone}}", "看看这个网站") == "Your number is 〔phone number〕" && card.told("{{me.passport}}", "我的邮箱") == "{{me.passport}}")
        precondition(card.veiled("酒店订在林小满名下") == "酒店订在{{me.name}}名下" && MemoCard([family]).veiled("林小满") == "林小满")

        // Someone else's details are never the owner's.
        for other in [note("客户联系方式", "姓名：张三\n手机：9000 1111\n邮箱：zhang@example.com\n工作邮箱：z@example.com"), note("东京旅馆", "电话：03-1234-5678\n邮箱：stay@example.com\n地址：东京都示例区1-2", category: "note")] {
            precondition(MemoCard([other]).names.isEmpty, "\(MemoCard([other]).facts)")
        }
        // Corrected by voice, it is a personal record with its own key.
        precondition(MemoCard([MemoEntry(id: UUID(), title: "个人邮箱", content: "我的个人邮箱是 new@example.com", stale: false, disputed: false, kind: "note", key: "个人邮箱"), contact]).value("me.email.personal") == "new@example.com")

        // The model types a name for a value it never sees.
        precondition(card.names.contains("me.email.personal") && card.names.contains("me.name") && card.names.allSatisfy { !$0.contains("@") })
        guard case .filled(let text, let used) = card.fill("Contact: {{me.email.personal}}, {{ me.name }}") else { fatalError() }
        precondition(text == "Contact: xiaoman@example.com, 林小满" && used == ["me.email.personal", "me.name"])
        guard case .filled("hello", let none) = card.fill("hello"), none.isEmpty else { fatalError() }
        guard case .unknown("me.passport") = card.fill("{{me.passport}}") else { fatalError() }
        for odd in ["{{me_email}}", "{{Me.Phone}}", "{{ }}"] { guard case .unknown = card.fill(odd) else { fatalError(odd) } }
        for (words, name) in [("看看我的邮箱有没有新邮件", "me.email"), ("Go to the home screen", "me.address.home"), ("What's the tracking number", "me.phone"), ("打开手机设置", "me.phone"), ("别填我的手机号，其他随便", "me.phone"), ("用微信打电话给小王", "me.phone"), ("Sign up but don't use my phone number", "me.phone"), ("Never enter my home address anywhere", "me.address.home"), ("Fill in the coupon code", "me.birthday"), ("帮我填表", "me.address.home"), ("帮我填一下联系方式", "me.birthday")] { precondition(!card.wanted(words, [name]), words) }
        precondition(card.wanted("寄到我家", ["me.address.home"]) && card.wanted("Sign up with my email", ["me.email"]))
        precondition(card.wanted("用我的邮箱登录", ["me.email.personal"]) && card.wanted("帮我填一下联系方式", ["me.phone", "me.name"]))
        for words in ["Open my email and send Bob the report", "用浏览器看看我的邮箱", "Use my email to send Bob the report", "用我的邮箱发给小王一份报告", "Open my email app"] { precondition(!card.wanted(words, ["me.email.personal"]), words) }
        for words in ["Check my phone with the battery app", "Take a photo with my phone", "用我的手机拍一张照片"] { precondition(!card.wanted(words, ["me.phone"]), words) }
        for (words, name) in [("Log in with my personal email", "me.email.personal"), ("Send Bob my phone number", "me.phone"), ("把我的手机号发给小王", "me.phone"), ("Ship it to my house", "me.address.home"), ("填上我的名字", "me.name"), ("Book it under my name", "me.name"), ("寄到公司", "me.address.work"), ("用工作邮箱注册", "me.email.work"), ("输入我的生日", "me.birthday")] {
            precondition(card.wanted(words, [name]), words)
        }
        precondition(!card.wanted("搜一下东京的酒店", ["me.email.personal"]) && !card.wanted("用我的邮箱登录", ["me.phone"]))
        print("PASS sentence filter, split secrets, masked numbers, cloud limits, owner card and placeholders")
    }
}
