import CoreGraphics
import CoreText
import Foundation

/// The gate in front of anything that spends money, on drawn pages.
@main @MainActor struct SpendChecks {
    static func page(_ lines: [(String, Double, Double)]) -> CGImage {
        let w = 1206.0, h = 2622.0
        let c = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (text, x, y) in lines {
            let zh = text.unicodeScalars.contains { $0.value > 0x3000 }
            let font = CTFontCreateWithName((zh ? "PingFangSC-Regular" : "Helvetica") as CFString, 50, nil)
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary)!)
            c.textPosition = CGPoint(x: x * w - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: h * (1 - y) - 17)
            CTLineDraw(line, c)
        }
        return c.makeImage()!
    }
    static func main() async {
        for text in ["支付", "去支付", "立即支付 ¥418.50", "提交订单", "確認付款", "确认订单", "同意并支付", "微信支付", "确认转账", "滑动支付", "Pay", "Pay $120.00", "Pay now", "Place your order", "Buy now", "Confirm booking", "Complete purchase", "Confirm and pay", "Pay with Apple Pay"] { precondition(SpendWords.kind(text) == .sure, text) }
        for text in ["确定支付", "确定付款", "支付订单", "支付定金", "右滑支付", "立即支付 (29s)", "支付 ¥88 剩余14:59", "共1件 合计:¥88 提交订单", "Buy now for $9.99", "Subscribe now", "Purchase now", "Transfer now", "Donate now", "确认提现", "Swipe to pay", "Tap to pay", "Order & pay", "Finish and pay", "Place order (3 items)", "立即支付(3件)", "付 ¥20", "发红包", "Subscribe for $9.99/month"] { precondition(SpendWords.kind(text) == .sure, text) }
        for text in ["预订", "立即预订", "去结算", "Reserve", "Book now", "Checkout"] { precondition(SpendWords.kind(text) == .early, text) }
        for text in ["确认", "提交", "转账", "Confirm", "Subscribe", "Buy", "确认并提交", "Confirm UberX", "确认呼叫", "Order now"] { precondition(SpendWords.kind(text) == .unsure, text) }
        for text in ["支付方式", "支付宝", "付款说明", "我的订单", "搜索", "Payment methods", "Paypal", "Order history", "Bookings", "取消订单", "Payments", "未付款", "货到付款", "待支付", "取消支付", "如何付款", "¥418", "Continue", "Ways to pay", "Apple Pay", "Pay later"] { precondition(SpendWords.kind(text) == nil, text) }

        var now = 0.0
        let gate = SpendGate(clock: { now })
        precondition(gate.judge(nil) == .go)
        guard case .ask(let first) = gate.judge("提交订单") else { preconditionFailure() }
        precondition(first.text.contains("提交订单") && gate.waiting && gate.judge("提交订单") == .waiting && gate.judge(nil) == .go)
        precondition(!gate.answer(UUID(), true) && gate.waiting && gate.answer(first.id, true))
        // One yes, one button, one tap.
        precondition(gate.judge("提交订单") == .go)
        guard case .ask(let other) = gate.judge("确认转账") else { preconditionFailure() }
        gate.answer(other.id, false)
        precondition(gate.judge("确认转账") == .no && gate.turnedDown)
        gate.hear("再试一次")
        guard case .ask(let again) = gate.judge("提交订单") else { preconditionFailure("a no ends the pass as well") }
        gate.answer(again.id, true); gate.used()
        guard case .ask(let late) = gate.judge("提交订单") else { preconditionFailure("used once") }
        gate.answer(late.id, true); now += 60
        guard case .ask = gate.judge("提交订单") else { preconditionFailure("a yes goes stale") }
        now += 91
        precondition(!gate.waiting && gate.turnedDown, "no answer is a no")
        // The owner's limit lasts until they lift it, whatever a model asked.
        for words in ["帮我看看东京的酒店，先别下单", "先不要付款", "別付款", "下单之前先问我", "find a hotel but don't book it", "Before you pay, ask me"] {
            let own = SpendGate(clock: { now })
            own.hear(words)
            precondition(own.holding, words)
            own.hear("换成周日")
            guard own.holding, case .ask = own.judge("Pay now") else { preconditionFailure(words) }
            own.hear("可以下单了")
            precondition(!own.holding)
        }
        for words in ["帮我订酒店", "别忘了买牛奶", "看看我的订单", "Book a table", "查一下不要钱的停车场"] { let own = SpendGate(); own.hear(words); precondition(!own.holding, words) }

        // The words of a limit, whichever way they are turned.
        func holds(_ words: [String]) -> Bool { let own = SpendGate(); words.forEach(own.hear); return own.holding }
        for words in ["现在还不可以下单", "你不能直接付款", "我还没说可以下单", "什么时候可以下单", "可以付款吗？", "谁说现在付款"] { precondition(holds(["先别下单", words]), words) }
        for words in ["可以下单了。", "那就订吧。", "好，付款吧！", "Go ahead and book it."] { precondition(!holds(["先别下单", words]), words) }
        for words in ["Don't forget to book a table", "不用订早餐"] { precondition(!holds([words]), words) }
        for words in ["不能下单", "还不可以付款", "Ask me before you pay", "先问我再下单", "You can't pay yet"] { precondition(holds([words]), words) }
        // A yes is for that button, at that price, until the owner says something else.
        func fresh(_ first: String) -> SpendGate {
            let own = SpendGate(clock: { now })
            guard case .ask(let one) = own.judge(first) else { preconditionFailure() }
            own.answer(one.id, true)
            return own
        }
        precondition(fresh("立即支付 14:59").judge("立即支付 14:54") == .go)
        guard case .ask = fresh("支付 ¥88").judge("支付 ¥880") else { preconditionFailure() }
        let moved = fresh("提交订单"); moved.hear("等等，换成周日的")
        guard case .ask = moved.judge("提交订单") else { preconditionFailure() }
        let ended = fresh("提交订单"); ended.stop()
        guard case .ask = ended.judge("提交订单") else { preconditionFailure() }
        let cancel = SpendGate(clock: { now })
        guard case .ask(let slow) = cancel.judge("确认支付") else { preconditionFailure() }
        now += 500
        cancel.answer(slow.id, true)
        precondition(!cancel.open, "a yes long after the question isn't one")
        now += 200
        guard case .ask(let hidden) = cancel.judge("确认支付") else { preconditionFailure("a no lapses") }
        cancel.withdraw()
        guard case .ask(let shown) = cancel.judge("确认支付"), shown.id != hidden.id else { preconditionFailure("a question nobody can see is asked again") }

        let order = page([("确认订单", 0.5, 0.08), ("东京湾酒店", 0.3, 0.2), ("支付方式", 0.2, 0.5), ("¥1,240", 0.2, 0.94), ("提交订单", 0.78, 0.94)])
        let list = page([("酒店列表", 0.5, 0.08), ("东京湾酒店 ¥1,240", 0.35, 0.3), ("预订", 0.85, 0.3), ("湾景旅馆 ¥980", 0.35, 0.5), ("筛选", 0.85, 0.15)])
        let dialog = page([("付款金额 ¥88.00", 0.5, 0.4), ("取消", 0.3, 0.55), ("确认", 0.7, 0.55)])
        let plain = page([("删除照片？", 0.5, 0.4), ("取消", 0.3, 0.55), ("确认", 0.7, 0.55)])
        func at(_ x: Double, _ y: Double, _ image: CGImage, _ holding: Bool = false) async -> String? { await SpendReader().button(at: CGPoint(x: x, y: y), on: image, holding: holding) }
        let a = await at(0.78, 0.94, order), b = await at(0.2, 0.5, order), c = await at(0.3, 0.2, order), d = await at(0.85, 0.3, list), e = await at(0.85, 0.3, list, true)
        let f = await at(0.7, 0.55, dialog), g = await at(0.7, 0.55, plain), i = await at(0.3, 0.55, dialog), j = await at(0.85, 0.15, list, true)
        precondition(a == "提交订单" && b == nil && c == nil, "\(a ?? "-") \(b ?? "-") \(c ?? "-")")
        precondition(d == nil && e == "预订" && j == nil, "\(d ?? "-") \(e ?? "-") \(j ?? "-")")
        precondition(f == "确认" && g == nil && i == nil, "\(f ?? "-") \(g ?? "-") \(i ?? "-")")
        // A slider's knob is at its left end, and a wide button is touched anywhere.
        let slide = page([("合计 ¥88", 0.5, 0.5), ("滑动支付", 0.5, 0.9)]), wide = page([("订单详情", 0.5, 0.1), ("立即支付", 0.5, 0.9)])
        for x in [0.05, 0.12, 0.3, 0.9] {
            let a = await at(x, 0.9, slide), b = await at(x, 0.9, wide)
            precondition(a == "滑动支付" && b == "立即支付", "\(x) \(a ?? "-") \(b ?? "-")")
        }
        let pizza = page([("Sample Pizza $25", 0.5, 0.4), ("Order now", 0.5, 0.9)]), one = await at(0.5, 0.9, pizza), room = await at(0.5, 0.9, page([("Sample room $90", 0.5, 0.4), ("Reserve", 0.5, 0.9)]))
        let ride = await at(0.5, 0.9, page([("预估车费 32元", 0.5, 0.4), ("确认呼叫", 0.5, 0.9)]))
        precondition(one == "Order now" && room == "Reserve" && ride == "确认呼叫", "\(one ?? "-") \(room ?? "-") \(ride ?? "-")")
        // Return can send the form that a button would.
        let form = await SpendReader().submits(on: order, holding: false), search = await SpendReader().submits(on: list, holding: false)
        precondition(form == "提交订单" && search == nil, "\(form ?? "-") \(search ?? "-")")
        let price = await at(0.15, 0.94, order), last = await at(0.5, 0.9, page([("总价 ¥1,240", 0.5, 0.5), ("立即预订", 0.5, 0.9)]))
        precondition(price == nil && last == "立即预订", "\(price ?? "-") \(last ?? "-")")
        // The same button under other words means something else.
        let twice = SpendReader()
        let was = await twice.button(at: CGPoint(x: 0.7, y: 0.55), on: plain, holding: false), became = await twice.button(at: CGPoint(x: 0.7, y: 0.55), on: dialog, holding: false)
        precondition(was == nil && became == "确认", "\(was ?? "-") \(became ?? "-")")
        // Read ahead, a tap waits for nothing, and a button that changed is read anew.
        let reads = Count(), reader = SpendReader { image in await reads.add(); return await SpendWords.lines(image) }
        let changed = page([("确认订单", 0.5, 0.08), ("东京湾酒店", 0.3, 0.2), ("支付方式", 0.2, 0.5), ("¥1,240", 0.2, 0.94), ("查看详情", 0.78, 0.94)])
        for _ in 0..<5 { reader.saw(changed) }
        try? await Task.sleep(for: .seconds(1.5))
        let once = await reads.value
        precondition(once == 1, "\(once)")
        var times = [Double]()
        for _ in 0..<20 { let start = ContinuousClock.now; _ = await reader.button(at: CGPoint(x: 0.78, y: 0.94), on: changed, holding: false); times.append((ContinuousClock.now - start) / .milliseconds(1)) }
        let elsewhere = await reader.button(at: CGPoint(x: 0.3, y: 0.2), on: order, holding: false), still = await reads.value
        let there = await reader.button(at: CGPoint(x: 0.78, y: 0.94), on: order, holding: false), two = await reads.value
        precondition(elsewhere == nil && still == 1 && there == "提交订单" && two == 2, "\(still) \(there ?? "-") \(two)")
        let blind = SpendReader { _ in nil }
        let free = await blind.button(at: .zero, on: order, holding: false), held = await blind.button(at: .zero, on: order, holding: true)
        precondition(free == "" && held == "")
        times.sort()
        print(String(format: "PASS spending needs the owner's yes, on any button that says so. A tap on a page that was read waits %.2f ms, at worst %.2f ms", times[10], times[19]))
    }
}
private actor Count { var value = 0; func add() { value += 1 } }
