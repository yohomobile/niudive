import Foundation

/// iOS interprets physical key positions using the active hardware layout.
/// Only the owner selects a layout. Commands always carry text, never HID usages.
struct TypingLayout: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let keys: [String: [UInt16]]
    /// The name in the owner's language, as macOS writes it. The AI gets `name`.
    var title: String {
        Bundle.main.localizedString(forKey: name, value: name, table: id == Self.screen.id ? nil : "Keyboards")
    }

    static let preference = "flight.keyboardLayout"
    static let defaultID = "en-t-k0-osx"
    static let screen = Self(id: "screen", name: "On-screen keyboard", keys: [:])
    static let layouts: [Self] = {
        guard let file = Bundle.main.url(forResource: "KeyboardLayouts", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let maps = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return maps.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }()

    /// The likeliest match for a keyboard bought where this iPhone's language is
    /// spoken. Only offered. Its owner still picks.
    static var suggested: Self { suggested(for: Locale.preferredLanguages.first ?? "en") }
    static func suggested(for language: String) -> Self {
        let locale = Locale(identifier: language), code = locale.language.languageCode?.identifier ?? "en"
        var names = [String]()
        if let region = locale.region?.identifier { names.append("\(code)-\(region)") }
        if let script = locale.language.script?.identifier { names.append("\(code)-\(script)") }
        names.append(code == "no" ? "nb" : code)
        // The plain name is the older F keyboard.
        if code == "tr" { return selected("tr-t-k0-osx-qwerty-var") }
        for name in names {
            if let found = layouts.first(where: { $0.id == "\(name)-t-k0-osx" })
                ?? layouts.first(where: { $0.id.hasPrefix("\(name)-t-k0-osx") }) { return found }
        }
        // Chinese, Japanese and the rest are typed on a US keyboard, or near it.
        return selected(defaultID)
    }

    static func selected(_ id: String) -> Self {
        layouts.first { $0.id == id } ?? screen
    }
    static var current: Self {
        selected(UserDefaults.standard.string(forKey: preference) ?? defaultID)
    }

    /// Keep a dead key and its base letter together. Never type a partial match.
    func strokes(for text: String) -> [UInt16]? {
        var result = [UInt16]()
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            guard let sequence = keys[String(scalar)] else { return nil }
            result += sequence
        }
        return result.isEmpty ? nil : result
    }

    /// Goes into the prompt, so it stays short.
    var instructions: String {
        if id == Self.screen.id {
            return "To type, tap the keys and suggestions of the keyboard on screen. If none shows, ask the owner to open it."
        }
        return (id == Self.defaultID ? "" : "Text is typed on a \(name) keyboard. ") + "If text can't be typed, tap its keys on the keyboard on screen."
    }
    /// Why a text wasn't typed. Nothing is typed unless all of it can be.
    func refusal(_ text: String) -> String {
        let missing = text.precomposedStringWithCanonicalMapping.filter { $0 != "\n" && strokes(for: String($0)) == nil }
        guard !missing.isEmpty else { return "This text can't be typed." }
        let letters = missing.prefix(6).map(String.init).joined(separator: " ")
        return "Nothing was typed. The \(name) keyboard doesn't have \(letters). Use plain letters if that is just as good, or tap the keys on screen."
    }
}
