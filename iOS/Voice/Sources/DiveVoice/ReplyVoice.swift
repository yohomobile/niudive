import FluidAudio
import Foundation

/// Paradee, a small voice distilled from Kokoro. It runs on the main processor
/// only, so it keeps speaking behind other apps.
public actor ReplyVoice {
    public static let sampleRate = 24_000.0
    private static let speakers: [String: ParadeeVoice] = ["en": .afHeart, "fr": .ffSiwis, "es": .emAlex, "hi": .hfAlpha]
    /// The language, such as "en". Others stay with the phone's own voice.
    public static func speaks(_ language: String) -> Bool { speakers[language] != nil }

    private let manager: ParadeeManager
    private var ready = false
    /// Only for a folder that `VoiceFiles` has filled.
    public init(_ folder: URL) {
        // FluidAudio fetches what it misses by itself, also after its owner removed it.
        ModelHub.offlineMode = true
        manager = ParadeeManager(directory: folder, computeUnits: .cpuOnly)
    }

    public func load() async throws {
        guard !ready else { return }
        try await manager.initialize()
        // The first sentence is the slow one. Get it over with.
        _ = try await manager.synthesize(text: "Ready.", voice: .afHeart)
        ready = true
    }
    /// How English words sound, for the Chinese voice. It has no reader of its own for them.
    func phonemes(of words: String) async throws -> String {
        try await load()
        return try await manager.phonemes(for: SpokenText.english(words), voice: .afHeart)
    }
    /// Mono sound at `sampleRate`.
    public func sound(for text: String, language: String) async throws -> [Float] {
        guard let speaker = Self.speakers[language] else { return [] }
        try await load()
        let words = language == "en" ? SpokenText.english(text) : text
        return try await manager.synthesize(text: words, voice: speaker)
    }
}
