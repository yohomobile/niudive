import AVFAudio
import SwiftUI
import UIKit

/// A single owner-initiated path from local setup to live sharing. Opening a
/// sheet, closing Safari or returning from Settings never starts a session.
struct LiveView: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var setup: FlightModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sheet: Panel?
    @State private var page: AuthorizationPage?
    @State private var afterSheet: SettingsStep?
    @State private var showTest = false
    @AppStorage("flight.completedSetup") private var completedSetup = false
    @AppStorage(SpeechChoice.speaks) private var speaks = false
    @State private var pendingCheck = false
    @State private var draft = ""
    /// Whole spins of the logo, one for each tap.
    @State private var turns = 0.0
    @FocusState private var writing: Bool
    @State private var inset: CGFloat = 34
    @State private var approval = Approval.settings
    @State private var micDenied = AVAudioApplication.shared.recordPermission == .denied

    private enum Panel: Identifiable {
        case settings, help, options, router, mind, memo, agree
        var id: Self { self }
    }

    private var idle: Bool {
        model.phase == .idle && !model.signingIn && !setup.busy && !setup.pairing
    }
    private var shouldCheck: Bool {
        setup.paired && !model.signedIn && !model.readyForLogin
    }
    private var guided: Bool {
        guard !live else { return false }
        if model.supportStep != .idle { return true }
        guard model.phase == .idle || model.checking else { return false }
        return !completedSetup || !setup.paired || !model.signedIn || model.needsPairing || setup.repairSuggested
    }
    private var live: Bool { model.phase == .live }
    private var interrupted: Bool { idle && model.fault != nil }
    private var level: Double {
        model.level.isFinite ? max(0, min(1, Double(model.level))) : 0
    }
    private var paused: Bool { sheet != nil || page != nil || showTest || scene != .active }
    private var answer: String? {
        guard idle, setup.paired, model.signedIn, !interrupted, !micDenied,
            let text = model.lastAnswer, !text.isEmpty
        else { return nil }
        return text
    }
    /// What Skydive said last, while the call is open.
    private var said: String? {
        guard live, model.ask == nil, let text = model.lastAnswer, !text.isEmpty else { return nil }
        return text
    }
    private func send() {
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, model.reply(words) else { return }
        draft = ""
        writing = false
    }
    /// Set up, between calls, with nothing to fix.
    private var settled: Bool {
        idle && !interrupted && setup.paired && model.signedIn && !micDenied
    }
    private var elapsed: String {
        String(format: "%d:%02d", model.activeSeconds / 60, model.activeSeconds % 60)
    }

    // In three parts, so that the compiler names a mistake instead of giving up.
    var body: some View {
        following
            .onChange(of: CallRequest.shared.asked != nil && scene == .active, initial: true) { _, waiting in
                if waiting, let action = CallRequest.shared.take() { Task { await pressed(action) } }
            }
            .onChange(of: PhoneMind.shared.state) { model.mindChanged() }
            .onChange(of: model.supportStep) { _, step in
                if step == .offer { completedSetup = false }
            }
            .onChange(of: model.asksAgreement) { _, asks in
                if asks { sheet = .agree }
            }
            .onChange(of: scene) { _, phase in
                if phase == .active { model.readNotes() }
                if phase == .active { micDenied = AVAudioApplication.shared.recordPermission == .denied }
                // Loading takes up to 18 seconds, so it begins before the call does.
                if model.brain == .phone, !model.usesTokenQiao, idle {
                    if phase == .active { PhoneMind.shared.wake() } else if phase == .background { PhoneMind.shared.sleep() }
                }
            }
            .onChange(of: model.account.browserURL) { _, url in
                page = url.map { AuthorizationPage(url: $0) }
            }
            .sheet(
                item: $page,
                onDismiss: {
                    if model.account.browserURL != nil { model.cancelSignIn() }
                }
            ) { login in
                LoginSheet(url: login.url).ignoresSafeArea()
            }
    }

    private var home: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if live, !model.memoryStatus.isEmpty { callMemo.padding(.horizontal, 20).padding(.top, 6) }
                if guided {
                    FlightGuide(
                        model: model, device: setup, approval: $approval, inset: inset,
                        finish: {
                            pendingCheck = false
                            model.dismissError()
                            completedSetup = true
                        }, test: { showTest = true }, router: { sheet = .router }, more: { sheet = .options })
                } else {
                    // Without the room the logo shrinks, then the page scrolls.
                    ViewThatFits(in: .vertical) {
                        stage(logo: logo)
                        stage(logo: min(logo, 120))
                        ScrollView { stage(logo: min(logo, 96)) }.scrollBounceBehavior(.basedOnSize).fadesBelow()
                    }
                    .frame(maxWidth: 520, maxHeight: .infinity)
                    .contentShape(Rectangle()).onTapGesture { writing = false }
                    .padding(.bottom, tone == nil ? 0 : FlightWater.rise)
                    VStack(spacing: 12) {
                        action
                        if !typeSize.isAccessibilitySize { disclosure(tone?.note ?? FlightPalette.detail) }
                    }
                    .frame(maxWidth: 480).frame(maxWidth: .infinity)
                    .padding(.horizontal, 20).padding(.bottom, writing ? 10 : inset > 0 ? 0 : 16)
                    .onWater(tone)
                }
            }
            .backgroundPreferenceValue(FlightLevelKey.self) { FlightWater(level: $0, paused: paused) }
            .background { FlightPalette.ground.ignoresSafeArea() }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { inset = $0 }
            .animation(reduced ? nil : .smooth(duration: 0.32), value: model.phase)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { tools }
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            // The touch probe requires its window's root controller to be free
            // of presented controllers. Push it only after the sheet is gone.
            .navigationDestination(isPresented: $showTest) {
                FlightView(model: setup)
                    .navigationTitle("Test one tap")
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(setup.busy || setup.pairing)
                    .toolbar(.visible, for: .navigationBar)
            }
        }
        .preferredColorScheme(.light)
        .tint(FlightPalette.blue)
        .sheet(item: $sheet, onDismiss: finishSheet) { panel in
            Group {
                switch panel {
                case .settings:
                    SettingsPage(
                        paired: setup.paired, signedIn: model.signedIn, canSignIn: setup.paired && (model.readyForLogin || model.brain.own),
                        canOpenMemo: model.phase == .idle, brain: model.brain, use: model.use,
                        hasAccount: model.hasAccount, tokenQiaoChanged: model.tokenQiaoChanged, go: { step in
                            afterSheet = step
                            sheet = nil
                        }, signOut: model.signOut, close: { sheet = nil })
                case .help: HelpPage { sheet = nil }
                case .mind: OnPhonePage { sheet = nil }
                case .options:
                    MoreOptions(local: {
                        model.use(.phone)
                        sheet = nil
                    }, connect: connectRouter, paste: pasteKey, close: { sheet = nil })
                case .router: RouterPage(connect: connectRouter, paste: pasteKey, close: { sheet = nil })
                case .agree:
                    if let recipient = model.recipient {
                        AgreementPage(recipient: recipient, agree: {
                            recipient.agree()
                            afterSheet = .call
                            sheet = nil
                        }, close: { sheet = nil })
                    }
                case .memo:
                    NavigationStack {
                        NiuMemoPage(available: idle, close: { sheet = nil })
                    }
                    .tint(FlightPalette.blue)
                    .presentationDragIndicator(.visible)
                }
            }
        }
    }

    private func connectRouter() {
        afterSheet = .router
        sheet = nil
    }
    private func pasteKey(_ key: String) async -> String? {
        let trouble = await model.connect(key: key)
        if trouble == nil { sheet = nil }
        return trouble
    }

    /// A tap on the hand for what the owner waits for with the app open: a
    /// finished setup step, a tap that landed, or something that went wrong.
    /// iOS plays none of these in the background or while the microphone is on.
    private var felt: some View {
        home
            .sensoryFeedback(.success, trigger: setup.pairingRevision)
            .sensoryFeedback(.success, trigger: setup.hit) { _, hit in hit }
            .sensoryFeedback(.success, trigger: model.readyForLogin) { _, ready in ready && guided }
            .sensoryFeedback(.success, trigger: model.signedIn) { _, signedIn in signedIn && guided }
            .sensoryFeedback(.error, trigger: (setup.fault ?? model.fault)?.label) { _, code in code != nil }
    }

    /// The pairing and the check after it.
    private var following: some View {
        felt
            .onChange(of: setup.paired) { _, paired in
                model.pairingChanged()
                pendingCheck = paired
                completedSetup = false
            }
            .onAppear {
                // Setup often ends in a restart. Pick it up where it stopped.
                if setup.paired && !completedSetup { pendingCheck = true }
            }
            .onChange(of: setup.pairingRevision) { _, _ in
                // A successful replacement keeps paired == true. It must still
                // invalidate the previous session and verify the new trust.
                model.pairingChanged()
                completedSetup = false
                pendingCheck = true
            }
            .onChange(of: model.needsPairing) { _, needed in
                if needed { completedSetup = false }
            }
            .task(id: pendingCheck && scene == .active && idle && sheet == nil && !showTest) {
                guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest else { return }
                // Returning from Settings can produce more than one activation.
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest,
                    UIApplication.shared.isProtectedDataAvailable
                else { return }
                pendingCheck = false
                model.checkConnection()
            }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        if guided && setup.pairing && setup.listed {
            ToolbarItem(placement: .topBarLeading) {
                Button(approval.back == nil ? "Cancel" : "Back", systemImage: "chevron.backward") {
                    if let back = approval.back { approval = back } else { setup.stop() }
                }
                .accessibilityIdentifier(approval.back == nil ? "flight.stop" : "flight.back")
            }
        }
        if live {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 7) {
                    Circle().fill(FlightPalette.stop).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(elapsed).font(.subheadline.weight(.semibold)).monospacedDigit().fixedSize()
                }
                .padding(.horizontal, 8)
                .accessibilityElement(children: .combine).accessibilityLabel("Call time \(elapsed)")
            }
        }
        if idle {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: Maker.site) { Label("Share NiuDive", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("flight.share")
                library
                tool("Help", "questionmark", id: "flight.help") { sheet = .help }
                tool("Settings", "gearshape", id: "flight.settings") { sheet = .settings }
            }
            if canSkip {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        pendingCheck = false
                        model.dismissError()
                        completedSetup = true
                    }
                    .accessibilityLabel("Close setup").accessibilityIdentifier("flight.skip")
                }
            }
        }
    }
    /// Setup was finished before, and only opened again.
    private var canSkip: Bool {
        guided && setup.paired && model.signedIn && model.supportStep != .offer && !model.needsPairing && !setup.repairSuggested
    }
    private func tool(_ name: LocalizedStringKey, _ icon: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(name, systemImage: icon, action: perform).accessibilityIdentifier(id)
    }

    // Only a generic status belongs on a shared screen.
    private var callMemo: some View {
        Label(model.memoryStatus.local, systemImage: "books.vertical")
            .font(.subheadline).foregroundStyle(FlightPalette.detail)
            .accessibilityIdentifier("flight.memo.status")
    }

    /// A badge while a draft from a call waits for its owner.
    private var library: some View {
        tool(model.hasMemoDraft ? "Review draft" : "Library", "books.vertical", id: "flight.memo") { sheet = .memo }
            .accessibilityHint("Manage memories and call access.")
            .badge(model.hasMemoDraft ? 1 : 0)
    }

    /// The panel covers the lower part of the screen, so its steps go on top.
    private var sharing: Bool { model.phase == .sharing || !model.todo.isEmpty }

    /// The first page: nothing going on, nothing to fix.
    private var resting: Bool { settled && answer == nil && !model.checked }
    /// The water says whose turn it is. While the owner types there is none.
    private var tone: FlightTone? {
        if live { return model.ask != nil ? .gold : writing ? nil : .blue }
        if !idle { return .blue }
        if interrupted || micDenied { return .gold }
        return answer != nil || model.checked ? .green : .blue
    }
    private var logo: CGFloat {
        if sharing || interrupted { return 0 }
        if typeSize.isAccessibilitySize { return live ? 96 : 0 }
        return resting ? 190 : live && model.ask == nil && said == nil ? 180 : 132
    }

    private func stage(logo: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Old and new words share one place, so nothing jumps between them.
            ZStack(alignment: .topLeading) {
                Group {
                    if sharing {
                        VStack(alignment: .leading, spacing: 26) {
                            FlightTitle(title: headline)
                            FlightSteps(steps: model.todo.isEmpty ? SharePanel.steps : model.todo, now: model.todo.isEmpty ? 0 : model.todoNow)
                        }
                    } else {
                        message
                    }
                }
                .id(scenery)
                .transition(reduced ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 16)).animation(FlightMotion.travel(0.45).delay(0.22)),
                    removal: .opacity.animation(.easeOut(duration: 0.2))))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The light around the logo passes behind the words.
            .zIndex(1)
            Spacer(minLength: 16)
            orb(logo)
            Spacer(minLength: 16)
            if resting { Prompts().padding(.bottom, 16) }
            if typeSize.isAccessibilitySize { disclosure(FlightPalette.detail).padding(.bottom, 16) }
        }
        .animation(reduced ? nil : FlightMotion.travel(0.85), value: scenery)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 22)
    }
    /// Changes whenever the page says something else.
    private var scenery: String {
        if let answer { return "answer" + answer }
        if let ask = model.ask, live { return "ask" + ask.text }
        if let said { return "said" + said }
        return headline
    }

    private func orb(_ size: CGFloat) -> some View {
        let glow: FlightTone? = live ? (model.ask == nil ? .blue : .gold) : !idle ? .blue : model.checked ? .green : nil
        return FlightLogo(level: level, live: live, glow: glow, paused: paused)
            .frame(width: size, height: size).opacity(size == 0 ? 0 : 1)
            .contentShape(Circle())
            .rotationEffect(.degrees(turns * 360))
            .onTapGesture {
                writing = false
                reset()
                withAnimation(reduced ? nil : .spring(duration: 0.7, bounce: 0.32)) { turns += 1 }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: turns)
            .frame(maxWidth: .infinity)
    }
    /// Put away the last answer, error or check and return to "Ready when you are".
    private func reset() {
        guard idle else { return }
        withAnimation(reduced ? nil : .smooth(duration: 0.32)) { model.clear() }
    }

    private var headline: String {
        if setup.pairing || setup.busy { return setup.title }
        if model.signingIn { return "Finish signing in" }
        if model.phase == .waking, !model.todo.isEmpty {
            return model.todoNow == model.todo.count - 1 ? "Go back online" : "Connect iPhone controls"
        }
        switch model.phase {
        case .idle:
            if interrupted, let fault = model.fault { return fault.title }
            if micDenied { return "Turn on the microphone" }
            if model.checked { return "iPhone connected" }
            return model.signedIn ? "Say it.\nIt taps." : "Ready when you are"
        case .waking, .connecting: return model.checking ? "Checking your iPhone" : "Starting the call…"
        case .sharing: return "Share your screen"
        case .live: return model.ask == nil ? "Listening" : "Allow this step?"
        case .testing: return "Checking your iPhone"
        case .stopping: return "Ending the call…"
        }
    }
    private var detail: String {
        if setup.pairing || setup.busy { return setup.info }
        if model.signingIn { return "Approve in the browser, then come back here." }
        if interrupted { return model.fault?.message ?? "" }
        if !model.status.isEmpty && model.phase != .idle { return model.status }
        switch model.phase {
        case .idle: return micDenied ? "Allow microphone access in Settings to talk." : model.checked ? ""
            : model.signedIn ? "Ask out loud. NiuDive opens apps, types and taps for you." : "Connect the account that runs the AI, then start talking."
        case .live: return "You can switch apps. Come back to reply or end the call."
        case .waking, .connecting, .testing: return "Keep NiuDive open."
        case .sharing, .stopping: return ""
        }
    }
    @ViewBuilder private var message: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let answer {
                spoken(answer).accessibilityAction(named: "Clear answer", reset).accessibilityIdentifier("flight.answer")
            } else if let ask = model.ask, live {
                FlightTitle(title: headline)
                Text(verbatim: ask.text).font(.title3).lineSpacing(3).privacySensitive()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("flight.ask")
            } else if let said {
                spoken(said).accessibilityIdentifier("flight.said")
            } else {
                if resting { opening } else { FlightTitle(title: headline, words: detail) }
                if interrupted, let fault = model.fault {
                    FaultSteps(fault: fault).padding(.top, 10)
                    HStack(spacing: 18) {
                        FaultDetailsButton(fault: fault, report: model.report)
                        Button("Dismiss", action: model.dismissError)
                            .buttonStyle(FlightTextButton()).accessibilityIdentifier("flight.dismiss")
                    }
                }
            }
        }
    }
    /// The first words anyone sees. The full stop is the logo's gold dot.
    private var opening: some View {
        let words = headline.local
        let dot = words.hasSuffix(".")
        return VStack(alignment: .leading, spacing: 12) {
            let start = Text(verbatim: dot ? String(words.dropLast()) : words), end = Text(verbatim: dot ? "." : "").foregroundStyle(FlightPalette.gold)
            Text("\(start)\(end)")
                .modifier(FlightBig(48)).accessibilityLabel(words).accessibilityAddTraits(.isHeader)
            Text(detail.local).font(.body).foregroundStyle(FlightPalette.detail).lineSpacing(2).frame(maxWidth: 270, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    /// Short answers are big. Long ones are for reading.
    private func spoken(_ words: String) -> some View {
        Group {
            if words.count > 60 {
                Text(verbatim: words).font(words.count > 160 ? .body : .title2.weight(.bold)).lineSpacing(words.count > 160 ? 4 : 1)
            } else {
                Text(verbatim: words).modifier(FlightBig(34, weight: .bold))
            }
        }
        .textSelection(.enabled).privacySensitive()
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var answering: some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 4) {
            TextField("Type a message", text: $draft, prompt: Text("Type a message").foregroundStyle(FlightPalette.ink.opacity(0.6)), axis: .vertical).lineLimit(1...4)
                .focused($writing).submitLabel(.send)
                .onChange(of: draft) { _, text in
                    if text.hasSuffix("\n") { send() }
                }
                .padding(.leading, 18).padding(.vertical, 13)
                .accessibilityIdentifier("flight.reply")
            Button("Send", systemImage: "arrow.up", action: send)
                .labelStyle(.iconOnly).buttonStyle(.borderedProminent).buttonBorderShape(.circle)
                .disabled(empty).padding(6)
                .accessibilityIdentifier("flight.send")
        }
        .glassEffect(.regular.tint(.white.opacity(0.7)).interactive(), in: .rect(cornerRadius: 26))
    }

    @ViewBuilder private var action: some View {
        if live, model.ask != nil {
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            row {
                Button("Don’t Allow") { model.allow(false) }.buttonStyle(FlightButton(.quiet)).accessibilityIdentifier("flight.deny")
                Button("Allow") { model.allow(true) }.buttonStyle(FlightButton(.allow)).accessibilityIdentifier("flight.allow")
            }
            primary("End call", id: "stop", tone: .stop, perform: model.stop)
        } else if live {
            answering
            if !writing { primary("End call", id: "stop", tone: .stop, perform: model.stop) }
        } else if model.phase == .stopping {
            Color.clear.frame(height: 50)
        } else if !idle {
            primary("Cancel", id: "stop") {
                if setup.pairing || setup.busy {
                    setup.stop()
                } else if model.signingIn {
                    model.cancelSignIn()
                } else {
                    model.stop()
                }
            }.disabled(model.supportStep == .installing)
        } else if interrupted, let fault = model.fault, fault.fix == .appSettings {
            primary("Open Settings", id: "settings.open", perform: AppSettings.open)
        } else if interrupted, let fault = model.fault, fault.fix == .pair {
            primary("Pair again", id: "repair", perform: setup.pair)
        } else if !model.signedIn {
            primary(model.brain.missing, id: "connect") { if model.brain == .phone { sheet = .mind } else { model.signIn() } }
        } else if micDenied {
            primary("Open Settings", id: "microphone", perform: AppSettings.open)
        } else {
            HStack(spacing: 10) {
                primary(interrupted ? "Try again" : model.brain.own || model.usesTokenQiao ? "Start talking" : "Start a Call", id: "start", icon: "mic", perform: model.start)
                if !interrupted { SpeakButton() }
            }
        }
    }
    private func primary(_ name: String, id: String, tone: FlightButton.Tone = .primary, icon: String? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                Text(name.local)
            }
        }
        .buttonStyle(FlightButton(tone)).accessibilityIdentifier("flight." + id)
    }
    @ViewBuilder private func disclosure(_ color: Color) -> some View {
        if settled {
            Text((voiceNote ?? who).local)
                .font(.caption).foregroundStyle(color).lineSpacing(1).multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        }
    }
    /// What the selected service receives during a call.
    private var who: String {
        model.recipient?.receives ?? "Your screen and voice stay on this iPhone."
    }
    /// Only while the voice for spoken replies is on its way.
    private var voiceNote: String? {
        if speaks, case .loading = BetterVoice.shared.state { return String(localized: "Getting the voice ready… \(BetterVoice.shared.percent)%") }
        return nil
    }

    /// Control Center, the Action button or Siri. Unfinished setup just stays on screen.
    private func pressed(_ action: CallRequest.Action) async {
        if live {
            if action == .toggle { model.stop() }
            return
        }
        guard model.phase == .idle else { return }
        afterSheet = nil
        sheet = nil
        // A page may be closing, or the last call.
        for _ in 0..<50 where !(model.phase == .idle && UIApplication.shared.applicationState == .active) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !guided, idle, page == nil, !showTest else { return }
        model.start()
    }

    private func finishSheet() {
        let action = afterSheet
        afterSheet = nil
        model.asksAgreement = false
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
            idle, !showTest, page == nil
        else { return }
        switch action {
        // With the check done, the guide itself gets the AI ready.
        case .signIn: if model.brain == .phone { if !model.readyForLogin { sheet = .mind } } else if model.brain.routed { sheet = .router } else { model.signIn() }
        case .router: model.signIn(.mix)
        case .pair: setup.pair()
        case .guide:
            model.pairingChanged()
            completedSetup = false
        case .check: model.checkConnection()
        case .test: showTest = true
        case .call: model.start()
        case .forget: setup.forget()
        case nil: break
        }
    }
}

/// The steps in iOS's own sharing panel.
enum SharePanel {
    static let steps = ["Turn on **Microphone**.", "Choose **Share Entire Screen**.", "Tap outside the panel to close it."]
}

/// Something to say, one idea at a time.
private struct Prompts: View {
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Text("Try “\(Suggestion.all[index].words.local)”").font(.subheadline).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            .multilineTextAlignment(.center)
            .id(index).transition(.opacity)
            // Room for the longest, so nothing jumps.
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .bottom).fixedSize(horizontal: false, vertical: true)
            .task {
                guard !reduced else { return }
                while (try? await Task.sleep(for: .seconds(4))) != nil {
                    withAnimation(.easeInOut(duration: 0.5)) { index = (index + 1) % Suggestion.all.count }
                }
            }
    }
}

/// Replies out loud, beside the button that starts a call.
private struct SpeakButton: View {
    @AppStorage(SpeechChoice.speaks) private var speaks = false
    var body: some View {
        Button { speaks.toggle() } label: {
            Image(systemName: speaks ? "speaker.wave.2.fill" : "speaker.slash").contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(FlightRoundButton())
        .sensoryFeedback(.selection, trigger: speaks)
        .task(id: speaks) { if speaks { BetterVoice.shared.get() } }
        .accessibilityLabel("Speak replies").accessibilityValue(speaks ? "On" : "Off").accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("flight.speak")
    }
}

enum Maker {
    static let coffee = URL(string: "https://buy.stripe.com/28EeVdgx83lS7Z64haeZ201")!
    static let site = URL(string: "https://niudive.com")!
}
