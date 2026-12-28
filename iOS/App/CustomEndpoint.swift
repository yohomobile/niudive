// NiuDive custom endpoint
//
// An OpenAI-compatible chat completions endpoint the owner names instead of
// OpenRouter: a provider's own API (DeepSeek, Kimi, GLM) or a relay with its
// own key. Everything for it lives here. The six Router files only ask
// `CustomEndpoint.active` and branch; with no custom endpoint chosen, every one
// of them does exactly what it did before.
//
// Known limits of v1:
// - OpenAI chat completions only. Endpoints that speak Anthropic's Messages
//   format (some Claude relays) are not supported.
// - Live speech recognition is OpenRouter's own (wss://openrouter.ai/api/alpha/realtime).
//   With a custom endpoint, calls listen with Apple's speech recognition on
//   this iPhone (`PhoneEars`) instead, and nothing is sent to OpenRouter.
// - No model list and no credit check: those are OpenRouter's own APIs. The
//   one-tap test under Your AI › Advanced decides whether a model works.
// - The request has OpenAI's own fields only (`RouterSetup.options(outside:)`).
//   Claude through TokenQiao needs the Messages format, so it doesn't work yet.
import Foundation
import Security
import SwiftUI

/// Where the vision model is asked, when it isn't OpenRouter.
struct CustomEndpoint: Codable, Equatable, Sendable {
    /// Up to and including the version, such as `https://api.deepseek.com/v1`,
    /// without a slash at the end.
    var base: String
    /// The model's name on that endpoint, such as `deepseek-chat`.
    var model: String

    /// One the owner can fill in with a tap. The key is always theirs to paste.
    struct Known: Identifiable, Sendable { let name, base, model: String; var id: String { base } }
    static let known = [Known(name: "TokenQiao", base: "https://api.tokenqiao.com/v1", model: "gpt-6.1-sol")]

    /// `<base>/chat/completions`.
    var completions: URL? { URL(string: base + "/chat/completions") }
    var host: String { URL(string: base)?.host ?? base }
    /// The model as the rest of the app knows one. Tap positions follow the
    /// same guess as a named OpenRouter model; the one-tap test corrects it.
    var hands: RouterModel {
        var hands = RouterModel.named(model)
        hands.name = model
        hands.maker = host
        return hands
    }

    // MARK: Which one is in use

    private static let sourceSlot = "niudive-endpoint-source", configSlot = "niudive-custom-endpoint"
    /// The last one saved, in use or not. Never holds the key.
    static var saved: CustomEndpoint? {
        UserDefaults.standard.data(forKey: configSlot).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
    /// Nil means OpenRouter, the way it always was.
    static var active: CustomEndpoint? {
        UserDefaults.standard.string(forKey: sourceSlot) == "custom" ? saved : nil
    }
    private static func store(_ endpoint: CustomEndpoint?, on: Bool) {
        if let endpoint { UserDefaults.standard.set(try? JSONEncoder().encode(endpoint), forKey: configSlot) }
        if on { UserDefaults.standard.set("custom", forKey: sourceSlot) } else { UserDefaults.standard.removeObject(forKey: sourceSlot) }
    }
    /// Back to OpenRouter. The custom endpoint and its key stay saved.
    static func leave() {
        guard active != nil else { return }
        store(nil, on: false)
    }
    /// A different model on the endpoint in use, from Advanced.
    static func choose(model: String) {
        guard var endpoint = active else { return }
        endpoint.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        store(endpoint, on: true)
    }

    // MARK: Switching, together with the owner's paste flow

    /// What was in use before `adopt`, to put back if the key isn't taken.
    struct Before { fileprivate let endpoint: CustomEndpoint?; fileprivate let on: Bool }
    /// The key that is on its way through `RouterCatalog.accepts` and
    /// `RouterVault.write`. Only kept in memory, until it is saved or turned down.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var staged: String?
    /// Makes this the one in use and marks the key, so the paste flow checks
    /// it here and saves it in this endpoint's own Keychain item.
    static func adopt(_ endpoint: CustomEndpoint, key: String) -> Before {
        let before = Before(endpoint: saved, on: active != nil)
        CustomVault.bind()
        store(endpoint, on: true)
        lock.withLock { staged = key.trimmingCharacters(in: .whitespacesAndNewlines) }
        return before
    }
    static func restore(_ before: Before) {
        lock.withLock { staged = nil }
        if let endpoint = before.endpoint { store(endpoint, on: before.on) } else {
            UserDefaults.standard.removeObject(forKey: configSlot)
            store(nil, on: false)
        }
    }
    /// Whether this key is the one being added for the custom endpoint.
    static func claims(_ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return active != nil && lock.withLock { staged == key }
    }
    fileprivate static var changing: Bool { lock.withLock { staged != nil } }
    fileprivate static func settle() { lock.withLock { staged = nil } }

    // MARK: Checking what the owner typed

    /// A tidy endpoint, or what is wrong with it. Accepts the full
    /// `…/chat/completions` address too.
    static func make(base: String, model: String) -> Result<CustomEndpoint, Problem> {
        var base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.lowercased().hasSuffix("/chat/completions") { base.removeLast("/chat/completions".count) }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URLComponents(string: base), url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil, base.utf8.count < 400 else {
            return .failure(Problem("Enter the endpoint’s base URL, starting with https://, such as https://api.deepseek.com/v1."))
        }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count < 200, !model.contains(where: \.isWhitespace) else {
            return .failure(Problem("Enter the model ID the endpoint uses, such as deepseek-chat."))
        }
        return .success(CustomEndpoint(base: base, model: model))
    }
    /// Not empty, and short enough for a key. No prefix is required.
    static func fits(key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty && key.utf8.count < 400 && !key.contains(where: \.isNewline)
    }
    struct Problem: Error { let message: String; init(_ message: String) { self.message = message } }

    // MARK: Talking to it

    /// One small request with the key, so a wrong address, a refused key and
    /// an unknown model each get their own answer before anything is saved.
    func verify(_ key: String) async throws {
        guard let url = completions else { throw GlideError.account("The custom endpoint’s address isn’t valid.") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": model, "messages": [["role": "user", "content": "Reply with OK."]], "stream": false]
        if model.range(of: #"(?:^|/)(?:gpt-|o\d)"#, options: .regularExpression) == nil { body["max_tokens"] = 16 }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let reply: (Data, URLResponse)
        do { reply = try await StraightOnly.session.data(for: request) } catch {
            throw GlideError(Self.unreachable)
        }
        let (data, response) = reply
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw GlideError.account(Self.trouble(status: status, said: Self.said(data))) }
    }
    static let unreachable = "Couldn’t reach the custom endpoint. Check the base URL and your connection."
    /// The endpoint's own words about an error, if it gave any.
    static func said(_ data: Data) -> String? {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let words = (answer?["error"] as? [String: Any])?["message"] as? String ?? answer?["message"] as? String ?? answer?["error"] as? String
        return words.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
    }
    /// Says whether the key was refused or the model didn't work.
    static func trouble(status: Int, said words: String?) -> String {
        let detail = words.map { " It says: " + $0 } ?? " (HTTP \(status))"
        switch status {
        case 401, 403: return "The custom endpoint rejected the key." + detail
        case 404 where words == nil: return "Nothing answered at that address. Check the base URL." + detail
        default: return "The model test failed." + detail
        }
    }
    /// What a refused step means, for `RouterCall.Refusal`.
    static func refusal(_ status: Int) -> FlightFault? {
        guard let endpoint = active else { return nil }
        let name = endpoint.host
        switch status {
        case 401, 403: return .account("The custom endpoint rejected the key. Add it again under More options.", at: name)
        case 400, 404, 422: return .service("The model test failed: the endpoint turned down the model or its settings. Look under Your AI, Advanced.", by: name)
        case 402: return .service("The custom endpoint says the account has no credit left.", by: name)
        case 429: return .service("The custom endpoint is busy or over its limit. Wait a minute and try again.", by: name)
        default: return FlightFault.service("The custom endpoint couldn’t do that step.", by: name).traced("HTTP \(status)")
        }
    }
}

/// A key with the one address it is for, as it is kept.
struct BoundKey: Codable, Equatable {
    let base, key: String
    /// Nil for any other address. A key from before this was kept on its own,
    /// and belongs to the address that was saved then.
    static func key(in data: Data, for base: String, changing: Bool) -> String? {
        if let bound = try? JSONDecoder().decode(Self.self, from: data) { return bound.base == base ? bound.key : nil }
        return changing ? nil : String(data: data, encoding: .utf8)
    }
}

/// The custom endpoint's key. Its own Keychain item, apart from OpenRouter's,
/// so neither replaces the other. It goes only to the endpoint's own address.
enum CustomVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MobileDive") + ".custom-endpoint",
         kSecAttrAccount as String: "key"]
    }
    static func read() -> String? {
        guard let base = CustomEndpoint.active?.base, let data = stored() else { return nil }
        return BoundKey.key(in: data, for: base, changing: CustomEndpoint.changing)
    }
    /// Before another address is chosen, an older key is tied to its own.
    fileprivate static func bind() {
        guard let base = CustomEndpoint.saved?.base, let data = stored(), (try? JSONDecoder().decode(BoundKey.self, from: data)) == nil,
              let key = String(data: data, encoding: .utf8) else { return }
        _ = store(BoundKey(base: base, key: key))
    }
    private static func stored() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return data
    }
    private static func store(_ bound: BoundKey) -> Bool {
        guard let data = try? JSONEncoder().encode(bound) else { return false }
        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) }
        return status == errSecSuccess
    }
    static func write(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CustomEndpoint.fits(key: key) else { throw GlideError.account("That key is empty or too long.") }
        guard let base = CustomEndpoint.active?.base, store(BoundKey(base: base, key: key)) else { throw GlideError.account("Unlock your phone to save the key.") }
        CustomEndpoint.settle()
    }
    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GlideError.account("Couldn’t remove the saved key. Unlock your iPhone and try again.")
        }
    }
}

/// Base URL, key and model for an OpenAI-compatible endpoint. Saving goes
/// through the same paste flow as an OpenRouter key, so the app switches to it
/// the same way.
struct CustomEndpointPage: View {
    let paste: (String) async -> String?
    @State private var base = CustomEndpoint.saved?.base ?? ""
    @State private var model = CustomEndpoint.saved?.model ?? ""
    @State private var key = ""
    @State private var trouble: String?
    @State private var checking = false

    var body: some View {
        ChoicePage(title: "Custom endpoint") {
            FlightTitle(title: "Custom endpoint (OpenAI-compatible)",
                        words: "A provider’s own API, such as DeepSeek, Kimi or GLM, or a relay with its own key. Experimental.")
            FlightSection(footer: "Fills in the address and a model. Paste your own key below.") {
                ForEach(CustomEndpoint.known) { one in
                    Button { base = one.base; model = one.model; trouble = nil } label: {
                        FlightRow(title: LocalizedStringKey(one.name), note: LocalizedStringKey(one.model), icon: base == one.base ? "checkmark.circle.fill" : "arrow.triangle.branch")
                    }
                    .buttonStyle(RowButton()).accessibilityIdentifier("custom.known." + one.name.lowercased())
                }
            }
            FlightSection(title: "Base URL", footer: "Up to the version, such as https://api.deepseek.com/v1. Requests go to …/chat/completions.") {
                field("https://api.example.com/v1", text: $base, id: "custom.base")
            }
            FlightSection(title: "API key", footer: "Kept in this iPhone’s Keychain, apart from an OpenRouter key. Sent only to this address.") {
                SecureField("Paste the key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.body.monospaced()).padding(.horizontal, 18).frame(minHeight: 54).accessibilityIdentifier("custom.key")
            }
            FlightSection(title: "Model ID", footer: "It has to see pictures and use tools. Test it under Your AI, Advanced.") {
                field("deepseek-chat", text: $model, id: "custom.model")
            }
            FlightSection(footer: "Listening uses Apple’s speech recognition on this iPhone, since live speech is OpenRouter’s own. The model sees your screen.") {
                FlightRow(title: "What is shared", note: "Your model’s provider sees the screen.", icon: "eye")
            }
        } bottom: {
            VStack(spacing: 6) {
                if let trouble {
                    Text(trouble).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.bottom, 4)
                        .accessibilityIdentifier("custom.trouble")
                }
                Button(checking ? "Checking…" : "Save and use", action: save).buttonStyle(FlightButton()).disabled(checking)
                    .accessibilityIdentifier("custom.save")
            }
            .frame(maxWidth: 480).frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 6)
        }
        .scrollDismissesKeyboard(.interactively)
    }
    private func field(_ prompt: String, text: Binding<String>, id: String) -> some View {
        TextField(prompt, text: text).font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
            .keyboardType(.URL).padding(.horizontal, 18).frame(minHeight: 54).accessibilityIdentifier(id)
    }
    private func save() {
        let endpoint: CustomEndpoint
        switch CustomEndpoint.make(base: base, model: model) {
        case .failure(let problem): trouble = problem.message; return
        case .success(let made): endpoint = made
        }
        guard CustomEndpoint.fits(key: key) else { trouble = "Paste the endpoint’s API key first."; return }
        checking = true
        trouble = nil
        let before = CustomEndpoint.adopt(endpoint, key: key)
        Task {
            // FlightLive checks it through RouterCatalog.accepts, saves it through
            // RouterVault.write and switches to it, as for an OpenRouter key.
            let said = await paste(key)
            if let said { CustomEndpoint.restore(before) } else { key = "" }
            trouble = said
            checking = false
        }
    }
}
