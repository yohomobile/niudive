import Foundation
import Security

/// TokenQiao, an experiment beside Skydive: an OpenAI-compatible relay that the
/// owner pays with their own key. It has its own page, key and call, and is off
/// until they turn it on. Skydive's call knows nothing of it.
enum TokenQiao {
    /// Not in the app for now: no row in Settings, and no call can use it.
    static let offered = false
    static let name = "TokenQiao"
    static let home = "https://api.tokenqiao.com/v1"
    static let usual = "gpt-6.1-sol"

    /// Everything one call needs, as it was when the call began.
    struct Access: Sendable {
        var base = TokenQiao.home
        let key: String, model: String
        /// Whether taps count in pixels of the picture or in thousandths of it.
        let pixels: Bool
        /// GPT sends one step at a time, so its tap can carry the next ones along.
        var chains: Bool { model.hasPrefix("gpt-") }
    }

    private static let onSlot = "tokenqiao-on", modelSlot = "tokenqiao-model", pixelSlot = "tokenqiao-pixels", lastSlot = "tokenqiao-last"
    private static var store: UserDefaults { .standard }
    /// Used for calls instead of Skydive. Changed between calls only.
    static var on: Bool {
        get { store.bool(forKey: onSlot) }
        set { store.set(newValue, forKey: onSlot) }
    }
    static var model: String {
        get { store.string(forKey: modelSlot) ?? usual }
        set {
            guard newValue != model else { return }
            store.set(newValue, forKey: modelSlot)
            store.removeObject(forKey: pixelSlot)
        }
    }
    /// A guess from the name, until the test finds that it counts the other way.
    static var pixels: Bool {
        get { store.object(forKey: pixelSlot) as? Bool ?? ["gpt-", "claude-"].contains(where: model.hasPrefix) }
        set { store.set(newValue, forKey: pixelSlot) }
    }
    /// Whether the next call goes to TokenQiao. Without a key it can't.
    static var active: Bool { offered && on && access != nil }
    static var access: Access? { TokenQiaoKey.read().map { Access(key: $0, model: model, pixels: pixels) } }
    /// What TokenQiao wrote when the last call failed. Gone with the app.
    @MainActor static var said = ""
    /// How the last call went, in counts and seconds. Never what was said.
    static var last: String? {
        get { store.string(forKey: lastSlot) }
        set { store.set(newValue, forKey: lastSlot) }
    }

    static func fits(key: String) -> Bool { !key.isEmpty && key.utf8.count < 400 && !key.contains(where: \.isWhitespace) }
    static func fits(model: String) -> Bool { !model.isEmpty && model.utf8.count < 200 && !model.contains(where: \.isWhitespace) }
}

/// The owner's key, in this iPhone's Keychain with the address it is for. The
/// same place as before build 58, so a key saved then still works. One that
/// was saved for another address isn't read.
enum TokenQiaoKey {
    struct Bound: Codable { let base, key: String }
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "NiuDive") + ".custom-endpoint",
         kSecAttrAccount as String: "key"]
    }
    static func key(in data: Data) -> String? {
        (try? JSONDecoder().decode(Bound.self, from: data)).flatMap { $0.base == TokenQiao.home ? $0.key : nil }
    }
    static func read() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return key(in: data)
    }
    static func write(_ key: String) -> Bool {
        guard let data = try? JSONEncoder().encode(Bound(base: TokenQiao.home, key: key)) else { return false }
        let fields: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(fields) { $1 } as CFDictionary, nil) }
        return status == errSecSuccess
    }
    static func clear() -> Bool { [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(item as CFDictionary)) }
}
