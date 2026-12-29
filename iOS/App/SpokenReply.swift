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
    private var systemSpeech = false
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
    /// More of an answer is on its way from a voice that makes it in pieces.
    private var following = false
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
            self.systemSpeech = systemSpeech
            synthesizer = Self.fresh(systemSpeech: systemSpeech)
        }
        prepare()
        return !systemSpeech && engine?.isRunning == true && player?.isPlaying == true
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    /// An answer is being read out. Never longer than any voice needs.
    var talking: Bool { !voiced.isEmpty }
    private var speaking: Bool { synthesizer.isSpeaking || now < until }
    /// Nothing leaks back into the microphone from these.
    private static var inEar: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        return !outputs.isEmpty && outputs.allSatisfy { [.headphones, .bluetoothHFP, .bluetoothLE].contains($0) }
    }

    /// Called when playback becomes available and again after interruptions.
    func prepare() {
        guard !systemSpeech, SpeechChoice.aloud,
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
            engine.stop()
            return
        }
        self.engine = engine
        self.player = player
        BetterVoice.shared.warm()
    }
    /// The call is over.
    func finish() {
        stop()
        engine?.stop()
        engine = nil
        player = nil
        // The owner may get a better one before the next call.
        voices = [:]
    }

    func say(_ text: String) {
        guard SpeechChoice.aloud else { return }
        prepare()
        if !systemSpeech && (engine?.isRunning != true || player?.isPlaying != true) {
            begin(systemSpeech: true)
        }
        // An answer that grew carries on. A new one replaces the old.
        let more = (speaking || following) && !voiced.isEmpty && text.hasPrefix(voiced)
        let words = (more ? String(text.dropFirst(voiced.count)) : text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        turn?.cancel()
        if !more { hush() }
        following = true
        // A system-managed voice may be using a different output route.
        let inEar = !systemSpeech && Self.inEar, open = inEar || SpeechChoice.open
        microphone.speaking(muted: !open)
        // Asked, not told, when it ends. A missed callback would leave
        // Skydive deaf for the rest of the call.
        turn = Task { [weak self] in
            guard let self else { return }
            let start = now, language = Self.language(of: words)
            let pieces = systemSpeech ? [words] : BetterVoice.shared.pieces(of: words, language: language)
            let sound = systemSpeech ? nil : await BetterVoice.shared.sound(for: pieces[0], language: language)
            guard !Task.isCancelled else { return }
            let thought = now - start
            guard await silent(iphone: sound != nil) else { return }
            if let sound { play(sound) } else { speak(words, language) }
            if sound != nil, pieces.count > 1, let place = text.range(of: words, options: .backwards) {
                voiced = text[..<place.lowerBound] + pieces[0]
                guard await follow(pieces.dropFirst(), language) else { return }
            }
            voiced = text
            following = false
            let handed = now
            // Longer than any voice needs, in case one never says it is done.
            let limit = max(until, now + 3 + 0.3 * Double(text.count))
            repeat { do { try await Task.sleep(for: .milliseconds(80)) } catch { return } }
                while now - handed < 0.5 || (speaking && now < limit)
            // The room still echoes for a moment.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            voiced = ""
            onSpoken?(String(format: "%.1f s · %@ voice after %d ms · %@ · microphone %@ · %@", now - start - thought, sound == nil ? "basic" : "better",
                             Int(thought * 1000), inEar ? "headphones" : "speaker", open ? "open" : "paused", microphone.listening()))
        }
    }

    func stop() {
        turn?.cancel()
        turn = nil
        hush()
        _ = microphone.listening()
    }
    private func hush() {
        voiced = ""
        following = false
        if now < until {
            until = 0
            player?.stop()
            try? player?.playAudio()
        }
        if synthesizer.isSpeaking {
            // One that is cut off and spoken to again can claim to be
            // speaking for good. Start over with another.
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = Self.fresh(systemSpeech: systemSpeech)
        }
    }
    private func speak(_ words: String, _ language: String) {
        let utterance = AVSpeechUtterance(string: words)
        utterance.voice = voice(for: language)
        synthesizer.speak(utterance)
    }
    /// The two voices don't know of each other. One waits for the other to
    /// finish what came before, but not for ever. False when something else is
    /// to be said instead.
    private func silent(iphone: Bool) async -> Bool {
        let limit = now + 3 + 0.3 * Double(voiced.count)
        while iphone ? synthesizer.isSpeaking && now < limit : now < until {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return false }
        }
        return true
    }
    /// The rest of a long answer, each piece as soon as it's made. False when
    /// something else is to be said instead.
    private func follow(_ pieces: ArraySlice<String>, _ language: String) async -> Bool {
        for (index, piece) in zip(pieces.indices, pieces) {
            let sound = await BetterVoice.shared.sound(for: piece, language: language)
            guard !Task.isCancelled else { return false }
            guard let sound else {
                // The phone's own voice says what is left, after what is playing.
                guard await silent(iphone: false) else { return false }
                speak(pieces[index...].joined(), language)
                break
            }
            play(sound)
            voiced += piece
        }
        return true
    }
    private func play(_ sound: [Float]) {
        guard let player, let buffer = AVAudioPCMBuffer(pcmFormat: Self.sound, frameCapacity: AVAudioFrameCount(sound.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        sound.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: sound.count) }
        player.scheduleBuffer(buffer, completionHandler: nil)
        until = max(until, now) + Double(sound.count) / Self.sound.sampleRate
    }

    /// Such as "en". A few words aren't enough to tell, so those are the owner's.
    /// Chinese shows in its characters. An English voice would skip them in silence.
    private static func language(of text: String, preferredLanguage: String = Locale.preferredLanguages.first ?? "en-US") -> String {
        // Script leaves out 。 and 、, which Japanese uses too.
        // A Chinese name in an English sentence doesn't make it Chinese.
        let han = text.matches(of: #/\p{sc=Han}/#).count, latin = text.matches(of: #/[A-Za-z]+/#).count
        if han > 0, han >= latin, !preferredLanguage.hasPrefix("ja"),
           text.range(of: #"\p{sc=Hiragana}|\p{sc=Katakana}"#, options: .regularExpression) == nil {
            return "zh"
        }
        let guess = text.count < 12 ? nil : NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        return String((guess ?? preferredLanguage).prefix { $0 != "-" })
    }
    /// The best voice of the phone's own for a language.
    private func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if let known = voices[language] { return known }
        let chosen = PhoneVoice.best(for: language)
        voices[language] = chosen
        return chosen
    }
}
