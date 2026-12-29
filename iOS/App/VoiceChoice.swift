import AVFAudio
import Foundation

/// Who reads replies in English, or in another language that voice knows.
enum EnglishVoice: String { case iphone, dive }
/// Who reads replies in Chinese.
enum ChineseVoice: String, CaseIterable { case iphone, male, female }

/// The voices the owner chose. The iPhone's own reads until they choose
/// another, and nothing is downloaded before.
enum VoiceChoice {
    static let english = "flight.voice.english", chinese = "flight.voice.chinese"

    /// A phone that already had the original voice, and speaks with it, goes on doing so.
    static func english(in store: UserDefaults, installed: Bool) -> EnglishVoice {
        if let chosen = store.string(forKey: english).flatMap(EnglishVoice.init) { return chosen }
        return installed && store.object(forKey: SpeechChoice.better) as? Bool ?? true ? .dive : .iphone
    }
    /// At launch, before anything is downloaded. The Chinese voice brings the
    /// original one along, and that must not change who reads English.
    static func settle(in store: UserDefaults, installed: Bool) {
        store.set(english(in: store, installed: installed).rawValue, forKey: english)
    }
    static func chinese(in store: UserDefaults) -> ChineseVoice {
        store.string(forKey: chinese).flatMap(ChineseVoice.init) ?? .iphone
    }
    /// What has to be on the phone. The Chinese voice asks the original one
    /// how English names sound.
    static func needs(_ english: EnglishVoice, _ chinese: ChineseVoice) -> [VoicePack] {
        chinese != .iphone ? [.dive, .mandarin] : english == .dive ? [.dive] : []
    }
}

enum VoicePack: CaseIterable { case dive, mandarin }

/// The best voice of the phone's own for a language, such as "en".
enum PhoneVoice {
    static func best(for language: String) -> AVSpeechSynthesisVoice? {
        let home = Locale.preferredLanguages.first ?? "en-US"
        // Never a Cantonese voice for Mandarin because it sounds better.
        let mandarin = UserDefaults.standard.string(forKey: "NiuMemoSpeechLanguage") == "zh-TW" ? "zh-TW" : "zh-CN"
        let found = AVSpeechSynthesisVoice.speechVoices().filter {
            (language != "zh" || $0.language == mandarin) && $0.language.prefix { $0 != "-" } == language && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        let local = found.contains { $0.language == home } ? home : found.first?.language
        let better = found.filter { $0.quality != .default }
            .max { ($0.quality.rawValue, $0.language == local ? 1 : 0) < ($1.quality.rawValue, $1.language == local ? 1 : 0) }
        return better ?? local.flatMap(AVSpeechSynthesisVoice.init(language:))
    }
}
