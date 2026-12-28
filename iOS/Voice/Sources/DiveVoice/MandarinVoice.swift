import FluidAudio
import Foundation

/// The offline Kokoro v1.1-zh voice. Its files are installed separately from Paradee.
public actor MandarinVoice {
    public enum Speaker: String, Sendable {
        case zm009 = "zm_009"
        case zf001 = "zf_001"
    }

    private enum Frontend {
        case dictionary(MandarinG2P)
        case polyphones
    }

    private let folder: URL
    private var frontend: Frontend?
    private var initialized = false
    private var warmed = Set<Speaker>()
    private lazy var manager = KokoroAneManager(
        variant: .mandarin,
        defaultVoice: Speaker.zm009.rawValue,
        directory: MandarinVoiceFiles.directory(in: folder),
        computeUnits: .cpuOnly,
        version: .legacy,
        vocoderPrecision: .float16
    )

    /// `folder` is the voice storage root passed to `MandarinVoiceFiles`.
    public init(_ folder: URL) { self.folder = folder }

    public func load(speaker: Speaker = .zm009) async throws {
        guard !warmed.contains(speaker) else { return }
        let frontend = try await prepare()
        let samples = try await synthesize("你好。", with: speaker, using: frontend)
        guard !samples.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        warmed.insert(speaker)
    }

    /// A caller that stops speaking cancels its task. Any completed buffers are
    /// discarded if synthesis is interrupted before the final sentence.
    public func sentenceSounds(for text: String, speaker: Speaker = .zm009) async throws -> [[Float]] {
        let sentences = Self.sentences(in: text)
        guard !sentences.isEmpty else { return [] }
        let frontend = try await prepare()
        var buffers = [[Float]]()
        for sentence in sentences {
            let samples = try await synthesize(sentence, with: speaker, using: frontend)
            if !samples.isEmpty { buffers.append(samples) }
        }
        if !buffers.isEmpty { warmed.insert(speaker) }
        return buffers
    }

    private func prepare() async throws -> Frontend {
        try Task.checkCancellation()
        let frontend: Frontend
        if let existing = self.frontend {
            frontend = existing
        } else {
            guard MandarinVoiceFiles.verified(in: folder) else { throw CocoaError(.fileReadCorruptFile) }
            frontend = try makeFrontend()
            self.frontend = frontend
        }
        if !initialized {
            try await manager.initialize()
            initialized = true
        }
        return frontend
    }

    private func makeFrontend() throws -> Frontend {
        if MandarinVoiceFiles.hasG2pw(in: folder) { return .polyphones }

        let repo = MandarinVoiceFiles.repository(in: folder)
        let g2p = repo.appending(path: KokoroAneConstants.g2pSubdir)
        let dict = try MandarinPinyinDict.load(
            singlesURL: g2p.appending(path: KokoroAneConstants.g2pPinyinSingleFile),
            phrasesURL: g2p.appending(path: KokoroAneConstants.g2pPinyinPhrasesFile)
        )
        let hmm = MandarinJiebaHmm(tables: try MandarinJiebaHmmTables.load(directory: g2p))

        // FluidAudio 0.18.8's legacy loader checks for the g2pW bundle before
        // it opens the acoustic chain. Satisfy that existence check and use the
        // public phoneme input so the absent optional model is never opened.
        let g2pw = repo.appending(path: ModelNames.KokoroAne.g2pwModelZh)
        if !FileManager.default.fileExists(atPath: g2pw.path) {
            try FileManager.default.createDirectory(at: g2pw, withIntermediateDirectories: true)
        }
        return .dictionary(MandarinG2P(dict: dict, jiebaHmm: hmm))
    }

    private func synthesize(_ text: String, with speaker: Speaker, using frontend: Frontend) async throws -> [Float] {
        try Task.checkCancellation()
        let result: KokoroAneSynthesisResult
        switch frontend {
        case .dictionary(let dictionary):
            let phonemes = try await dictionary.phonemize(text)
            try Task.checkCancellation()
            result = try await manager.synthesizeFromPhonemesDetailed(phonemes, voice: speaker.rawValue)
        case .polyphones:
            result = try await manager.synthesizeDetailed(text: text, voice: speaker.rawValue)
        }
        try Task.checkCancellation()
        return result.samples
    }

    /// Split on written pauses and bound long runs without punctuation.
    static func sentences(in text: String) -> [String] {
        let limit = 24
        let pauses: Set<Character> = ["。", "！", "？", "，", "、", "；", "：", "…", "!", "?", ";"]
        let closingMarks: Set<Character> = ["”", "’", "」", "』", "）", "》", ")", "]", "\""]
        var result = [String]()
        var sentence = ""
        var atPause = false

        func finishSentence() {
            let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains(where: { $0.isLetter || $0.isNumber }) { result.append(trimmed) }
            sentence = ""
            atPause = false
        }

        for index in text.indices {
            let character = text[index]
            if character.isNewline {
                finishSentence()
                continue
            }
            let next = text.index(after: index)
            let endsWithPeriod = character == "." && (next == text.endIndex || text[next].isWhitespace)
            let pause = pauses.contains(character) || endsWithPeriod || (atPause && closingMarks.contains(character))
            if sentence.count == limit || (atPause && !pause) { finishSentence() }
            if sentence.isEmpty && character.isWhitespace { continue }
            sentence.append(character)
            atPause = pause
        }
        finishSentence()
        return result
    }
}
