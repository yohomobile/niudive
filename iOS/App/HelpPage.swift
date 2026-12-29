import SwiftUI

struct Suggestion: Identifiable {
    let words: String
    var id: String { words }
    static let all = ["Text Sam that I’m ten minutes late", "Find a coffee shop open near me", "Play a cooking video on YouTube", "Remind me to call Mom at six"].map(Suggestion.init)
}

/// A question somebody has, answered in a few lines or steps.
struct Topic: Identifiable {
    let question: LocalizedStringKey
    let title: String
    let id: String
    var words = ""
    var steps = [String]()
    /// Choices rather than steps.
    var ways = [(icon: String, title: LocalizedStringKey, note: LocalizedStringKey)]()
    var note = ""

    static let talk = [
        Topic(question: "How do I reply?", title: "Reply during a call", id: "answer",
            ways: [("mic", "Say it", "Skydive is still listening."), ("bell", "Tap its notification", "Reply or allow a step right there."),
                   ("keyboard", "Type in NiuDive", "The call goes on while you’re here.")]),
        Topic(question: "What does Skydive share with OpenAI?", title: "What OpenAI receives", id: "privacy",
            words: "During a Skydive call, OpenAI receives your voice, typed messages and shared screen, including notifications. If you turn on call memory, OpenAI may also receive some notes from your chosen NiuMemo workspace.",
            note: "Keep private things off screen, or stop the call first."),
    ]
    static let setup = [
        Topic(question: "Where is Developer Mode?", title: "Approve NiuDive", id: "approve", words: "In NiuDive, tap Pair this iPhone. Then:", steps: Pairing.steps),
        Topic(question: "Can I keep my VPN on?", title: "Your own VPN", id: "vpn",
            words: "iOS runs one VPN at a time, so a call pauses yours. Turn it back on afterward if it stays off.",
            note: "Clash, sing-box and Surge can share theirs instead. Fix a problem has the setting."),
        Topic(question: "Does it work on cellular?", title: "Starting on cellular", id: "cellular",
            words: "A call can continue on cellular. Some iPhones need Wi-Fi or a brief network change to start screen control.",
            steps: ["For screen control, start the call while online. Join **Wi-Fi** if available.",
                    "If iOS blocks controls on cellular, wait for NiuDive to ask before turning on **Airplane Mode**.",
                    "Return to NiuDive. Turn **Airplane Mode** off when asked or if you cancel."],
            note: "To automate the changes in Shortcuts, use Start a Call with Open When Run. Add Wait for Airplane Mode (On). If it returns yes, set Airplane Mode on, wait for Off, then set Airplane Mode off even if the call failed. Check the setting if you stop the shortcut early."),
        Topic(question: "Which ChatGPT plan do I need?", title: "Plans", id: "plan",
            words: "Pro and Business Premium include Skydive. Plus has a limited trial. In the EEA, the UK and Switzerland, only Business Premium does.",
            note: "No plan? Under More options are a free AI that runs on your iPhone, and OpenRouter."),
        Topic(question: "What gets downloaded?", title: "Downloads", id: "download",
            words: "Up to two things, once each: Apple’s control files (20.5 MB) if your iPhone needs them, and another voice for replies (up to 122 MB) if you choose one in Settings."),
    ]
}

struct TopicPage: View {
    let topic: Topic
    var body: some View {
        ChoicePage(title: "") {
            FlightTitle(title: topic.title, words: topic.words)
            // A box of its own. With the words above, the list would leave its corners square.
            if !topic.steps.isEmpty {
                FlightSection {
                    FlightSteps(steps: topic.steps)
                    if topic.id == "approve" { Pairing.Help() }
                }
            }
            if !topic.ways.isEmpty {
                FlightSection {
                    ForEach(topic.ways, id: \.icon) { FlightRow(title: $0.title, note: $0.note, icon: $0.icon) }
                }
            }
            if !topic.note.isEmpty { Text(topic.note.local).foregroundStyle(FlightPalette.detail).wordsOnPage() }
        }
    }
}

/// Each way to start a call without opening the app.
enum StartWay: String, CaseIterable, Identifiable {
    case action, control, siri
    var id: Self { self }
    var name: LocalizedStringKey {
        switch self {
        case .action: "Action button"
        case .control: "Control Center"
        case .siri: "Siri"
        }
    }
    var icon: String {
        switch self {
        case .action: "button.vertical.left.press"
        case .control: "switch.2"
        case .siri: "waveform"
        }
    }
    var title: String {
        switch self {
        case .action: "Start with the Action button"
        case .control: "Start from Control Center"
        case .siri: "Start with Siri"
        }
    }
    var words: String {
        switch self {
        case .action: "For iPhones with an Action button, above the volume buttons."
        case .control: "Then one tap starts a call, in any app."
        case .siri: "Nothing to set up. It works in any app."
        }
    }
    var steps: [String] {
        switch self {
        case .action: ["Open **Settings › Action Button**.", "Swipe to **Controls**.", "Tap **Choose a Control**, then pick **NiuDive**.", "**Press and hold** the button to start a call, and again to end it."]
        case .control: ["Swipe down from the **top-right corner** of the screen.", "Tap **+** at the top left, then **Add a Control**.", "Search for **NiuDive** and tap it."]
        case .siri: ["Say **“Hey Siri, start NiuDive.”**", "Choose **Share Entire Screen**.", "Start talking."]
        }
    }
}
struct StartWayPage: View {
    let way: StartWay
    var body: some View {
        ChoicePage(title: way.name) {
            FlightTitle(title: way.title, words: way.words)
            FlightSection {
                StartPicture(way: way).padding(.vertical, 8).frame(maxWidth: .infinity).dynamicTypeSize(.large).accessibilityHidden(true)
                    .listRowSeparator(.hidden)
                FlightSteps(steps: way.steps)
            }
        }
    }
}

/// Where to look, drawn. Gold is what to press.
private struct StartPicture: View {
    let way: StartWay
    private static let metal = FlightPalette.shade(0xC9CCD6)
    var body: some View {
        switch way {
        case .action: side
        case .control: center
        case .siri: ask
        }
    }
    private var side: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 14) {
                    Capsule().fill(FlightPalette.gold).frame(width: 18, height: 28)
                    VStack(spacing: 7) { ForEach(0..<2, id: \.self) { _ in Capsule().fill(Self.metal).frame(width: 18, height: 40) } }
                }
                .padding(.top, 24).frame(width: 56, height: 182, alignment: .top)
                .overlay { Capsule().strokeBorder(FlightPalette.ink, lineWidth: 1.5) }
                VStack(alignment: .leading, spacing: 0) {
                    pointer { Text("Action button").font(.callout.weight(.bold)); Text("The small one on top").font(.footnote).foregroundStyle(FlightPalette.detail) }
                        .frame(height: 44)
                    pointer { Text("Volume buttons").font(.subheadline).foregroundStyle(FlightPalette.detail) }.frame(height: 44).padding(.top, 34)
                }
                .padding(.top, 16)
            }
            Text("Left side of your iPhone").font(.footnote.weight(.semibold)).foregroundStyle(FlightPalette.detail)
        }
        // The buttons are on this side of every iPhone, whichever way its owner reads.
        .environment(\.layoutDirection, .leftToRight)
    }
    private func pointer(@ViewBuilder _ words: () -> some View) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(Self.metal).frame(width: 34, height: 1.5).padding(.leading, -8)
            VStack(alignment: .leading, spacing: 1, content: words).fixedSize()
        }
    }
    private var center: some View {
        let quiet = Color.white.opacity(0.16)
        return VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.title3.weight(.medium)).foregroundStyle(.white).frame(width: 42, height: 42)
                    .overlay { Circle().strokeBorder(FlightPalette.gold, lineWidth: 3) }
                Text("Tap +").font(.subheadline.weight(.semibold)).foregroundStyle(FlightPalette.gold)
                Spacer()
            }
            HStack(spacing: 14) {
                Circle().fill(quiet).frame(width: 56, height: 56)
                Circle().fill(quiet).frame(width: 56, height: 56)
                Image(.niuMark).resizable().scaledToFit().padding(12).frame(width: 56, height: 56).background(.white, in: Circle())
                    .overlay { Circle().strokeBorder(FlightPalette.gold, lineWidth: 3).padding(-4) }
            }
            HStack(spacing: 14) {
                Capsule().fill(quiet).frame(width: 126, height: 56)
                Circle().fill(quiet).frame(width: 56, height: 56)
            }
        }
        .padding(20).frame(maxWidth: 300)
        .background(FlightPalette.shade(0x2B2D36), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
    private var ask: some View {
        VStack(spacing: 18) {
            Text("“Hey Siri, start NiuDive.”").font(.headline).padding(.horizontal, 24).frame(minHeight: 54)
                .background(.white, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 14, y: 5)
            Text("Share Entire Screen").font(.subheadline.weight(.semibold)).frame(minWidth: 240, minHeight: 48)
                .overlay { Capsule().strokeBorder(FlightPalette.gold, lineWidth: 3) }
        }
        .padding(.vertical, 6)
    }
}

struct HelpPage: View {
    let close: () -> Void
    var body: some View {
        FlightPage(title: "How it works", close: close) {
            FlightSteps(steps: [
                "**Start.** Tap Start a Call, turn on Microphone and choose Share Entire Screen.",
                "**Talk.** Say what you need. Skydive taps and types while you watch.",
                "**Stop.** Tap the sharing indicator at the top of the screen, or come back here.",
            ])
            FlightSection(title: "Try saying") {
                ForEach(Suggestion.all) { FlightRow(title: "“\($0.words.local)”") }
            }
            topics("During a call", Topic.talk)
            topics("Setup", Topic.setup)
            FlightSection(footer: "Every problem shows a code, such as ND-31. Look it up here.") {
                Link(destination: FlightFault.guide) { FlightRow(title: "Fix a problem") { RowValue(leaves: true) } }
            }
        }
    }
    private func topics(_ title: LocalizedStringKey, _ list: [Topic]) -> some View {
        FlightSection(title: title) {
            ForEach(list) { topic in
                NavigationLink { TopicPage(topic: topic) } label: { FlightRow(title: topic.question) }
                    .accessibilityIdentifier("help." + topic.id)
            }
        }
    }
}
