import SwiftUI

/// TokenQiao has a page of its own. Nothing here changes Skydive.
@MainActor struct TokenQiaoPage: View {
    /// Between calls. A running call keeps what it started with.
    let available: Bool
    /// The next call goes somewhere else, or its key is gone.
    let changed: () -> Void
    @AppStorage("NiuMemoSpeechLanguage") private var speechLanguage = ""
    @State private var key = ""
    @State private var model = TokenQiao.model
    @State private var saved = TokenQiaoKey.read() != nil
    @State private var on = TokenQiao.active
    @State private var testing = false
    @State private var result: (good: Bool, text: String)?
    @State private var removing = false

    private var typedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var typedModel: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { available && !testing && (saved || !typedKey.isEmpty) && !typedModel.isEmpty }

    var body: some View {
        ChoicePage(title: "TokenQiao") {
            FlightSection(footer: "An experiment. While it’s on, calls use TokenQiao instead of the AI you picked under Your AI. Picking one there turns this off.") {
                Switch(title: "Use for calls", icon: "phone", on: Binding(get: { on }, set: use))
                    .disabled(!saved || !available || testing).accessibilityIdentifier("tokenqiao.on")
            }
            FlightSection(title: "Account", footer: "The key stays in this iPhone’s Keychain and goes only to api.tokenqiao.com.") {
                Group {
                    SecureField(saved ? "Key saved. Paste a new one to replace it." : "API key", text: $key).accessibilityIdentifier("tokenqiao.key")
                    LabeledContent("Model") {
                        TextField("Model", text: $model).multilineTextAlignment(.trailing).accessibilityIdentifier("tokenqiao.model")
                    }
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(testing || !available)
            }
            FlightSection(footer: "The test sends a drawn keypad and asks for one tap. Your screen isn’t sent.") {
                Button(testing ? "Testing…" : "Save and test") { Task { await test() } }
                    .disabled(!ready).accessibilityIdentifier("tokenqiao.test")
                if let result {
                    Label { Text(verbatim: result.text).textSelection(.enabled) } icon: {
                        Image(systemName: result.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(result.good ? FlightPalette.good : FlightPalette.stop)
                    }
                    .accessibilityIdentifier("tokenqiao.result")
                }
            }
            FlightSection(title: "Listening", footer: "This iPhone turns your speech into text, one language at a time. TokenQiao and the model’s provider get that text, what you type to NiuDive and your shared screen, never your voice or NiuMemo notes.") {
                Picker(selection: $speechLanguage) {
                    Text("System").tag("")
                    Text("English").tag("en-US")
                    Text("普通话").tag("zh-CN")
                    Text("國語").tag("zh-TW")
                } label: {
                    Label("Speech language", systemImage: "waveform")
                }
                .disabled(testing || !available).accessibilityIdentifier("tokenqiao.language")
            }
            if let last = TokenQiao.last {
                FlightSection(title: "Last call") {
                    Text(verbatim: TokenQiao.said.isEmpty ? last : String(localized: "\(last) It said: \(TokenQiao.said)")).font(.subheadline).foregroundStyle(FlightPalette.detail).textSelection(.enabled)
                }
            }
            if saved {
                FlightSection {
                    Button(role: .destructive) { removing = true } label: { FlightRow(title: "Remove key", icon: "trash") }
                        .disabled(testing || !available).accessibilityIdentifier("tokenqiao.remove")
                        .confirmationDialog("Remove the TokenQiao key?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove key", role: .destructive, action: remove)
                        }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func use(_ next: Bool) {
        TokenQiao.on = next
        on = TokenQiao.active
        changed()
    }
    private func remove() {
        guard TokenQiaoKey.clear() else { result = (false, String(localized: "Couldn’t remove the key. Unlock this iPhone and try again.")); return }
        TokenQiao.last = nil
        TokenQiao.said = ""
        saved = false
        result = nil
        use(false)
    }
    /// The name and key as typed are kept first, also when the test fails.
    private func save() -> String? {
        guard TokenQiao.fits(model: typedModel) else { return String(localized: "A model name has no spaces, such as \(TokenQiao.usual).") }
        if !typedKey.isEmpty {
            guard TokenQiao.fits(key: typedKey) else { return String(localized: "That doesn’t look like a key. It has no spaces or line breaks.") }
            guard TokenQiaoKey.write(typedKey) else { return String(localized: "Couldn’t save the key. Unlock this iPhone and try again.") }
            key = ""
            saved = true
        }
        TokenQiao.model = typedModel
        model = typedModel
        changed()
        return nil
    }
    private func test() async {
        guard ready else { return }
        testing = true
        result = nil
        defer { testing = false }
        if let problem = save() { result = (false, problem); return }
        guard let access = TokenQiao.access else { result = (false, String(localized: "Couldn’t read the key. Unlock this iPhone and try again.")); return }
        async let speech = TokenQiaoSpeech.prepare()
        let outcome = await TokenQiaoProbe.run(access)
        let problem = await speech
        let good: Bool, text: String
        switch outcome {
        case .hit(let seconds): (good, text) = (true, Self.worked(access.model, seconds))
        case .turned(let pixels, let seconds):
            TokenQiao.pixels = pixels
            (good, text) = (true, Self.worked(access.model, seconds))
        case .missed(let why): (good, text) = (false, String(localized: "The key works, but \(access.model) didn’t tap the right key.") + " " + why)
        case .failed(let why): (good, text) = (false, why)
        }
        result = (good && problem == nil, text + (problem.map { " " + $0 } ?? ""))
    }
    private static func worked(_ model: String, _ seconds: Double) -> String {
        String(localized: "\(model) tapped the right key after \(String(format: "%.1f", seconds)) s.")
    }
}
