import AVFAudio
import NaturalLanguage
import Observation

@MainActor @Observable private final class MemoPlayback: NSObject, AVSpeechSynthesizerDelegate {
    var current: AVSpeechUtterance?
    var mandarin: UUID?
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if current === utterance { current = nil }
        }
    }
}

@MainActor enum MemoSpeech {
    private static let playback = MemoPlayback()
    private static let mandarin = MandarinPlayback()
    private static var synthesis: Task<Void, Never>?
    static var speaking: Bool { playback.current != nil || playback.mandarin != nil }
    private static let speaker: AVSpeechSynthesizer = {
        let voice = AVSpeechSynthesizer()
        voice.usesApplicationAudioSession = false
        voice.delegate = playback
        return voice
    }()

    static func stop() {
        guard speaking else { return }
        synthesis?.cancel()
        synthesis = nil
        playback.mandarin = nil
        mandarin.stop()
        playback.current = nil
        speaker.stopSpeaking(at: .immediate)
    }

    static func sayTitles(_ found: [MemoEntry]) {
        let titles = MemoVoiceIntent.recentTitles(found)
        let zh = (UserDefaults.standard.string(forKey: "NiuMemoSpeechLanguage") ?? "").hasPrefix("zh") ||
            (titles.first.map(MemoVoiceIntent.chinese) ?? false)
        let text: String
        if titles.isEmpty {
            text = zh ? "已连接，当前工作区没有可以朗读的近期标题。" : String(localized: "Connected. No recent titles are available to read in this workspace.")
        } else {
            text = zh ? "近期记忆有：" + titles.joined(separator: "、") : String(localized: "Recent memories include \(titles.formatted(.list(type: .and, width: .narrow)))")
        }
        stop()
        if MemoVoiceIntent.chinese(text) {
            let id = UUID()
            playback.mandarin = id
            synthesis = Task {
                let voice = BetterVoice.shared
                let available = voice.reads("zh")
                let sounds = await voice.sounds(for: text, language: "zh")
                guard !Task.isCancelled, playback.mandarin == id else { return }
                synthesis = nil
                if let sounds, mandarin.play(sounds, ended: { playback.mandarin = nil }) {
                    voice.usedMandarinPack(fallback: nil)
                } else {
                    playback.mandarin = nil
                    voice.usedMandarinPack(fallback: sounds != nil ? .playback : available ? .synthesis : .unavailable)
                    speakWithSystem(text)
                }
            }
            return
        }
        speakWithSystem(text)
    }

    private static func speakWithSystem(_ text: String) {
        let line = AVSpeechUtterance(string: text)
        if MemoVoiceIntent.chinese(text) {
            line.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        } else if let language = NLLanguageRecognizer.dominantLanguage(for: text) {
            line.voice = AVSpeechSynthesisVoice(language: language.rawValue)
        }
        playback.current = line
        speaker.speak(line)
    }
}
