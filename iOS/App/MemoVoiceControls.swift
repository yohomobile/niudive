import AVFAudio
import NaturalLanguage
import Observation

@MainActor @Observable private final class MemoPlayback: NSObject, AVSpeechSynthesizerDelegate {
    var current: AVSpeechUtterance?
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if current === utterance { current = nil }
        }
    }
}

@MainActor enum MemoSpeech {
    private static let playback = MemoPlayback()
    static var speaking: Bool { playback.current != nil }
    private static let speaker: AVSpeechSynthesizer = {
        let voice = AVSpeechSynthesizer()
        voice.usesApplicationAudioSession = false
        voice.delegate = playback
        return voice
    }()

    static func stop() {
        guard speaking else { return }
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
