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
                VStack(alignment: .leading, spacing: 10) {
                    field { SecureField(saved ? "Key saved. Paste a new one to replace it." : "API key", text: $key).accessibilityIdentifier("tokenqiao.key") }
                    field { TextField("Model", text: $model).accessibilityIdentifier("tokenqiao.model").accessibilityLabel("Model") }
                }
                .padding(.vertical, 6).disabled(testing || !available)
            }
            FlightSection(footer: "The test sends a drawn keypad and asks for one tap. Your screen isn’t sent.") {
                Button { Task { await test() } } label: { Text(testing ? "Testing…" : "Save and test") }
                    .buttonStyle(FlightButton(.primary)).disabled(!ready).accessibilityIdentifier("tokenqiao.test")
                if let result {
                    Label { Text(verbatim: result.text).textSelection(.enabled) } icon: {
                        Image(systemName: result.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(result.good ? FlightPalette.blue : FlightPalette.stop)
                    }
                    .font(.subheadline).padding(.top, 12).accessibilityIdentifier("tokenqiao.result")
                }
            }
            FlightSection(title: "Listening", footer: "This iPhone turns your speech into text, one language at a time. TokenQiao and the model’s provider get that text, what you type to NiuDive and your shared screen, never your voice or NiuMemo notes.") {
                FlightRow(title: "Speech language", icon: "waveform") {
                    Picker("Speech language", selection: $speechLanguage) {
                        Text("System").tag("")
                        Text("English").tag("en-US")
                        Text("普通话").tag("zh-CN")
                        Text("國語").tag("zh-TW")
                    }.labelsHidden().pickerStyle(.menu).disabled(testing || !available).accessibilityIdentifier("tokenqiao.language")
                }
            }
            if let last = TokenQiao.last {
                FlightSection(title: "Last call") {
                    Text(verbatim: TokenQiao.said.isEmpty ? last : last + " It said: " + TokenQiao.said).font(.subheadline).foregroundStyle(FlightPalette.detail).textSelection(.enabled)
                }
            }
            if saved {
                FlightSection {
                    Button { removing = true } label: { FlightRow(title: "Remove key", icon: "trash").foregroundStyle(FlightPalette.stop) }
                        .buttonStyle(RowButton()).disabled(testing || !available).accessibilityIdentifier("tokenqiao.remove")
                        .confirmationDialog("Remove the TokenQiao key?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove key", role: .destructive, action: remove)
                        }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        content().textInputAutocapitalization(.never).autocorrectionDisabled().padding(.horizontal, 16).flightField()
    }
    private func use(_ next: Bool) {
        TokenQiao.on = next
        on = TokenQiao.active
        changed()
    }
    private func remove() {
        guard TokenQiaoKey.clear() else { result = (false, "Couldn’t remove the key. Unlock this iPhone and try again."); return }
        TokenQiao.last = nil
        TokenQiao.said = ""
        saved = false
        result = nil
        use(false)
    }
    /// The name and key as typed are kept first, also when the test fails.
    private func save() -> String? {
        guard TokenQiao.fits(model: typedModel) else { return "A model name has no spaces, such as \(TokenQiao.usual)." }
        if !typedKey.isEmpty {
            guard TokenQiao.fits(key: typedKey) else { return "That doesn’t look like a key. It has no spaces or line breaks." }
            guard TokenQiaoKey.write(typedKey) else { return "Couldn’t save the key. Unlock this iPhone and try again." }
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
        guard let access = TokenQiao.access else { result = (false, "Couldn’t read the key. Unlock this iPhone and try again."); return }
        async let speech = TokenQiaoSpeech.prepare()
        let outcome = await TokenQiaoProbe.run(access)
        let problem = await speech
        let good: Bool, text: String
        switch outcome {
        case .hit(let seconds): (good, text) = (true, Self.worked(access.model, seconds))
        case .turned(let pixels, let seconds):
            TokenQiao.pixels = pixels
            (good, text) = (true, Self.worked(access.model, seconds))
        case .missed(let why): (good, text) = (false, "The key works, but \(access.model) didn’t tap the right key. " + why)
        case .failed(let why): (good, text) = (false, why)
        }
        result = (good && problem == nil, text + (problem.map { " " + $0 } ?? ""))
    }
    private static func worked(_ model: String, _ seconds: Double) -> String {
        "\(model) tapped the right key after \(String(format: "%.1f", seconds)) s."
    }
}
