import CoreGraphics
import Foundation
import Vision

/// Nothing is paid or ordered without the owner's own yes, whoever plans the
/// steps. The words on the button decide, read just before the finger comes
/// down, so a model that forgets to ask changes nothing. A yes opens one tap on
/// that button, for a short while. Buttons that are only a picture aren't known.
@MainActor final class SpendGate {
    enum Verdict: Equatable { case go, ask(OwnerAsk), waiting, no }
    /// "先别下单": then even the step before the last one is asked about.
    private(set) var holding = false
    private(set) var pending: OwnerAsk?
    /// Answered, or nobody answered in time.
    var onClosed: ((OwnerAsk) -> Void)?
    /// A yes that hasn't been used.
    var open: Bool { pass.map { $0.until > clock() } ?? false }
    private var label = "", askedAt = 0.0
    /// The one button that the owner said yes to, here and never to a model's question.
    private var pass: (label: String, until: Double)?
    private var refused = [String: Double]()
    private let clock: () -> Double
    static let patience = 90.0, opens = 45.0, lapse = 120.0

    init(clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    var waiting: Bool {
        if pending != nil, clock() - askedAt > Self.patience { answer(pending!.id, false) }
        return pending != nil
    }
    /// The owner said no to something, and hasn't asked for anything since.
    var turnedDown: Bool { refused.values.contains { clock() - $0 < Self.lapse } }

    /// Whole sentences of the owner's, never a screen's or a model's.
    /// They may change what is being bought, so an earlier yes is over.
    func hear(_ words: String) {
        refused = [:]
        pass = nil
        switch Self.limit(words) {
        case true?: holding = true
        case false?: holding = false
        case nil: break
        }
    }
    func judge(_ button: String?) -> Verdict {
        guard let button else { return .go }
        let key = SpendWords.key(button)
        if let pass, pass.until > clock(), pass.label == key { return .go }
        if waiting { return .waiting }
        if let at = refused[key], clock() - at < Self.lapse { return .no }
        let zh = button.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let shown = button.isEmpty ? (zh ? "" : String(localized: "a button I can’t read")) : "“\(button)”"
        let ask = OwnerAsk(["text": zh ? (holding ? "你说过先别下单。现在点\(shown)吗？" : "点\(shown)？这可能会下单或付款。")
                                       : (holding ? String(localized: "You said not to order yet. Tap \(shown) now?") : String(localized: "Tap \(shown)? This may order or pay."))])
        pending = ask
        label = button
        askedAt = clock()
        return .ask(ask)
    }
    /// False if the question wasn't from here.
    @discardableResult func answer(_ id: UUID, _ yes: Bool) -> Bool {
        guard let closed = pending, closed.id == id else { return false }
        pending = nil
        let key = SpendWords.key(label)
        if yes, clock() - askedAt <= Self.patience { pass = (key, clock() + Self.opens) } else { refused[key] = clock(); pass = nil }
        onClosed?(closed)
        return true
    }
    /// What the last answer was about, for telling whoever plans the steps.
    var button: String { label }
    /// The owner stopped everything.
    func stop() {
        pass = nil
        if let pending { answer(pending.id, false) }
    }
    /// The question went off the screen unanswered. That is neither yes nor no.
    func withdraw() { pending = nil }
    /// The next call starts without this one's answers and limits.
    func reset() { holding = false; pending = nil; pass = nil; refused = [:] }
    /// The tap has left. The next one needs its own yes.
    func used() { pass = nil }

    private static func limit(_ words: String) -> Bool? {
        let text = SpendWords.simple(words).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        let act = "(?:下单|付款|支付|付钱|预订|预定|购买|提交|买|订)"
        let deed = "(?:order|pay|book|buy|purchase|submit|reserve|check ?out)"
        if has("(?:先别|先不要|先不|别|不要|不许|不能|不可以|不准|暂时不|暂不)(?:急着|着急|给我|帮我|替我|真的|直接|自动)*" + act)
            || has("(?:先|要|必须|得)(?:来|再)?(?:问|告诉|给我看|跟我确认|和我确认|让我确认).{0,6}(?:再|才|后).{0,2}" + act) || has("不用(?:下单|付款|支付|提交)")
            || has("(?:下单|付款|支付|提交|预订)(?:之前|前)(?:先|要|必须)?.{0,4}(?:问|告诉|给我看|确认|停)")
            || has("\\b(?:don'?t|do not|never|without)\\b(?!.{0,4}\\bforget)(?!.{0,4}\\bneed).{0,14}\\b" + deed + "(?:ing)?\\b")
            || has("\\bbefore (?:you )?" + deed + "(?:ing)?\\b.{0,20}\\b(?:ask|tell|check|show|stop)")
            || has("\\b(?:ask|tell|check with|show|stop)\\b.{0,20}\\bbefore (?:you |we )?" + deed + "(?:ing)?\\b")
            || has("\\b(?:can'?t|cannot|not)\\b.{0,6}\\b" + deed + "\\b.{0,12}\\byet\\b") { return true }
        // Anything that denies or asks isn't leave.
        if words.contains(where: { "?？".contains($0) }) || has("不|没|未|别|吗|谁|为什么|凭什么|干嘛|什么时候|怎么|如果|是否|\\b(?:not|never|who|why|when|if|can i|should|don'?t|can'?t)\\b") { return nil }
        if has("(?:可以|现在|那就|帮我|直接|好)+[，, ]*(?:去|来)?(?:下单|付款|支付|提交订单|预订|订|买)(?:了|吧)?$") || has("(?:^|[，, ])(?:下单|付款|支付|订|买)吧$")
            || has("\\b(?:go ahead and|you can|you may|now) " + deed + "\\b") { return false }
        return nil
    }
}

/// Which words on a button spend money.
enum SpendWords {
    struct Line: Sendable, Equatable { var text: String; var box: CGRect }

    /// Simplified, small letters, single spaces, no prices.
    static func simple(_ text: String) -> String {
        let half = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let plain = (half.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? half).lowercased().replacingOccurrences(of: "’", with: "'")
        return plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    /// Without prices and countdowns.
    private static func label(_ text: String) -> String {
        timeless(simple(text))
            .replacingOccurrences(of: #"(?:rmb|cny|usd|sgd|hkd|s\$|hk\$|us\$|[¥￥$€£฿])?\s*\d[\d,.]*\s*(?:元|起|件|份|张|rmb|cny|usd|sgd|thb|hkd|items?\b)?(?:\s*/?\s*(?:month|mo|year|yr|week)\b|/[月年])?"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}' ]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?: (?:for|of|in|at|per month|per year))+\s*$"#, with: "", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }
    private static func timeless(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?:剩余|还剩|倒计时|expires? in)?\s*(?:\d{1,2}:\d{2}(?::\d{2})?|\d+\s*(?:s|秒|分钟|分)(?![a-z]))"#, with: " ", options: .regularExpression)
    }
    /// The same button a second later, but not at another price.
    static func key(_ text: String) -> String { timeless(simple(text)).filter { $0.isLetter || $0.isNumber } }
    private static let money = #"[¥￥$€£฿]\s*\d[\d,.]*|\d[\d,.]*\s*元|\b(?:rmb|cny|usd|sgd|thb|hkd)\s*\d[\d,.]*"#
    /// The different prices on a page. One of them is what a button there costs.
    static func prices(_ text: String) -> Set<String> {
        var rest = simple(text)[...], found = Set<String>()
        while let match = rest.range(of: money, options: .regularExpression) {
            found.insert(rest[match].filter { $0.isNumber || $0 == "." }.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
            rest = rest[match.upperBound...]
        }
        return found
    }
    enum Kind { case sure, early, unsure }
    static func kind(_ text: String) -> Kind? {
        let words = label(text)
        guard !words.isEmpty, words.count <= 40 else { return nil }
        func whole(_ pattern: String) -> Bool { words.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil }
        let zh = words.replacingOccurrences(of: " ", with: "")
        func all(_ pattern: String) -> Bool { zh.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil }
        // With a price on it, there is no doubt what it does.
        let priced = !prices(text).isEmpty
        if priced, all("付") || whole("subscribe|buy|purchase|donate|send|transfer|confirm") { return .sure }
        if all("(?:发|塞|包).{0,4}红包|塞钱进红包") { return .sure }
        let buys = "转账|充值|购买|抢购|开通|订阅|续费|订购|打赏|捐款|捐赠|还款|缴费|提现"
        // Anything short that ends in paying or ordering, unless it says how, whether or that it isn't so.
        if all(".{0,12}(?:支付|付款|付费|买单|下单|提交订单|提交预订|提交预定|确认订单|确认收货|确认预订|确认预定)(?:订单|定金|订金|押金|尾款|全款|并支付|并付款|并预订)?"),
           zh.range(of: "未|待|已|不|无需|取消|如何|怎么|怎样|货到|到店|关于|可用|支持|暂|请|申请|退|失败|成功|完成|历史|记录|我的|代付|分钟|内", options: .regularExpression) == nil { return .sure }
        if all("(?:确认|确定|立即|马上|一键|同意并)+(?:" + buys + ")") || all("(?:右滑|左滑|滑动).{0,4}(?:支付|付款|下单)") { return .sure }
        if whole("(?:(?:confirm|agree|review|continue|accept|order|finish|swipe|slide|tap|hold|press)(?: and| to)? )?pay(?: now| here| securely| in full| with [a-z ]{2,20})?")
            || whole("(?:agree and |confirm and )?(?:place|submit|confirm|complete|send) (?:your |my |the )?(?:order|purchase|booking|reservation|payment|transfer)")
            || whole("buy(?: it)? now(?: with [a-z ]+)?|buy with [a-z ]+|confirm and (?:book|buy|order)|(?:subscribe|purchase|transfer|donate) now|send money|slide to (?:pay|order|confirm|book)|pay bill") { return .sure }
        if all("(?:立即|马上|去|现在)*(?:预订|预定|结算|订房|订票)") || whole("book(?: now| it)?|reserve(?: now)?|i'll reserve|(?:proceed to |go to )?check ?out") { return .early }
        if all(buys + "|确认|确定|提交|同意|(?:确认|确定)(?:并)?提交|(?:确认|立即|马上|一键)?(?:呼叫|叫车|打车|用车)") || whole("confirm|submit|agree|buy|purchase|subscribe|transfer|donate|send|order(?: now)?|(?:confirm|request) [a-z ]{1,20}") { return .unsure }
        return nil
    }
    static func slides(_ button: String) -> Bool { simple(button).range(of: "滑动|slide", options: .regularExpression) != nil }
    /// The last page before the money goes, where "立即预订" is no longer a first step.
    static func settles(_ lines: [Line]) -> Bool {
        simple(lines.map(\.text).joined(separator: "\n")).range(of: #"应付|实付|合计|总价|订单金额|支付方式|付款方式|\b(?:total|payment method|amount due|pay with)\b"#, options: .regularExpression) != nil
    }
    /// A page where "确认" means money.
    static func charges(_ lines: [Line]) -> Bool {
        let page = simple(lines.map(\.text).joined(separator: "\n"))
        return page.range(of: money, options: .regularExpression) != nil
            && page.range(of: #"支付|付款|金额|应付|实付|合计|总价|订单|转账|充值|预估|车费|价格|\b(?:fare|price|total|payment|amount|pay|order|charge|billed?|subscription)\b"#, options: .regularExpression) != nil
    }
    /// What the finger is on: the nearest words in its row. A button can be as
    /// wide as the page, so one that pays counts all the way to the next words.
    static func under(_ point: CGPoint, _ lines: [Line]) -> Line? {
        func away(_ box: CGRect) -> Double { max(0, box.minX - point.x, point.x - box.maxX) }
        let row = lines.filter { point.y > $0.box.minY - 0.02 && point.y < $0.box.maxY + 0.02 }
        guard let near = row.min(by: { (away($0.box), abs($0.box.midY - point.y)) < (away($1.box), abs($1.box.midY - point.y)) }) else { return nil }
        return away(near.box) < 0.12 || kind(near.text) != nil ? near : nil
    }

    /// The button a finger is about to touch, if it spends money. Empty when
    /// the words can't be read, which is asked about too.
    static func button(at point: CGPoint, in page: [Line]?, holding: Bool) -> String? {
        guard let page else { return "" }
        let row = page.filter { abs($0.box.midY - point.y) < 0.03 }
        if holding, let one = row.first(where: { [.sure, .early].contains(kind($0.text)) }) { return one.text }
        guard let line = under(point, page), let kind = kind(line.text) else { return nil }
        switch kind {
        case .sure: return line.text
        case .early: return settles(page) || prices(page.map(\.text).joined(separator: "\n")).count == 1 ? line.text : nil
        case .unsure: return charges(page) ? line.text : nil
        }
    }
    /// The button that Return could stand for, on a page that costs something.
    static func submit(in page: [Line]?, holding: Bool) -> String? {
        guard let page else { return "" }
        guard holding || charges(page) else { return nil }
        // The title can say the same. The button is further down.
        return page.filter { kind($0.text) == .sure }.max { $0.box.midY < $1.box.midY }?.text
    }
    static func lines(_ image: CGImage) async -> [Line]? {
        await Task.detached(priority: .userInitiated) {
            var ask = RecognizeTextRequest()
            ask.recognitionLevel = .accurate
            ask.usesLanguageCorrection = false
            // Whatever language the phone is in, the app may be in another.
            ask.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
            return try? await ask.perform(on: image).compactMap { found -> Line? in
                guard let best = found.topCandidates(1).first, best.confidence > 0.25 else { return nil }
                let box = found.boundingBox.cgRect
                return Line(text: best.string.trimmingCharacters(in: .whitespaces), box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
            }
        }.value
    }
}

/// Reads a page once, when it has come to rest and the next step is still being
/// thought about. So a tap waits only if something moved under it since.
@MainActor final class SpendReader {
    typealias Read = @Sendable (CGImage) async -> [SpendWords.Line]?
    private let read: Read
    private var page: (image: CGImage, lines: Task<[SpendWords.Line]?, Never>)?
    private var seen = [UInt8](), rest: Task<Void, Never>?, newest: CGImage?
    init(read: @escaping Read = { await SpendWords.lines($0) }) { self.read = read }

    /// Every new picture comes by here. Only the last of a movement is read.
    func saw(_ image: CGImage?) {
        guard let image else { return }
        newest = image
        guard rest == nil else { return }
        rest = Task { [weak self] in
            // Always the whole page. Reading only the row under the finger was
            // faster, but took "Pay now" for "Paynow" and let it through.
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, let image = newest else { return }
            let next = await Task.detached(priority: .utility) { ScreenPatch.outline(image) }.value
            guard !Task.isCancelled else { return }
            if page == nil || ScreenPatch.differs(seen, next) { seen = next; start(image); _ = await page?.lines.value }
            rest = nil
            if let newest, newest !== image { saw(newest) }
        }
    }
    func button(at point: CGPoint, on image: CGImage, holding: Bool) async -> String? {
        if let page, page.image === image || same(page.image, image, at: point) {
            let lines = await page.lines.value, button = SpendWords.button(at: point, in: lines, holding: holding)
            // What "确认" means is somewhere else on the page.
            let open = lines.flatMap { SpendWords.under(point, $0) }.map { [.unsure, .early].contains(SpendWords.kind($0.text)) } ?? false
            if page.image === image || !open || !ScreenPatch.differs(ScreenPatch.outline(page.image), ScreenPatch.outline(image)) { return button }
        }
        let lines = start(image)
        return SpendWords.button(at: point, in: await lines.value, holding: holding)
    }
    /// The same for Return, which has no place on the screen.
    func submits(on image: CGImage, holding: Bool) async -> String? {
        let lines = page.flatMap { still($0.image, image) ? $0.lines : nil } ?? start(image)
        return SpendWords.submit(in: await lines.value, holding: holding)
    }
    func still(_ old: CGImage, _ new: CGImage) -> Bool {
        old === new || !ScreenPatch.differs(ScreenPatch.outline(old), ScreenPatch.outline(new))
    }
    /// The whole row, because a button can be that wide.
    func same(_ old: CGImage, _ new: CGImage, at point: CGPoint) -> Bool {
        old === new || stride(from: 0.07, to: 1, by: 0.14).allSatisfy { ScreenPatch.same(old, new, x: $0, y: point.y) }
    }
    func close() { rest?.cancel(); rest = nil; page = nil; newest = nil }
    @discardableResult private func start(_ image: CGImage) -> Task<[SpendWords.Line]?, Never> {
        let read = read, lines = Task { () -> [SpendWords.Line]? in
            // Once more before the owner is asked about a page that nobody could read.
            if let first = await read(image) { return first }
            return await read(image)
        }
        page = (image, lines)
        return lines
    }
}
