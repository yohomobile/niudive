import SwiftUI
import UIKit

/// Each screen follows a real setup milestone. Only the owner can approve
/// pairing, the local VPN, installation or account access.
struct FlightGuide: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var device: FlightModel
    /// Where the owner is on the way through Settings.
    @Binding var approval: Approval
    /// The room below the safe area, for the bar at the bottom.
    let inset: CGFloat
    let finish: () -> Void
    let test: () -> Void
    /// Opens the page about OpenRouter, once it was picked.
    let router: () -> Void
    /// Lists the ways to do without ChatGPT.
    let more: () -> Void
    private let mind = PhoneMind.shared
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var scene
    @State private var showingDetails = false
    @State private var recheck = false
    private var busy: Bool { device.pairing || device.busy || model.phase != .idle || model.signingIn }
    private var repair: Bool { model.needsPairing || device.repairSuggested }
    /// The latest failure from pairing, the tap test or the connection check.
    private var fault: FlightFault? { busy ? nil : device.fault ?? model.fault }
    private var report: String { device.fault != nil ? device.report : model.report }
    private var offer: Bool { model.supportStep == .offer && !busy && fault == nil }
    private var verified: Bool { !repair && model.readyForLogin && !busy && fault == nil }
    private var complete: Bool { verified && model.signedIn }
    private var step: Int { !device.paired || device.pairing || repair ? 1 : (verified || model.signingIn ? 3 : 2) }
    private var fresh: Bool { !device.paired && !busy && fault == nil }

    /// One screen: what is going on, and what to do about it.
    private struct Page: Equatable {
        var title: String
        var words = ""
        var steps = [String]()
        var now: Int?
        var note = ""
    }
    private var page: Page {
        if device.pairing && device.listed {
            return Page(title: "Approve in Settings", steps: Pairing.steps, now: nil)
        }
        if device.pairing || device.busy { return Page(title: device.title, words: device.info) }
        if let fault { return Page(title: fault.title, words: fault.message, steps: fault.steps) }
        if repair && !busy {
            return Page(title: "Pair this iPhone again", words: "iOS no longer accepts the saved pairing. You stay signed in.", steps: ["Tap **Pair again**."] + Pairing.steps)
        }
        if model.signingIn { return Page(title: "Finish signing in", words: "Approve in the browser, then come back here.") }
        if model.supportStep.busy { return Page(title: "Preparing your iPhone", words: "Keep NiuDive open. This happens once.") }
        if busy {
            if !model.todo.isEmpty {
                // The last step always turns the network on again.
                let online = model.todoNow == model.todo.count - 1
                return Page(title: online ? "Go back online" : "Connect iPhone controls", words: online ? "" : "iOS couldn’t open controls on cellular alone.", steps: model.todo, now: model.todoNow)
            }
            return Page(title: "Checking your iPhone", words: "If iOS asks to add a VPN, tap Allow and enter your passcode.", note: model.status)
        }
        if fresh {
            return Page(title: device.title.isEmpty ? "Your iPhone,\nby voice" : device.title,
                words: device.info.isEmpty ? "To let NiuDive open apps and tap for you, pair this iPhone once. iOS will ask for your approval in Settings." : device.info,
                note: "Use a trusted Wi-Fi network. Pairing stays on this iPhone.")
        }
        if offer {
            return Page(title: "One small download", words: "Apple’s control files let Skydive tap, type and switch apps. iOS needs them once.",
                note: "20.5 MB from GitHub or jsDelivr. Apple gets device details to approve them.")
        }
        if complete { return Page(title: "You’re all set", words: "Tap Done, then start a call. iOS asks for your screen and microphone each time.") }
        if verified {
            if model.brain == .phone { return local }
            return model.brain.routed
                ? Page(title: "Connect OpenRouter", words: "Your iPhone is ready. Connect the account that runs your own models.")
                : Page(title: "Connect ChatGPT", words: "Your iPhone is ready. Skydive comes with ChatGPT Pro and Business Premium. Plus has a limited trial.",
                    note: "Independent app. Sign-in may say Codex.")
        }
        return Page(title: "Check your iPhone", words: "NiuDive checks that it can tap and type on this iPhone.",
            steps: ["If iOS asks to add a VPN, tap **Allow** and enter your passcode.", "Keep NiuDive open until it’s done."],
            note: "The local VPN may disconnect yours. Setup may download 20.5 MB and send device details to Apple.")
    }

    /// Everything about getting the AI on this iPhone, on the page itself.
    private var local: Page {
        let wait = mind.held ? "This happens once. You can use other apps meanwhile." : "This happens once. Keep NiuDive open."
        return switch mind.state {
        case .downloading: Page(title: "Downloading the AI", words: wait)
        case .preparing: Page(title: "Fitting it to your iPhone", words: wait)
        case .failed(let why): Page(title: mind.jammed ? "The AI didn’t open" : "That didn’t work", words: why)
        default: PhoneMind.here
            ? Page(title: "Set up the AI", words: "iOS fits it to this iPhone, once. It takes about \(PhoneMind.minutes) minutes.")
            : Page(title: "Get the AI", words: "\(PhoneMind.size) GB from GitHub, best on Wi-Fi. Then about \(PhoneMind.minutes) minutes of setup, once.")
        }
    }
    private var fetching: Bool { verified && model.brain == .phone && !model.signedIn }

    private var stuck: Bool {
        if fetching, case .failed = mind.state { return true }
        return false
    }

    private var tone: FlightTone { fault != nil || stuck ? .gold : complete ? .green : .blue }
    /// Pages with nothing to read below the words have room for the logo.
    private var pictured: Bool { !fetching && fault == nil && !repair && (page.steps.isEmpty || !busy) }
    private var glow: FlightTone? { complete ? .green : busy ? .blue : nil }

    var body: some View {
        if device.pairing && device.listed {
            // These pages count their own four steps, so the setup bar stays away.
            Approving(at: $approval, inset: inset)
        } else {
            guide.onAppear { approval = .settings }
        }
    }
    private var guide: some View {
        let page = page
        return VStack(spacing: 0) {
            SetupBar(step: step, finished: complete).padding(.horizontal, 20).padding(.top, 14)
            ViewThatFits(in: .vertical) {
                if pictured && !type.isAccessibilitySize {
                    details(page, logo: fresh ? 116 : page.steps.isEmpty ? 170 : 116).frame(maxHeight: .infinity, alignment: .top)
                    details(page, logo: 88).frame(maxHeight: .infinity, alignment: .top)
                }
                ScrollView { details(page) }.scrollBounceBehavior(.basedOnSize).fadesBelow()
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .id(page.title)
            .transition(.opacity)
            .padding(.bottom, FlightWater.rise)
            VStack(spacing: 6) {
                mainButton
                smaller.buttonStyle(FlightTextButton())
                if !type.isAccessibilitySize { footer(page.note, tone.note).padding(.top, 4) }
            }
            .frame(maxWidth: 480).frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.bottom, inset > 0 ? 0 : 16)
            .onWater(tone)
        }
        .animation(reduced ? nil : .smooth(duration: 0.3), value: page.title)
        .sheet(
            isPresented: $showingDetails,
            onDismiss: {
                defer { recheck = false }
                if recheck && offer && scene == .active { model.checkConnection() }
            }
        ) {
            FlightPage(title: "The download", id: "flight.details.done", close: { showingDetails = false }) {
                FlightSection {
                    FlightRow(title: "What it is", note: "Apple’s Developer Disk Image. Use it only if you’re authorized to use Apple’s developer tools.", icon: "iphone")
                    FlightRow(title: "Where it comes from", note: "The doronz88 mirror on GitHub, or its copy on jsDelivr. Every file is checked against Xcode 27C47.", icon: "arrow.down")
                    FlightRow(title: "What Apple gets", note: "Device identifiers, to approve the files. Never your screen or microphone.", icon: "lock")
                    FlightRow(title: "Your own VPN", note: "It stays on until the download is done.", icon: "network")
                }
                Button("Check again") {
                    recheck = true
                    showingDetails = false
                }
                .buttonStyle(FlightButton(.quiet)).accessibilityIdentifier("flight.recheck")
            }
            .presentationDetents(type.isAccessibilitySize ? [.large] : [.fraction(0.7), .large])
        }
    }

    private func details(_ page: Page, logo: CGFloat? = nil) -> some View {
        let first = fresh && logo != nil
        return VStack(alignment: .leading, spacing: 24) {
            FlightTitle(title: page.title, words: page.words)
            if first, let logo { mark(logo) }
            if complete { FirstVoicePrompt(brain: model.brain) }
            if let progress = model.supportStep.progress { preparing(model.checked ? 1 : progress) }
            if fetching { MindProgress() }
            if !page.steps.isEmpty {
                FlightSteps(steps: page.steps, now: page.now)
                    .accessibilityIdentifier(fault == nil ? "flight.steps" : "flight.fault.steps")
            }
            if busy && !model.supportStep.busy && page.now == nil { waiting(page) }
            if type.isAccessibilitySize { footer(page.note, FlightPalette.detail) }
            if !first, let logo {
                Spacer(minLength: 0)
                mark(logo)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: 520, alignment: .leading).frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 16)
    }
    private func mark(_ size: CGFloat) -> some View {
        FlightLogo(glow: glow, paused: scene != .active).frame(width: size, height: size).frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
    private func preparing(_ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: value).progressViewStyle(SetupTrack())
                .accessibilityLabel("Setup progress").accessibilityIdentifier("flight.preparation.progress")
                .animation(reduced ? nil : .easeOut(duration: 0.23), value: value)
            Text(model.supportStep.words.local).font(.subheadline).foregroundStyle(FlightPalette.detail)
                .contentTransition(.opacity)
        }
    }
    private func waiting(_ page: Page) -> some View {
        HStack(spacing: 10) {
            ProgressView().tint(FlightPalette.blue)
            Text(page.note.isEmpty ? "One moment".local : page.note.local)
        }
        .font(.subheadline).foregroundStyle(FlightPalette.detail).accessibilityElement(children: .combine)
    }
    @ViewBuilder private func footer(_ note: String, _ color: Color) -> some View {
        if !note.isEmpty && !busy {
            Text(note.local).font(.caption).foregroundStyle(color).lineSpacing(1)
                .multilineTextAlignment(type.isAccessibilitySize ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var smaller: some View {
        if let fault {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 22) { choices(fault) }
                VStack(spacing: 0) { choices(fault) }
            }
        } else if repair && !busy {
            Button("Check again", action: check).accessibilityIdentifier("flight.recheck")
        } else if complete {
            Button("Test one tap", action: test).accessibilityIdentifier("flight.guide.tap")
        } else if offer {
            Button("About this download") { showingDetails = true }.accessibilityIdentifier("flight.details")
        } else if verified || fault?.fix == .signIn {
            otherAccount
        }
    }
    @ViewBuilder private func choices(_ fault: FlightFault) -> some View {
        Group {
            if fault.fix == .appSettings {
                Button("Try again") { device.paired ? check() : device.pair() }.accessibilityIdentifier("flight.recheck")
            } else if device.paired && fault.fix != .retry && fault.fix != .prepare {
                Button("Check again", action: check).accessibilityIdentifier("flight.recheck")
            }
            FaultDetailsButton(fault: fault, report: report)
        }
    }
    @ViewBuilder private var mainButton: some View {
        if busy {
            if model.supportStep == .installing || model.phase == .stopping {
                Color.clear.frame(height: 50).accessibilityHidden(true)
            } else {
                button("Cancel", "stop") {
                    if device.pairing || device.busy {
                        device.stop()
                    } else if model.signingIn {
                        model.cancelSignIn()
                    } else {
                        model.stop()
                    }
                }
            }
        } else if let fault, fault.fix != .none {
            switch fault.fix {
            case .pair: button("Pair again", "repair", action: device.pair)
            case .appSettings: button("Open Settings", "settings.open", action: AppSettings.open)
            case .signIn: account
            case .prepare where model.supportStep == .offer:
                button("Try again", "prepare", action: model.prepareControls)
            default:
                if device.paired { button("Try again", "verify", action: check) }
                else { button("Pair this iPhone", "pair", action: device.pair) }
            }
        } else if repair {
            button("Pair again", "repair", action: device.pair)
        } else if !device.paired {
            button("Pair this iPhone", "pair", action: device.pair)
        } else if offer {
            button("Download and install", "prepare", action: model.prepareControls)
        } else if !verified {
            button("Check connection", "verify", action: check)
        } else if !model.signedIn {
            account
        } else {
            button("Done", "finish", action: finish)
        }
    }
    /// Any of the three is enough.
    @ViewBuilder private var account: some View {
        if model.brain == .phone {
            switch mind.state {
            case .downloading: button("Stop", "mind.stop", action: mind.stop)
            case .preparing: EmptyView()
            case .failed: button(mind.jammed ? "Set up again" : "Try again", "connect", action: mind.prepare)
            default: button(PhoneMind.here ? "Set up" : "Download", "connect", action: mind.prepare)
            }
        }
        else if model.brain.routed { button("Connect OpenRouter", "connect", action: router) }
        else { button("Sign in with ChatGPT", "connect") { model.signIn() } }
    }
    @ViewBuilder private var otherAccount: some View {
        if model.brain.own {
            // Side by side only where both fit on one line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 22) { otherWays }.fixedSize()
                VStack(spacing: 0) { otherWays }
            }
        } else {
            Button("More options", action: more).accessibilityIdentifier("flight.options")
        }
    }
    @ViewBuilder private var otherWays: some View {
        Button("Use ChatGPT instead") { model.use(.skydive) }.accessibilityIdentifier("flight.connect.other")
        if stuck { CopyButton() }
    }
    private func check() {
        device.repairSuggested = false
        device.dismissFault()
        model.checkConnection()
    }
    private func button(_ label: LocalizedStringKey, _ id: String, _ tone: FlightButton.Tone = .primary, action: @escaping () -> Void) -> some View {
        Button(label, action: action).buttonStyle(FlightButton(tone)).accessibilityIdentifier("flight." + id)
    }
}

struct FirstVoicePrompt: View {
    let brain: Brain

    private var example: LocalizedStringKey {
        switch brain {
        case .skydive: "“Open Calculator and multiply 47 by 29.”"
        case .mix: "“Open Clock and show the World Clock.”"
        case .phone: "“Open Display and Brightness settings.”"
        }
    }

    var body: some View {
        FlightSection {
            FlightRow(title: "Try saying this after sharing starts", note: example, icon: "mic")
        }
        .accessibilityIdentifier("flight.first-request")
    }
}

/// Everything about approving NiuDive in Settings, for setup and Help.
enum Pairing {
    static let steps = ["In **Settings › Privacy & Security**, open **Developer Mode**.", "Choose **NiuDive** and approve. Return here to continue."]
    static let missing = "Wait 10 seconds with NiuDive open. Then close Settings from the app switcher and open it again."
    static let restart = "Restart, unlock and tap **Turn On**. Then open NiuDive and pair again."

    struct Help: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                line("No Developer Mode?", missing)
                line("Asked to restart?", restart)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        private func line(_ title: LocalizedStringKey, _ words: String) -> some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(FlightSteps.styled(words)).font(.subheadline).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
        }
    }
}

/// How much of setup is left, at a glance.
private struct SetupBar: View {
    let step: Int
    let finished: Bool
    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { index in
                Capsule().fill(finished ? FlightPalette.good : index <= step ? FlightPalette.blue : FlightPalette.line).frame(height: 4)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(finished ? "Setup complete" : "Step \(step) of 3")
    }
}

/// Keep a single native progress element. The track itself is decoration.
struct SetupTrack: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        Capsule().fill(FlightPalette.line)
            .overlay(alignment: .leading) {
                GeometryReader { track in
                    Capsule().fill(FlightPalette.blue).frame(width: track.size.width * (configuration.fractionCompleted ?? 0))
                }
            }
            .frame(height: 4)
    }
}

/// The way through Settings, one tap at a time, with a picture of each place.
enum Approval: Int {
    case settings = 1, privacy, developer, choose, missing, restart
    /// The page the back button returns to. None leaves pairing.
    var back: Approval? {
        switch self {
        case .settings: nil
        case .missing: .developer
        case .restart: .choose
        default: Approval(rawValue: rawValue - 1)
        }
    }
    var title: String {
        switch self {
        case .settings: "Open Settings"
        case .privacy: "Tap Privacy & Security"
        case .developer: "Tap Developer Mode"
        case .choose: "Choose NiuDive"
        case .missing: "Can’t find it?"
        case .restart: "Restart once"
        }
    }
    var words: String {
        switch self {
        case .settings: "Swipe up from the bottom of the screen, then tap the grey gear called **Settings**."
        case .privacy: "It has a blue hand icon. Scroll down a bit to find it."
        case .developer: "It’s hiding near the very bottom of the page."
        case .choose: "Tap **NiuDive** and approve. If the switch is off, turn it on too. Then come back here."
        case .missing: "Developer Mode can be hidden at first. Try this."
        case .restart: "iOS needs one restart to switch Developer Mode on."
        }
    }
    var steps: [String] {
        switch self {
        case .missing: ["Stay on NiuDive for **10 seconds**.", "Close Settings: swipe up and hold, then flick the Settings card away.", "Open **Settings › Privacy & Security** again."]
        case .restart: ["Tap **Restart**. Your iPhone turns off and on. That’s normal.", "Unlock it. A box like this appears: tap **Turn On**.", "Enter your passcode, then open **NiuDive** and pair again."]
        default: []
        }
    }
    static var letter: String {
        ["NiuDive", "1. " + "Open **Settings › Privacy & Security**.".local, "2. " + "At the bottom, tap **Developer Mode**.".local, "3. " + "Choose **NiuDive** and approve.".local]
            .joined(separator: "\n").replacingOccurrences(of: "**", with: "")
    }
}

private struct Approving: View {
    @Binding var at: Approval
    let inset: CGFloat
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// They say it is approved, and iOS has not said so.
    @State private var claimed = false

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                if !type.isAccessibilitySize { page(picture: true).frame(maxHeight: .infinity, alignment: .top) }
                ScrollView { page(picture: !type.isAccessibilitySize) }.scrollBounceBehavior(.basedOnSize).fadesBelow()
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .id(at)
            .transition(reduced ? .opacity : .opacity.combined(with: .offset(y: 16)))
            .padding(.bottom, FlightWater.rise - 14)
            VStack(spacing: 6) {
                Button(main.local, action: next).buttonStyle(FlightButton()).accessibilityIdentifier("flight.approve.next")
                aside.buttonStyle(FlightTextButton())
            }
            .frame(maxWidth: 480).frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.bottom, inset > 0 ? 0 : 16)
            .onWater(.gold)
        }
        .animation(reduced ? nil : FlightMotion.travel(0.45), value: at)
        .onChange(of: at) { claimed = false }
    }
    private func page(picture: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if at.rawValue <= 4 {
                Text("Step \(at.rawValue) of 4").font(.subheadline.weight(.semibold)).foregroundStyle(FlightPalette.detail).padding(.bottom, 4)
            }
            FlightTitle(title: at.title, words: at.words)
            if !at.steps.isEmpty { FlightSteps(steps: at.steps).padding(.top, 22) }
            if picture {
                ApprovalPicture(at: at).padding(.top, 22).frame(maxWidth: .infinity)
                    .dynamicTypeSize(.large).accessibilityHidden(true).allowsHitTesting(false)
            }
            if at == .missing {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Still not there?").font(.subheadline.weight(.semibold))
                    Text("This iPhone may need to be plugged into a Mac with Xcode once. Ask someone who has one.")
                        .font(.subheadline).foregroundStyle(FlightPalette.detail)
                }
                .fixedSize(horizontal: false, vertical: true).padding(.top, 18)
            } else if at != .restart {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(FlightPalette.gold).frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(claimed ? "iOS hasn’t confirmed it yet. Tap NiuDive in Developer Mode again." : "NiuDive is waiting for you")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline).foregroundStyle(FlightPalette.detail)
                .frame(maxWidth: .infinity).padding(.top, 16).accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: 520, alignment: .leading).frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 8)
    }
    private var main: String {
        switch at {
        case .choose: "I approved it"
        case .missing: "Try again"
        case .restart: "Start over"
        default: "Next"
        }
    }
    private func next() {
        switch at {
        case .choose: claimed = true
        case .missing, .restart: at = .settings
        default: at = Approval(rawValue: at.rawValue + 1) ?? .settings
        }
    }
    @ViewBuilder private var aside: some View {
        switch at {
        case .settings, .privacy: Button("Can’t find Developer Mode?") { at = .missing }
        case .developer: Button("It isn’t there") { at = .missing }
        case .choose: Button("It asked to restart") { at = .restart }
        case .missing: ShareLink(item: Approval.letter) { Text("Send these steps to a friend") }
        case .restart: Button("It didn’t ask me to restart") { at = .choose }
        }
    }
}

/// Drawings of iOS, for finding the way. The gold ring is where to tap.
private struct ApprovalPicture: View {
    let at: Approval
    private static let paper = FlightPalette.shade(0xEEEFF3)
    private static let blank = FlightPalette.shade(0xD5D8E0)
    var body: some View {
        switch at {
        case .settings: phone { home }
        case .privacy:
            phone {
                heading("Settings").opacity(0.45)
                list { row("General", Self.blank); row("Accessibility", Self.blank) }.opacity(0.55)
                list { row("Face ID & Passcode", FlightPalette.shade(0xBFE5C9)); row("Privacy & Security", FlightPalette.shade(0x4C8DF0), here: true) }
            }
        case .developer:
            phone {
                heading("Privacy & Security")
                Label("Scroll all the way down", systemImage: "arrow.down").font(.footnote.weight(.semibold)).frame(maxWidth: .infinity)
                list { row("Analytics & Improvements"); row("Apple Advertising") }.opacity(0.55)
                Text("Security").font(.caption).foregroundStyle(FlightPalette.detail).padding(.leading, 12)
                list { row("Developer Mode", here: true) }
            }
        case .choose:
            phone {
                heading("Developer Mode")
                list {
                    HStack { Text("Developer Mode"); Spacer(); Capsule().fill(Self.blank).frame(width: 42, height: 25).overlay(alignment: .leading) { Circle().fill(.white).padding(2) } }
                        .font(.subheadline).padding(.horizontal, 12).frame(minHeight: 44)
                }
                Text("Waiting to pair").font(.caption).foregroundStyle(FlightPalette.detail).padding(.leading, 12)
                list { row("NiuDive", FlightPalette.blue, here: true) }
            }
        case .missing: cards
        case .restart: alert
        }
    }
    private func phone(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(.horizontal, 14).padding(.top, 18).padding(.bottom, 16)
            .frame(maxWidth: 300, minHeight: 230, alignment: .top)
            .background(Self.paper, in: UnevenRoundedRectangle(topLeadingRadius: 34, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 34, style: .continuous))
    }
    private func heading(_ title: LocalizedStringKey) -> some View { Text(title).font(.title3.weight(.bold)).padding(.leading, 6) }
    private func list(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0, content: rows).background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    private func row(_ title: LocalizedStringKey, _ color: Color? = nil, here: Bool = false) -> some View {
        HStack(spacing: 10) {
            if let color { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color).frame(width: 24, height: 24) }
            Text(title).font(.subheadline.weight(here ? .semibold : .regular))
            Spacer(minLength: 4)
            Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(Self.blank)
        }
        .padding(.horizontal, 12).frame(minHeight: 42)
        .overlay { if here { ring(14) } }
    }
    private func ring(_ radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(FlightPalette.gold, lineWidth: 3)
    }
    private var home: some View {
        VStack(spacing: 16) {
            Grid(horizontalSpacing: 16, verticalSpacing: 18) {
                GridRow { ForEach(0..<4, id: \.self) { _ in blankApp } }
                GridRow(alignment: .top) {
                    blankApp
                    VStack(spacing: 5) {
                        Image(systemName: "gearshape").font(.system(size: 26, weight: .light)).frame(width: 50, height: 50)
                            .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).overlay { ring(14) }
                        Text("Settings").font(.caption2.weight(.semibold)).fixedSize()
                    }
                    .frame(width: 50)
                    blankApp
                    blankApp
                }
            }
            Image(systemName: "arrow.up").font(.title3.weight(.semibold))
            Text("Swipe up to leave NiuDive").font(.footnote.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
    }
    private var blankApp: some View { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Self.blank).frame(width: 50, height: 50) }
    private var cards: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.blank).frame(width: 46, height: 62)
            VStack(spacing: 6) {
                Image(systemName: "arrow.up").font(.body.weight(.semibold))
                Text("Settings").font(.caption2.weight(.semibold)).fixedSize()
            }
            .frame(width: 62, height: 76).background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).overlay { ring(12) }
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.blank).frame(width: 46, height: 62)
        }
        .padding(.vertical, 12).frame(maxWidth: .infinity).background(Self.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    private var alert: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Turn On Developer Mode?").font(.headline)
            Text("Picture of what iOS asks after the restart.").font(.footnote).foregroundStyle(FlightPalette.detail)
            HStack(spacing: 8) {
                Text("Cancel").frame(maxWidth: .infinity, minHeight: 40).background(FlightPalette.line, in: Capsule())
                Text("Turn On").frame(maxWidth: .infinity, minHeight: 40).overlay { Capsule().strokeBorder(FlightPalette.gold, lineWidth: 3) }
            }
            .font(.subheadline.weight(.semibold)).padding(.top, 6)
        }
        .padding(18).frame(maxWidth: 300).background(.white, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
    }
}
