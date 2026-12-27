import FluidAudio
import Foundation

/// On-device reply voices. They run on the main processor so they can keep
/// speaking behind other apps.
public actor ReplyVoice {
    public static let sampleRate = 24_000.0
    private static let speakers: [String: ParadeeVoice] = ["en": .afHeart, "fr": .ffSiwis, "es": .emAlex, "hi": .hfAlpha]
    /// The language, such as "en". Others stay with the phone's own voice.
    public static func speaks(_ language: String) -> Bool { language == "zh" || speakers[language] != nil }

    private let manager: ParadeeManager
    private let folder: URL
    private lazy var mandarin = MandarinVoice(folder)
    private var ready = false
    /// The root used by `VoiceFiles` and `MandarinVoiceFiles`.
    public init(_ folder: URL) {
        self.folder = folder
        manager = ParadeeManager(directory: folder, computeUnits: .cpuOnly)
    }

    public func load() async throws {
        guard !ready else { return }
        try await manager.initialize()
        // The first sentence is the slow one. Get it over with.
        _ = try await manager.synthesize(text: "Ready.", voice: .afHeart)
        ready = true
    }

    public func load(language: String) async throws {
        if language == "zh" { try await mandarin.load() }
        else if Self.speakers[language] != nil { try await load() }
    }

    public func setMandarinSpeaker(_ speaker: MandarinVoice.Speaker) async {
        await mandarin.setSpeaker(speaker)
    }

    /// Mandarin PCM in sentence order, ready for the existing playback queue.
    public func sentenceSounds(for text: String) async throws -> [[Float]] {
        try await mandarin.sentenceSounds(for: text)
    }

    /// Mono sound at `sampleRate`.
    public func sound(for text: String, language: String) async throws -> [Float] {
        if language == "zh" {
            let buffers = try await sentenceSounds(for: text)
            return buffers.flatMap { $0 }
        }
        guard let speaker = Self.speakers[language] else { return [] }
        try await load()
        let words = language == "en" ? SpokenText.english(text) : text
        return try await manager.synthesize(text: words, voice: speaker)
    }
}
