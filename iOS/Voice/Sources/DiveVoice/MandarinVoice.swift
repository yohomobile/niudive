import FluidAudio
import Foundation

/// Kokoro v1.1-zh, for replies in Chinese. Like the other voice it runs on the
/// main processor only, so it keeps speaking behind other apps. That voice
/// also tells it how the English names in a Chinese sentence sound.
public actor MandarinVoice {
    public enum Speaker: String, Sendable {
        case male = "zm_009", female = "zf_001"
    }

    private let folder: URL
    private let english: ReplyVoice
    private var chinese: MandarinG2P?
    private var ready = false, warmed = false
    private var last: Task<Void, Never>?
    private lazy var manager = KokoroAneManager(
        variant: .mandarin, defaultVoice: Speaker.male.rawValue, directory: MandarinVoiceFiles.directory(in: folder),
        computeUnits: .cpuOnly, version: .legacy, vocoderPrecision: .float16)

    /// Only for a folder that `VoiceFiles` and `MandarinVoiceFiles` have filled.
    public init(_ folder: URL, english: ReplyVoice) {
        self.folder = folder
        self.english = english
    }

    /// The first sentence is the slow one. Get it over with.
    public func load(_ speaker: Speaker) async throws {
        guard !warmed else { return }
        _ = try await sound(for: "好的。", speaker: speaker)
        warmed = true
    }

    /// Mono sound at `ReplyVoice.sampleRate`. One at a time: a reply that was
    /// cut off must not slow down the next.
    public func sound(for text: String, speaker: Speaker) async throws -> [Float] {
        let before = last
        let work = Task {
            await before?.value
            try Task.checkCancellation()
            return try await make(text, speaker)
        }
        last = Task { _ = await work.result }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
    private func make(_ text: String, _ speaker: Speaker) async throws -> [Float] {
        let reader = try await prepare()
        let phonemes = try await phonemes(of: text, reader)
        try Task.checkCancellation()
        guard !phonemes.isEmpty else { return [] }
        return try await manager.synthesizeFromPhonemesDetailed(phonemes, voice: speaker.rawValue).samples
    }

    private func prepare() async throws -> MandarinG2P {
        if let chinese, ready { return chinese }
        guard MandarinVoiceFiles.verified(in: folder) else { throw CocoaError(.fileReadCorruptFile) }
        let repo = MandarinVoiceFiles.repository(in: folder), g2p = repo.appending(path: KokoroAneConstants.g2pSubdir)
        var reader = MandarinG2P(
            dict: try MandarinPinyinDict.load(singlesURL: g2p.appending(path: KokoroAneConstants.g2pPinyinSingleFile),
                                              phrasesURL: g2p.appending(path: KokoroAneConstants.g2pPinyinPhrasesFile)),
            jiebaHmm: MandarinJiebaHmm(tables: try MandarinJiebaHmmTables.load(directory: g2p)))
        reader.customLexicon = try MandarinCustomLexicon(entries: Self.readings)
        // FluidAudio 0.18.8 wants this 160 MB model's folder to exist. It is
        // never opened, because the sounds are given instead of the text.
        try FileManager.default.createDirectory(at: repo.appending(path: ModelNames.KokoroAne.g2pwModelZh), withIntermediateDirectories: true)
        try await manager.initialize()
        chinese = reader
        ready = true
        return reader
    }
    /// The model knows the sounds of both languages, but its reader passes
    /// English letters on as if they were sounds.
    private func phonemes(of text: String, _ reader: MandarinG2P) async throws -> String {
        var result = ""
        for run in Self.runs(in: Self.written(text)) {
            try Task.checkCancellation()
            if run.english { result += " " + (try await english.phonemes(of: run.text)) + " " }
            else if run.text.contains(where: { !$0.isWhitespace }) { result += try await reader.phonemize(run.text) }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Where the dictionary picks the wrong one of several readings.
    static let readings = [
        "还款": ["huan2", "kuan3"], "待还": ["dai4", "huan2"], "还信用卡": ["huan2", "xin4", "yong4", "ka3"],
        "长文本": ["chang2", "wen2", "ben3"], "长截图": ["chang2", "jie2", "tu2"],
        // As in 做得好. A word such as 觉得 or 得到 is longer and goes first.
        "得": ["de5"], "得到": ["de2", "dao4"], "得出": ["de2", "chu1"], "得先": ["dei3", "xian1"], "得去": ["dei3", "qu4"], "得等": ["dei3", "deng3"], "得走": ["dei3", "zou3"],
        "得用": ["dei3", "yong4"], "得再": ["dei3", "zai4"], "得重新": ["dei3", "chong2", "xin1"],
    ]
    /// 1,250 is one number, and the app has a Chinese half to its name.
    static func written(_ text: String) -> String {
        text.replacing(#/(\d),(?=\d{3}(?!\d))/#) { $0.output.1 }.replacing(#/Niu(?=Memo|Dive)/#, with: "牛")
    }

    struct Run: Equatable { let text: String, english: Bool }
    /// English words, with the spaces between them, apart from everything else.
    static func runs(in text: String) -> [Run] {
        var result = [Run](), from = text.startIndex
        for match in text.matches(of: #/[A-Za-z][A-Za-z'’&+\-]*(?:[ .]+[A-Za-z][A-Za-z'’&+\-]*)*/#) {
            if from < match.range.lowerBound { result.append(Run(text: String(text[from..<match.range.lowerBound]), english: false)) }
            result.append(Run(text: String(match.output), english: true))
            from = match.range.upperBound
        }
        if from < text.endIndex { result.append(Run(text: String(text[from...]), english: false)) }
        return result
    }

    /// A long reply in pieces that can each be spoken once they are ready.
    /// Together they are the text, unchanged.
    public static func pieces(of text: String) -> [String] {
        let ends: Set<Character> = ["。", "！", "？", "；", "…", "!", "?", ";", "\n"], pauses: Set<Character> = ["，", "、", "："]
        let closing: Set<Character> = ["”", "’", "」", "』", "）", "》", ")", "]", "\""]
        var result = [String](), piece = "", cut = false
        for character in text {
            // What closes a sentence stays with it.
            if cut, !ends.contains(character), !pauses.contains(character), !closing.contains(character), !character.isWhitespace {
                result.append(piece)
                piece = ""
                cut = false
            }
            piece.append(character)
            if ends.contains(character) && piece.count > 3 || pauses.contains(character) && piece.count >= 12 || piece.count >= 80 { cut = true }
        }
        if !piece.isEmpty { result.append(piece) }
        // Only signs make no sound of their own.
        guard let final = result.last, result.count > 1, !final.contains(where: { $0.isLetter || $0.isNumber }) else { return result }
        return result.dropLast(2) + [result[result.count - 2] + final]
    }
}
