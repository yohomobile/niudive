import Foundation

/// Listening for a TokenQiao call, all on this iPhone.
enum TokenQiaoSpeech {
    /// The language chosen for speech, or the phone's own.
    static var locale: Locale {
        let language = UserDefaults.standard.string(forKey: "NiuMemoSpeechLanguage") ?? ""
        return language.isEmpty ? .current : Locale(identifier: language)
    }
    static func ears() -> any CallEars { PhoneEars(speechLocale: locale) }
    /// Downloads Apple's speech files now, so a first call doesn't wait for
    /// them. Returns what went wrong.
    static func prepare() async -> String? {
        do { try await PhoneEars.install(locale); return nil } catch {
            return (error as? FlightFault)?.message ?? String(localized: "Apple’s speech files for this language couldn’t be downloaded yet.")
        }
    }
}
