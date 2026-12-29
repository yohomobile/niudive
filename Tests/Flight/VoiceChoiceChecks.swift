import Foundation

enum SpeechChoice { static let better = "flight.betterVoice" }

/// The iPhone's own voice unless the owner chose another, and only then a download.
@main struct VoiceChoiceChecks {
    static func main() {
        let suite = "voice-" + UUID().uuidString, store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        precondition(VoiceChoice.english(in: store, installed: false) == .iphone)
        precondition(VoiceChoice.chinese(in: store) == .iphone)
        precondition(VoiceChoice.needs(.iphone, .iphone).isEmpty, "nothing is downloaded before a choice")
        // An update doesn't change the voice of a phone that had the original one.
        precondition(VoiceChoice.english(in: store, installed: true) == .dive)
        // Unless that one had taken the app down.
        store.set(false, forKey: SpeechChoice.better)
        precondition(VoiceChoice.english(in: store, installed: true) == .iphone)
        // What was settled at the first launch stays, also when the Chinese voice brings the original one along.
        VoiceChoice.settle(in: store, installed: false)
        store.removeObject(forKey: SpeechChoice.better)
        precondition(VoiceChoice.english(in: store, installed: true) == .iphone)
        VoiceChoice.settle(in: store, installed: true)
        precondition(VoiceChoice.english(in: store, installed: true) == .iphone)
        // A choice goes before all that, and one from another build is no choice.
        store.set("dive", forKey: VoiceChoice.english); store.set("female", forKey: VoiceChoice.chinese)
        precondition(VoiceChoice.english(in: store, installed: false) == .dive && VoiceChoice.chinese(in: store) == .female)
        store.set("other", forKey: VoiceChoice.chinese)
        precondition(VoiceChoice.chinese(in: store) == .iphone)
        precondition(VoiceChoice.needs(.dive, .iphone) == [.dive])
        for voice in [ChineseVoice.male, .female] { precondition(VoiceChoice.needs(.iphone, voice) == [.dive, .mandarin]) }
        print("PASS voice choice: the iPhone's own by default, updates keep the original, downloads only when chosen")
    }
}
