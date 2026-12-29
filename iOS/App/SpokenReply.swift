import AVFAudio
import Foundation
import NaturalLanguage

/// Reads Skydive's answers out loud, with the better voice or the phone's own.
/// A call started in the background may have no app-managed audio session.
/// In that case iOS routes the synthesizer's speech independently.
/// The shared microphone has no echo cancelling. Skydive hears the voice too,
/// unless its owner chose to pause the microphone until it has finished.
@MainActor final class SpokenReply {
    private var synthesizer = SpokenReply.fresh()
    private var synthesizerUsesSystem = false
    private var systemSpeech = false
    private var playbackFailed = false
    private let microphone: MicRoute
    private var voices = [String: AVSpeechSynthesisVoice]()
    private var turn: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private static let sound = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    /// When the better voice's last sound ends.
    private var until = 0.0
    /// What has been handed to a voice since the last silence.
    private var voiced = ""
    /// Seconds and sound levels, for the report. Never the words.
    var onSpoken: ((String) -> Void)?

    init(_ microphone: MicRoute) {
        self.microphone = microphone
    }
    private static func fresh(systemSpeech: Bool = false) -> AVSpeechSynthesizer {
        let next = AVSpeechSynthesizer()
        next.usesApplicationAudioSession = !systemSpeech
        return next
    }
    @discardableResult func begin(systemSpeech: Bool) -> Bool {
        if self.systemSpeech != systemSpeech {
            if readingMemory { stop() }
            self.systemSpeech = systemSpeech
        }
        playbackFailed = false
        prepare()
        return !systemSpeech && engine?.isRunning == true && player?.isPlaying == true
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    /// An answer is being read out. Never longer than any voice needs.
    private var memorySpeech: UUID?
    /// A private buffer keeps the microphone muted until it has actually
    /// played, including any latency on the selected output route.
    private var privateBuffer: UUID?
    var readingMemory: Bool { memorySpeech != nil }
    /// Nothing the owner says is heard now, not even "stop".
    var deaf: Bool { readingMemory && !listens }
    private var listens = false
    var talking: Bool { readingMemory || !voiced.isEmpty }
    private var speaking: Bool { synthesizer.isSpeaking || now < until }
    /// Nothing leaks back into the microphone from these.
    private static var inEar: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        return !outputs.isEmpty && outputs.allSatisfy { [.headphones, .bluetoothHFP, .bluetoothLE].contains($0) }
    }

    /// Called when playback becomes available and again after interruptions.
    func prepare(forMemory: Bool = false) {
        guard !systemSpeech, !playbackFailed, SpeechChoice.aloud || forMemory,
              engine?.isRunning != true || player?.isPlaying != true else { return }
        // A stopped engine can restart and still play nothing. Use a new one.
        engine?.stop()
        engine = nil
        player = nil
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        do {
            try engine.connectNode(player, to: engine.mainMixerNode, format: Self.sound)
            try engine.start()
            try player.playAudio()
        } catch {
            playbackFailed = true
            engine.stop()
            return
        }
        self.engine = engine
        self.player = player
        if !forMemory { BetterVoice.shared.warm() }
    }
    /// The call is over.
    func finish() {
        stop()
        engine?.stop()
        engine = nil
        player = nil
        playbackFailed = false
    }

    func say(_ text: String, forceMute: Bool = false) {
        guard !readingMemory, SpeechChoice.aloud else { return }
        prepare()
        // An answer that grew carries on. A new one replaces the old.
        let more = speaking && !voiced.isEmpty && text.hasPrefix(voiced)
        let words = (more ? String(text.dropFirst(voiced.count)) : text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        turn?.cancel()
        if !more { hush() }
        // A system-managed voice may be using a different output route.
        let inEar = canPlayPack && Self.inEar, open = !forceMute && (inEar || SpeechChoice.open)
        microphone.speaking(muted: !open)
        // Asked, not told, when it ends. A missed callback would leave
        // Skydive deaf for the rest of the call.
        turn = Task { [weak self] in
            guard let self else { return }
            let start = now, language = Self.language(of: words)
            let sounds = canPlayPack ? await BetterVoice.shared.sounds(for: words, language: language) : nil
            guard !Task.isCancelled else { return }
            let thought = now - start
            let packed = playOrSpeak(words, language: language, sounds: sounds)
            voiced = text
            // Longer than any voice needs, in case one never says it is done.
            let limit = max(until, now + 3 + 0.3 * Double(text.count))
            repeat { do { try await Task.sleep(for: .milliseconds(80)) } catch { return } }
                while now - start < thought + 0.5 || (speaking && now < limit)
            // The room still echoes for a moment.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            voiced = ""
            onSpoken?(String(format: "%.1f s · %@ voice after %d ms · %@ · microphone %@ · %@", now - start - thought, packed ? "better" : "basic",
                             Int(thought * 1000), inEar ? "headphones" : "speaker", open ? "open" : "paused", microphone.listening()))
        }
    }

    /// Owner opted in separately. Keep the whole answer off both the call
    /// microphone and the normal reply / notification / reporting paths.
    func sayMemory(_ line: String) async {
        guard !Task.isCancelled, !line.isEmpty else { return }
        turn?.cancel()
        turn = nil
        hush()
        let id = UUID()
        memorySpeech = id
        let language = Self.language(of: line)
        if language == "zh", BetterVoice.shared.reads(language) { prepare(forMemory: true) }
        // In the owner's ear it can't come back through the microphone, so a
        // stop can be heard. A loudspeaker would be taken for the owner.
        listens = canPlayPack && Self.inEar
        microphone.speaking(muted: !listens)
        defer { if memorySpeech == id { stop() } }

        // Call memory has separate playback consent. Only the offline
        // Mandarin pack receives private text. Other languages use iOS.
        var sounds: [[Float]]?
        if language == "zh", canPlayPack {
            sounds = await BetterVoice.shared.sounds(for: line, language: language)
        }
        guard memorySpeech == id, !Task.isCancelled else { return }
        let packed = playOrSpeak(line, language: language, sounds: sounds, privateID: id)
        let start = now, limit = packed ? until + 3 : start + 5 + Double(line.count) * 0.5
        while memorySpeech == id, now < limit {
            if packed {
                guard privateBuffer == id else { break }
            } else if now >= start + 0.6 && !synthesizer.isSpeaking { break }
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
        }
        guard memorySpeech == id else { return }
        if privateBuffer != nil || synthesizer.isSpeaking { hush() }
        try? await Task.sleep(for: .milliseconds(300))
    }

    func stop() {
        memorySpeech = nil
        turn?.cancel()
        turn = nil
        hush()
        _ = microphone.listening()
    }
    private func hush() {
        voiced = ""
        if privateBuffer != nil || now < until {
            privateBuffer = nil
            until = 0
            player?.stop()
            try? player?.playAudio()
        }
        if synthesizer.isSpeaking {
            // One that is cut off and spoken to again can claim to be
            // speaking for good. Start over with another.
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = Self.fresh(systemSpeech: synthesizerUsesSystem)
        }
    }
    /// Enqueue a complete reply or use iOS for the whole utterance. A
    /// missing audio buffer must never silently drop part of an answer.
    private func playOrSpeak(_ text: String, language: String, sounds: [[Float]]?, privateID: UUID? = nil) -> Bool {
        let packed = schedule(sounds, privateID: privateID)
        if language == "zh" {
            let fallback: BetterVoice.MandarinFallback?
            if packed { fallback = nil }
            else if BetterVoice.shared.mandarinState == .failed { fallback = .synthesis }
            else if BetterVoice.shared.mandarinState != .ready { fallback = .unavailable }
            else if !canPlayPack || sounds != nil { fallback = .playback }
            else { fallback = .synthesis }
            BetterVoice.shared.usedMandarinPack(fallback: fallback)
        }
        if !packed {
            let useSystem = !canPlayPack
            if synthesizerUsesSystem != useSystem {
                synthesizer.stopSpeaking(at: .immediate)
                synthesizer = Self.fresh(systemSpeech: useSystem)
                synthesizerUsesSystem = useSystem
            }
            if privateID != nil, useSystem {
                listens = false
                microphone.speaking(muted: true)
            }
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = voice(for: language)
            synthesizer.speak(utterance)
        }
        return packed
    }

    private var canPlayPack: Bool { !systemSpeech && engine?.isRunning == true && player?.isPlaying == true }

    private func schedule(_ sounds: [[Float]]?, privateID: UUID?) -> Bool {
        guard !systemSpeech, engine?.isRunning == true, let player, player.isPlaying,
              let sounds, !sounds.isEmpty else { return false }
        var buffers = [AVAudioPCMBuffer]()
        for sound in sounds {
            guard !sound.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: Self.sound,
                frameCapacity: AVAudioFrameCount(sound.count)), let channel = buffer.floatChannelData?[0] else { return false }
            buffer.frameLength = buffer.frameCapacity
            sound.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: sound.count) }
            buffers.append(buffer)
        }
        for (index, buffer) in buffers.enumerated() {
            if let privateID, index == buffers.count - 1 {
                privateBuffer = privateID
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.privateBuffer == privateID else { return }
                        self.privateBuffer = nil
                    }
                }
            } else {
                player.scheduleBuffer(buffer, completionHandler: nil)
            }
            until = max(until, now) + Double(buffer.frameLength) / Self.sound.sampleRate
        }
        return true
    }

    /// Such as "en". Short replies usually use the owner's language.
    private static func language(of text: String, preferredLanguage: String = Locale.preferredLanguages.first ?? "en-US") -> String {
        // Explicit Script excludes shared punctuation like 。 and 、,
        // which otherwise match Kana and can send short replies to English.
        if text.range(of: #"\p{sc=Han}"#, options: .regularExpression) != nil,
           text.range(of: #"\p{sc=Hiragana}|\p{sc=Katakana}"#, options: .regularExpression) == nil {
            return "zh"
        }
        let guess = text.count < 12 ? nil : NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        return String((guess ?? preferredLanguage).prefix { $0 != "-" })
    }
    /// The best voice of the phone's own for a language.
    private func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if let known = voices[language] { return known }
        let home = Locale.preferredLanguages.first ?? "en-US"
        // A high-quality Cantonese voice should never win a Mandarin
        // fallback solely because both use the same language prefix.
        let mandarin = UserDefaults.standard.string(forKey: "NiuMemoSpeechLanguage") == "zh-TW" ? "zh-TW" : "zh-CN"
        if language == "zh", let voice = AVSpeechSynthesisVoice(language: mandarin) {
            voices[language] = voice
            return voice
        }
        let found = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.prefix { $0 != "-" } == language && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        let local = found.contains { $0.language == home } ? home : found.first?.language
        let better = found.filter { $0.quality != .default }
            .max { ($0.quality.rawValue, $0.language == local ? 1 : 0) < ($1.quality.rawValue, $1.language == local ? 1 : 0) }
        let chosen = better ?? local.flatMap(AVSpeechSynthesisVoice.init(language:))
        voices[language] = chosen
        return chosen
    }
}
