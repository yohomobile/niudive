import AVFAudio
import Observation

/// Plays a few words in a voice, from Settings and never during a call.
@MainActor @Observable final class VoicePreview {
    /// The voice that is being heard or prepared.
    private(set) var playing: String?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?

    /// `sound` is nil for the iPhone's own voice.
    func play(_ id: String, _ words: String, language: String, sound: (() async -> [Float]?)?) {
        stop()
        playing = id
        work = Task {
            if let sound {
                if let samples = await sound(), !Task.isCancelled { start(samples) }
            } else {
                let voice = AVSpeechSynthesizer(), utterance = AVSpeechUtterance(string: words)
                voice.usesApplicationAudioSession = false
                utterance.voice = PhoneVoice.best(for: language)
                synthesizer = voice
                voice.speak(utterance)
            }
            guard !Task.isCancelled else { return }
            // Asked, not told, when it ends. It takes a moment to begin.
            for _ in 0..<150 {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                if player?.isPlaying != true, synthesizer?.isSpeaking != true { break }
            }
            stop()
        }
    }
    func stop() {
        work?.cancel()
        work = nil
        playing = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        guard let player else { return }
        player.stop()
        self.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    private func start(_ samples: [Float]) {
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playback, options: [.mixWithOthers])
            try audio.setActive(true)
            let next = try AVAudioPlayer(data: Self.wave(samples))
            player = next
            next.play()
        } catch {}
    }
    /// 16-bit mono at 24 kHz, as every voice makes it.
    static func wave(_ samples: [Float]) -> Data {
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(Data("RIFF".utf8)); add(36 + bytes); data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(24_000)); add(UInt32(48_000)); add(UInt16(2)); add(UInt16(16))
        data.append(Data("data".utf8)); add(bytes)
        for sample in samples { add(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }
}
