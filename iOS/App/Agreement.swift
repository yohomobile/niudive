import SwiftUI

/// Someone who receives a call: the owner says yes to each of them once,
/// before their first call. The AI on this iPhone needs none of this.
enum Recipient: String {
    case openAI, openRouter
#if DIVE_TOKENQIAO
    case tokenQiao
#endif
    private static let slot = "flight.agreed"

    /// Who the next call goes to.
    static func next(brain: Brain, tokenQiao: Bool) -> Self? {
#if DIVE_TOKENQIAO
        if tokenQiao { return .tokenQiao }
#endif
        return switch brain {
        case .skydive: .openAI
        case .mix: .openRouter
        case .phone: nil
        }
    }
    var agreed: Bool { (UserDefaults.standard.stringArray(forKey: Self.slot) ?? []).contains(rawValue) }
    func agree() {
        guard !agreed else { return }
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: Self.slot) ?? []) + [rawValue], forKey: Self.slot)
    }

    /// Who hears and sees what during a call. Also stands under the start button.
    var receives: String {
        switch self {
        case .openAI: "OpenAI receives your voice and shared screen. With call memory on, it may also receive some NiuMemo notes."
        case .openRouter: "OpenRouter and your chosen model provider receive your screen and requests. ElevenLabs may receive your voice."
#if DIVE_TOKENQIAO
        case .tokenQiao: "This iPhone writes down what you say. TokenQiao and the model’s provider receive that text and your shared screen."
#endif
        }
    }
}

/// What leaves the iPhone during a call, and a yes or a no to it.
struct AgreementPage: View {
    let recipient: Recipient
    let agree: () -> Void
    let close: () -> Void
    var body: some View {
        FlightPage(title: "NiuDive", id: "agree.done", titled: false, close: close) {
            FlightTitle(title: "Before your first call", words: "To help you, the AI has to hear you and see your screen. Nothing is sent until you start a call.")
            FlightSection {
                FlightRow(title: "Who receives it", note: LocalizedStringKey(recipient.receives), icon: "person.2")
                FlightRow(title: "Your whole screen", note: "That includes messages, photos and notifications that show up during the call.", icon: "iphone")
                FlightRow(title: "Stop anytime", note: "End the call and sharing stops.", icon: "stop.circle")
            }
            FlightSection {
                Link(destination: URL(string: "https://niudive.com/privacy")!) { FlightRow(title: "Privacy", icon: "hand.raised") { RowValue(leaves: true) } }
                    .accessibilityIdentifier("agree.privacy")
            }
        } bottom: {
            VStack(spacing: 6) {
                Button("Agree and start", action: agree).buttonStyle(FlightButton()).accessibilityIdentifier("agree.yes")
                Button("Not now", action: close).buttonStyle(FlightTextButton()).accessibilityIdentifier("agree.no")
            }
            .frame(maxWidth: 480).frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 6)
        }
    }
}
