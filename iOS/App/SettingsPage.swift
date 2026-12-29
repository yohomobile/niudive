import AVFAudio
import SwiftUI
import UserNotifications

/// What to do once the page has closed. Setup needs the screen to itself.
enum SettingsStep { case signIn, router, pair, test, check, guide, forget }

/// How answers sound. Kept on this phone.
enum SpeechChoice {
    static let speaks = "flight.speaks", better = "flight.betterVoice", listens = "flight.listensWhileSpeaking"
    static var aloud: Bool { UserDefaults.standard.bool(forKey: speaks) }
    /// The microphone stays open while NiuDive speaks.
    static var open: Bool { UserDefaults.standard.object(forKey: listens) as? Bool ?? true }
}

struct SettingsPage: View {
    let paired: Bool
    let signedIn: Bool
    let canSignIn: Bool
    var canOpenMemo = true
    let brain: Brain
    let use: (Brain) -> Void
    /// The account of `brain` is connected, whatever the next call uses.
    var hasAccount = true
    var tokenQiaoChanged: () -> Void = {}
    let go: (SettingsStep) -> Void
    let signOut: () -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var alerts: UNAuthorizationStatus?
    @State private var leaving = false
    @AppStorage(SpeechChoice.speaks) private var speaks = false
    @AppStorage(SpeechChoice.listens) private var listens = true
    /// iOS hasn't asked yet, or hasn't said.
    private var unknown: Bool { alerts == nil || alerts == .notDetermined }
    private var muted: Bool { microphone == .denied }
    private var voiceNote: LocalizedStringKey? {
        if case .loading = BetterVoice.shared.state { return "\(BetterVoice.shared.percent)%" }
        return nil
    }
    private var silent: Bool { !unknown && alerts != .authorized }

    var body: some View {
        FlightPage(title: "Settings", close: close) {
            // Only what still needs the owner. Usually nothing.
            if !paired || !signedIn || muted || silent {
                FlightSection(title: "To do") {
                    if !paired { Fix(title: "Pair this iPhone", note: "About 2 minutes, with pictures.", icon: "iphone", id: "settings.pair") { go(.pair) } }
                    if !signedIn { Fix(title: LocalizedStringKey(brain.missing), note: "Needed before your first call", icon: brain == .phone ? "iphone" : "person", id: "account") { go(canSignIn ? .signIn : paired ? .guide : .pair) } }
                    if muted { Fix(title: "Turn on the microphone", note: "So \((TokenQiao.active ? TokenQiao.name : brain.name)) can hear you", icon: "mic", leaves: true, id: "settings.mic", action: AppSettings.open) }
                    if silent {
                        Fix(title: "Turn on notifications", note: "So \((TokenQiao.active ? TokenQiao.name : brain.name)) can ask you things", icon: "bell", leaves: true, id: "notifications",
                            action: AppSettings.notifications)
                    }
                }
            }
            FlightSection {
                NavigationLink { YourAIPage(brain: brain, use: use) } label: {
                    FlightRow(title: "Your AI", icon: "sparkles") { RowValue(value: TokenQiao.active ? "TokenQiao" : LocalizedStringKey(brain.title)) }
                }
                .accessibilityIdentifier("settings.brain")
                NavigationLink { NiuMemoPage(available: canOpenMemo) } label: {
                    FlightRow(title: "NiuMemo", icon: "books.vertical") { RowValue(value: "Beta") }
                }
                .disabled(!canOpenMemo).accessibilityIdentifier("settings.memo")
                NavigationLink { TokenQiaoPage(available: canOpenMemo, changed: tokenQiaoChanged) } label: {
                    FlightRow(title: "TokenQiao", icon: "arrow.triangle.branch") { RowValue(value: TokenQiao.active ? "On" : "Off") }
                }
                .disabled(!canOpenMemo).accessibilityIdentifier("settings.tokenqiao")
                KeyboardChoice()
                Switch(title: "Speak replies", icon: "speaker.wave.2", on: $speaks).accessibilityIdentifier("flight.speak")
                if speaks {
                    NavigationLink { VoicePage(available: canOpenMemo) } label: {
                        FlightRow(title: "Voice", icon: "waveform") { RowValue(value: voiceNote) }
                    }
                    .accessibilityIdentifier("settings.voice")
                }
                if speaks { Switch(title: "Listen while speaking", note: "Talk over it any time", icon: "ear", on: $listens) }
            }
            FlightSection(title: "Start from any app", footer: "Start a call without opening NiuDive first.") {
                ForEach(StartWay.allCases) { way in
                    NavigationLink { StartWayPage(way: way) } label: { FlightRow(title: way.name, icon: way.icon) }
                        .accessibilityIdentifier("flight.start." + way.rawValue)
                }
            }
            FlightSection(title: "Help") {
                Button { go(.guide) } label: { FlightRow(title: "Setup guide", note: "Step by step, with pictures", icon: "list.number") }
                    .accessibilityIdentifier("settings.guide")
                NavigationLink { ConnectionPage(paired: paired, go: go) } label: { FlightRow(title: "Connection", icon: "antenna.radiowaves.left.and.right") { RowValue(value: paired ? "Paired" : nil) } }
                    .accessibilityIdentifier("settings.connection")
                Outside(title: "Fix a problem", icon: "wrench.and.screwdriver", link: FlightFault.guide)
            }
            FlightSection(title: "About") {
                Outside(title: "Privacy", icon: "hand.raised", link: URL(string: "https://niudive.com/privacy")!)
                Outside(title: "GitHub", icon: "chevron.left.forwardslash.chevron.right", link: URL(string: "https://github.com/yohomobile/niudive")!)
                Outside(title: "Follow on X", icon: "at", link: Maker.x)
                Outside(title: "Buy me a coffee", icon: "cup.and.saucer", link: Maker.coffee)
                Outside(title: "Acknowledgements", icon: "doc.text", link: URL(string: "https://github.com/yohomobile/niudive/blob/main/NOTICE")!)
                FlightRow(title: "Version", icon: "info.circle") { Text(verbatim: Bundle.main.version).textSelection(.enabled) }
            }
            if hasAccount, brain != .phone {
                FlightSection {
                    Button(role: .destructive) { leaving = true } label: { FlightRow(title: "Sign out of \(brain.account)", icon: "rectangle.portrait.and.arrow.right") }
                        .accessibilityIdentifier("flight.logout")
                        .confirmationDialog("Sign out of \(brain.account)?", isPresented: $leaving, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive, action: signOut)
                        }
                }
            }
        }
        .task(id: speaks) { if speaks { BetterVoice.shared.get() } }
        .task(id: scene) {
            guard scene == .active else { return }
            microphone = AVAudioApplication.shared.recordPermission
            alerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}

/// Something the owner still has to do, one tap away.
private struct Fix: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    let icon: String
    var leaves = false
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { FlightRow(title: title, note: note, icon: icon) { RowValue(leaves: leaves) } }
            .accessibilityIdentifier("flight." + id)
    }
}

/// The link between NiuDive and this iPhone, and what to try when it fails.
struct ConnectionPage: View {
    let paired: Bool
    let go: (SettingsStep) -> Void
    @State private var removing = false
    @AppStorage(ControlVPN.key) private var switchVPN = ControlVPN.defaultValue
    var body: some View {
        ChoicePage(title: "Connection") {
            FlightSection(footer: paired ? "Checks use a local VPN, which may disconnect yours." : nil) {
                if paired {
                    step("Check connection", "checkmark.circle", id: "check", .check)
                    step("Test one tap", "hand.tap", id: "test", .test)
                }
                step("Setup guide", "list.number", id: "guide", .guide)
            }
            FlightSection(footer: "For calls that start outside the app. Off, they fail while another VPN is on.") {
                Switch(title: "Replace another VPN", icon: "network", on: $switchVPN)
            }
            if paired {
                FlightSection(footer: "Pair again if iOS stops accepting this iPhone.") {
                    step("Pair again", "link", id: "settings.repair", .pair)
                    Button(role: .destructive) { removing = true } label: { FlightRow(title: "Remove pairing", icon: "trash") }
                        .accessibilityIdentifier("flight.forget")
                        .confirmationDialog("Remove the pairing and local VPN?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove pairing", role: .destructive) { go(.forget) }
                        } message: {
                            Text("Skydive can’t control this iPhone until you pair again.")
                        }
                }
            }
        }
    }
    private func step(_ title: LocalizedStringKey, _ icon: String, id: String, _ step: SettingsStep) -> some View {
        Button { go(step) } label: { FlightRow(title: title, icon: icon) }
            .accessibilityIdentifier("flight." + id)
    }
}

private struct KeyboardChoice: View {
    @AppStorage(TypingLayout.preference) private var selected = TypingLayout.defaultID
    var body: some View {
        NavigationLink { KeyboardPage(selected: $selected) } label: {
            FlightRow(title: "Keyboard", note: "So typing hits the right keys", icon: "keyboard") { RowValue(value: "\(TypingLayout.selected(selected).title)") }
        }
        .accessibilityIdentifier("flight.keyboard")
    }
}

struct KeyboardPage: View {
    @Binding var selected: String
    @State private var query = ""
    @State private var searching = false
    @Environment(\.dismiss) private var dismiss
    private var found: [TypingLayout] {
        TypingLayout.layouts.filter { query.isEmpty || $0.title.localizedStandardContains(query) || $0.name.localizedStandardContains(query) || $0.id.hasPrefix(query.lowercased()) }
    }
    var body: some View {
        ChoicePage(title: "Keyboard") {
            if query.isEmpty {
                FlightSection {
                    choice(.screen, title: "Tap the keys you see", note: "Works in any language, a bit slower. Not sure? Pick this.")
                }
                FlightSection(title: "Match your iPhone’s keyboard") {
                    choice(.suggested, note: "Suggested from your iPhone’s language")
                }
            }
            FlightSection(title: query.isEmpty ? "All \(TypingLayout.layouts.count) layouts, A to Z" : nil) {
                if found.isEmpty {
                    Text("No match.").foregroundStyle(FlightPalette.detail)
                } else {
                    ForEach(found) { choice($0) }
                }
            }
        }
        .searchable(text: $query, isPresented: $searching, prompt: "Find a layout").autocorrectionDisabled()
        .scrollDismissesKeyboard(.immediately)
    }
    private func choice(_ layout: TypingLayout, title: LocalizedStringKey? = nil, note: LocalizedStringKey? = nil) -> some View {
        Pick(title: title ?? "\(layout.title)", note: note, chosen: layout.id == selected) {
            selected = layout.id
            // An open search takes the first dismissal for itself.
            guard searching else { return dismiss() }
            searching = false
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                dismiss()
            }
        }
    }
}

struct Switch: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var icon: String?
    @Binding var on: Bool
    var body: some View {
        Toggle(isOn: $on) { FlightRow(title: title, note: note, icon: icon) }
    }
}

private struct Outside: View {
    let title: LocalizedStringKey
    let icon: String
    let link: URL
    var body: some View {
        Link(destination: link) { FlightRow(title: title, icon: icon) { RowValue(leaves: true) } }
    }
}

private extension Bundle {
    var version: String {
        let read = { (key: String) in self.object(forInfoDictionaryKey: key) as? String ?? "" }
        return "\(read("CFBundleShortVersionString")) (\(read("CFBundleVersion")))"
    }
}
