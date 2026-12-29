import Foundation

/// Puts the owner's own details where the model wrote only their names. An
/// answer has one when the owner asked about it. Typing asks first, unless the
/// owner's words called for it, because a page can want an address that nobody
/// meant to give. Each leave is for one time, so the next page can't use it.
@MainActor final class MemoDetails {
    enum Typed: Equatable { case text(String), ask(String, [String]), refused, unknown }
    private let card: () -> MemoCard?
    /// Another app plays sound, so what the microphone heard may be a video.
    private let playing: () -> Bool
    /// What the owner last said, even half of it.
    private var said = ""
    private var doubtful = false
    private var allowed = Set<String>(), spent = Set<String>(), declined = Set<String>()
    private var typing = [String]()
    /// An answer that came before the words it answers. Recognition is a little behind.
    private var early: (text: String, at: TimeInterval)?
    private let clock: () -> TimeInterval
    static let patience = 5.0
    var late: (String) -> Void = { _ in }

    init(playing: @escaping () -> Bool = { false }, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, _ card: @escaping () -> MemoCard?) {
        self.card = card
        self.playing = playing
        self.clock = clock
    }

    nonisolated static func named(_ text: String) -> Bool { text.contains("{{") }

    /// `aloud` when the microphone heard it, and not when it was written.
    func hear(_ words: String, aloud: Bool = false) {
        said = words
        allowed = []; spent = []; declined = []; typing = []
        guard let card = card() else { doubtful = false; early = nil; return }
        doubtful = aloud && card.names.contains { card.asked(words, $0) } && playing()
        guard let waiting = early else { return }
        guard clock() - waiting.at < Self.patience else { early = nil; return }
        let whole = card.told(waiting.text, words)
        if whole != card.told(waiting.text, "") { early = nil; late(whole) }
    }
    /// The owner said yes to these, once.
    func allow(_ names: [String]) { allowed.formUnion(names); spent.subtract(names) }
    /// They aren't asked again until they say something else.
    func decline(_ names: [String]) { declined.formUnion(names) }
    /// What was filled in has been typed.
    func done() {
        allowed.subtract(typing)
        spent.formUnion(typing)
        typing = []
    }

    func typed(_ text: String) -> Typed {
        typing = []
        guard let card = card(), case .filled(let whole, let used) = card.fill(text) else { return .unknown }
        let open = used.filter { !allowed.contains($0) }
        guard open.isEmpty || !doubtful && spent.isDisjoint(with: open) && card.wanted(said, open) else {
            guard declined.isDisjoint(with: open) else { return .refused }
            let zh = MemoVoiceIntent.chinese(said)
            let names = open.map { MemoCard.label($0, zh: zh) }.joined(separator: zh ? "、" : ", ")
            return .ask(zh ? "把你的\(names)填到这个页面吗？" : String(localized: "Type your \(names) on this page?"), open)
        }
        typing = used
        return .text(whole)
    }
    /// A page can make a model say an address too, and a notification shows it.
    func answer(_ text: String) -> String {
        early = nil
        guard Self.named(text), let card = card() else { return text }
        let whole = card.told(text, said)
        if whole == card.told(text, "") { early = (text, clock()) }
        return whole
    }
}
