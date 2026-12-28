import AppIntents
import Observation

/// One press of the Action button, or a word to Siri. A second one ends the call.
/// It starts whichever AI its owner picked. Saved shortcuts keep the type's name.
struct StartSkydive: AppIntent {
    static let title: LocalizedStringResource = "Start a Call"
    static let description = IntentDescription("Starts a call from the app you’re in. During a call, it ends the call.")
    /// Unfinished setup or no Wi-Fi brings the app to the front.
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @available(macOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        guard try await !ControlHost.toggle() else { return .result() }
        if systemContext.currentMode.canContinueInForeground { try await continueInForeground(alwaysConfirm: false) }
        CallRequest.shared.ask()
        return .result()
    }
}

#if os(iOS)
// The same start as the button in Control Center.
extension StartSkydive: AudioRecordingIntent, AudioPlaybackIntent, LiveActivityIntent {}
#endif

/// Siri only opens a new foreground voice turn. No terms, speech or memory
/// contents travel through the shortcut and it never toggles a call.
struct AskNiuMemo: AppIntent {
    static let title: LocalizedStringResource = "Ask NiuMemo"
    static let description = IntentDescription("Open NiuDive and speak a memory question or dictate a draft.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    @available(macOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        CallRequest.shared.ask(.memo)
        return .result()
    }
}

struct DiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartSkydive(),
            phrases: ["Start \(.applicationName)", "Start a call with \(.applicationName)", "Talk to \(.applicationName)"],
            shortTitle: "Start a Call",
            systemImageName: "mic.fill")
        AppShortcut(
            intent: AskNiuMemo(),
            phrases: ["Ask NiuMemo in \(.applicationName)", "Search memories with \(.applicationName)"],
            shortTitle: "Ask NiuMemo",
            systemImageName: "books.vertical")
    }
    static let shortcutTileColor: ShortcutTileColor = .navy
}

/// Carries a press to the home screen, which may still be opening.
@MainActor @Observable final class CallRequest {
    enum Action { case toggle, start, memo }
    static let shared = CallRequest()
    private(set) var asked: ContinuousClock.Instant?
    private var action: Action = .toggle
    func ask(_ action: Action = .toggle) {
        self.action = action
        asked = .now
    }
    /// Consume each request once, ignoring stale presses.
    func take() -> Action? {
        defer { asked = nil }
        guard let asked, .now - asked < .seconds(10) else { return nil }
        return action
    }
}
