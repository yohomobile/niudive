import Foundation

/// Who runs the phone.
enum Brain: String, CaseIterable, Sendable {
    /// Skydive is one OpenAI model that listens, watches and acts. `mix` is a
    /// speech service and a vision model of the owner's choice, both paid from
    /// their OpenRouter account. `phone` is a small model on this iPhone with
    /// Apple's own speech recognition. Nothing leaves the phone.
    case skydive, mix, phone
    private static let slot = "brain"
    static var chosen: Self {
        get { UserDefaults.standard.string(forKey: slot).flatMap(Self.init) ?? .skydive }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: slot) }
    }
    var routed: Bool { self == .mix }
    /// NiuDive takes the steps itself, instead of Skydive.
    var own: Bool { self != .skydive }
    /// What the app calls it in a sentence or on a button.
    var name: String { own ? "NiuDive" : "Skydive" }
    /// Who takes the calls, by the name the owner knows.
    var caller: String {
#if DIVE_TOKENQIAO
        if TokenQiao.active { return TokenQiao.name }
#endif
        return name
    }
    /// What a call needs first: an account, or the model made ready.
    var account: String {
        switch self {
        case .skydive: "ChatGPT"
        case .mix: "OpenRouter"
        case .phone: String(localized: "the AI on this iPhone")
        }
    }
    var missing: String { self == .phone ? String(localized: "Get the AI ready") : String(localized: "Connect \(account)") }
    var title: String {
        switch self {
        case .skydive: "Skydive"
        case .mix: "OpenRouter"
        case .phone: String(localized: "Local")
        }
    }
}
