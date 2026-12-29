import Foundation
import Observation
#if canImport(DiveVoice)
import DiveVoice
#endif
#if canImport(UIKit)
import UIKit
#endif

/// The voices the owner can choose instead of the iPhone's own. Each is fetched
/// once, when chosen, and then works on the phone alone. Until then, and
/// whenever one can't speak, the phone's own voice does.
@MainActor @Observable final class BetterVoice {
    static let shared = BetterVoice()
    enum State: Equatable { case none, loading(Double), ready, failed }
    /// Of what the chosen voices need.
    private(set) var state = State.none
    private(set) var english = EnglishVoice.iphone
    private(set) var chinese = ChineseVoice.iphone
    private(set) var installed = Set<VoicePack>()
    /// There is something to remove, if only half of a download.
    private(set) var stored = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var turn = 0

    private var needed: [VoicePack] { VoiceChoice.needs(english, chinese) }
    private func has(_ packs: [VoicePack]) -> Bool { packs.allSatisfy(installed.contains) }
    /// Megabytes still to come for a choice.
    func missing(_ english: EnglishVoice, _ chinese: ChineseVoice) -> Int {
        VoiceChoice.needs(english, chinese).filter { !installed.contains($0) }.reduce(0) { $0 + Self.bytes($1) } / 1_000_000
    }

    #if canImport(DiveVoice)
    @ObservationIgnored private let folder = URL.applicationSupportDirectory.appending(path: "BetterVoice")
    @ObservationIgnored private lazy var voice = ReplyVoice(folder)
    @ObservationIgnored private lazy var mandarin = MandarinVoice(folder, english: voice)
    @ObservationIgnored private var working = [String: Int]()
    @ObservationIgnored private var warming: Task<Void, Never>?
    /// The Chinese voice has spoken since launch, so it should be quick.
    @ObservationIgnored private var quick = false
    /// How often in a row it couldn't, or took too long.
    @ObservationIgnored private var misses = 0

    private init() {
        if VoiceFiles.complete(in: folder) { installed.insert(.dive) }
        if MandarinVoiceFiles.complete(in: folder) { installed.insert(.mandarin) }
        stored = VoiceFiles.stored(in: folder) || MandarinVoiceFiles.stored(in: folder)
        let store = UserDefaults.standard
        VoiceChoice.settle(in: store, installed: installed.contains(.dive))
        english = VoiceChoice.english(in: store, installed: installed.contains(.dive))
        chinese = VoiceChoice.chinese(in: store)
        // A mark is there while a voice works. Still there at launch, that voice took the app down.
        if clear("trying"), english == .dive { english = .iphone; store.set(english.rawValue, forKey: VoiceChoice.english) }
        if clear("trying-mandarin"), chinese != .iphone { chinese = .iphone; store.set(chinese.rawValue, forKey: VoiceChoice.chinese) }
        if !needed.isEmpty, has(needed) { state = .ready }
        #if canImport(UIKit)
        // Closed by its owner in the middle of a word is no crash.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { for mark in ["trying", "trying-mandarin"] { _ = BetterVoice.shared.clear(mark) } }
        }
        #endif
    }
    private static func bytes(_ pack: VoicePack) -> Int { pack == .dive ? VoiceFiles.bytes : MandarinVoiceFiles.bytes }
    private func fetch(_ pack: VoicePack, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        switch pack {
        case .dive: try await VoiceFiles.download(to: folder, progress: progress)
        case .mandarin: try await MandarinVoiceFiles.download(to: folder, progress: progress)
        }
    }
    private func erase() {
        VoiceFiles.remove(from: folder)
        MandarinVoiceFiles.remove(from: folder)
        voice = ReplyVoice(folder)
        mandarin = MandarinVoice(folder, english: voice)
        quick = false
    }
    private func clear(_ mark: String) -> Bool { (try? FileManager.default.removeItem(at: folder.appending(path: mark))) != nil }
    private func marked<T>(_ mark: String?, _ job: () async throws -> T) async rethrows -> T {
        guard let mark else { return try await job() }
        working[mark, default: 0] += 1
        FileManager.default.createFile(atPath: folder.appending(path: mark).path, contents: nil)
        defer {
            working[mark, default: 1] -= 1
            if working[mark] == 0 { _ = clear(mark) }
        }
        return try await job()
    }

    func reads(_ language: String) -> Bool {
        language == "zh" ? chinese != .iphone && has([.dive, .mandarin]) : english == .dive && has([.dive]) && ReplyVoice.speaks(language)
    }
    /// Load what was chosen before the first answer of a call needs it.
    func warm() { warm(marking: true) }
    /// One after the other, so that they don't compete. Outside a call there
    /// are no marks: an app that is closed meanwhile hasn't crashed.
    private func warm(marking: Bool) {
        let zh = reads("zh"), speaker = chinese == .female ? MandarinVoice.Speaker.female : .male
        guard warming == nil, zh || reads("en") else { return }
        let id = turn, first = english == .dive ? "trying" : "trying-mandarin"
        warming = Task {
            // The Chinese voice needs this one for English names.
            try? await marked(marking ? first : nil) { try await voice.load() }
            if zh, !Task.isCancelled, (try? await marked(marking ? "trying-mandarin" : nil) { try await mandarin.load(speaker) }) != nil, turn == id {
                quick = true
                misses = 0
            }
            if turn == id { warming = nil }
        }
    }
    private func cool() {
        warming?.cancel()
        warming = nil
        misses = 0
    }
    /// What can be spoken one after the other. Together it is the text.
    func pieces(of text: String, language: String) -> [String] {
        language == "zh" && reads(language) ? MandarinVoice.pieces(of: text) : [text]
    }
    /// Nil when it can't, and the phone's own voice should. An answer doesn't
    /// wait long for the Chinese voice, and after a few misses not at all
    /// until it has loaded again.
    func sound(for text: String, language: String) async -> [Float]? {
        guard reads(language) else { return nil }
        guard language == "zh" else { return await original(text, language, marking: true) }
        guard misses < 3 else { return nil }
        let speaker = chinese
        do {
            let sound = try await within(quick ? Self.patience.quick : Self.patience.loading) { try await self.made(text, speaker, marking: true) }
            quick = true
            misses = 0
            return sound
        } catch {
            if !Task.isCancelled { misses += 1 }
            return nil
        }
    }
    static let patience = (quick: 4.0, loading: 1.5)
    /// To hear a voice before choosing it. It has to be on the phone.
    func sample(_ text: String, _ voice: EnglishVoice) async -> [Float]? {
        voice == .dive && has([.dive]) ? await original(text, "en", marking: false) : nil
    }
    func sample(_ text: String, _ voice: ChineseVoice) async -> [Float]? {
        voice != .iphone && has([.dive, .mandarin]) ? try? await made(text, voice, marking: false) : nil
    }

    private func original(_ text: String, _ language: String, marking: Bool) async -> [Float]? {
        let sound = try? await marked(marking ? "trying" : nil) { try await voice.sound(for: text, language: language) }
        return sound?.isEmpty == false ? sound : nil
    }
    private func made(_ text: String, _ speaker: ChineseVoice, marking: Bool) async throws -> [Float] {
        do {
            let sound = try await marked(marking ? "trying-mandarin" : nil) { try await mandarin.sound(for: text, speaker: speaker == .female ? .female : .male) }
            guard !sound.isEmpty else { throw CocoaError(.featureUnsupported) }
            return sound
        } catch {
            // Damaged files don't get better. Offer to fetch them again.
            if !(error is CancellationError), installed.contains(.mandarin), !MandarinVoiceFiles.complete(in: folder) { installed.remove(.mandarin); state = .failed }
            throw error
        }
    }
    #else
    private init() {}
    private static func bytes(_ pack: VoicePack) -> Int { pack == .dive ? 28_000_000 : 94_000_000 }
    private func fetch(_ pack: VoicePack, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        for step in 1...10 { try await Task.sleep(for: .milliseconds(150)); progress(Double(step) / 10) }
    }
    private func erase() {}
    private func warm(marking: Bool) {}
    private func cool() {}
    func sample(_ text: String, _ voice: EnglishVoice) async -> [Float]? { nil }
    func sample(_ text: String, _ voice: ChineseVoice) async -> [Float]? { nil }
    #endif

    func choose(_ voice: EnglishVoice) {
        guard voice != english || state == .failed else { return }
        english = voice
        UserDefaults.standard.set(voice.rawValue, forKey: VoiceChoice.english)
        chosen()
    }
    func choose(_ voice: ChineseVoice) {
        guard voice != chinese || state == .failed else { return }
        chinese = voice
        UserDefaults.standard.set(voice.rawValue, forKey: VoiceChoice.chinese)
        chosen()
    }
    /// Another choice may need more, less or nothing. What already arrived stays.
    private func chosen() {
        turn += 1
        work?.cancel()
        work = nil
        state = .none
        cool()
        get()
        if state == .ready { warm(marking: false) }
    }
    /// Fetches what the chosen voices still need. Safe to call any time. It
    /// picks up where an earlier try stopped.
    func get() {
        guard work == nil else { return }
        let packs = needed, missing = packs.filter { !installed.contains($0) }
        guard !missing.isEmpty else {
            state = packs.isEmpty ? .none : .ready
            return
        }
        state = .loading(0)
        stored = true
        let id = turn, all = Double(missing.reduce(0) { $0 + Self.bytes($1) })
        work = Task {
            var done = 0.0
            do {
                for pack in missing {
                    let before = done, size = Double(Self.bytes(pack))
                    try await fetch(pack) { [weak self] part in
                        Task { @MainActor in self?.arrived((before + part * size) / all, id) }
                    }
                    try Task.checkCancellation()
                    installed.insert(pack)
                    done += size
                }
                guard turn == id else { return }
                work = nil
                state = .ready
                warm(marking: false)
            } catch {
                guard turn == id else { return }
                work = nil
                state = .failed
            }
        }
    }
    private func arrived(_ part: Double, _ id: Int) {
        if turn == id, case .loading(let before) = state { state = .loading(max(before, part)) }
    }
    /// Gives the storage back. The iPhone's own voice reads again.
    func remove() {
        english = .iphone
        chinese = .iphone
        UserDefaults.standard.set(english.rawValue, forKey: VoiceChoice.english)
        UserDefaults.standard.set(chinese.rawValue, forKey: VoiceChoice.chinese)
        installed = []
        chosen()
        erase()
        stored = false
    }
    var percent: Int {
        if case .loading(let part) = state { return Int(part * 100) }
        return 0
    }
}

/// The work itself goes on when it can't be stopped, but nobody waits for it.
private struct TooSlow: Error {}
private func within<T: Sendable>(_ seconds: Double, _ job: @escaping @Sendable () async throws -> T) async throws -> T {
    let (first, line) = AsyncStream.makeStream(of: Result<T, Error>.self)
    let work = Task {
        do { line.yield(.success(try await job())) } catch { line.yield(.failure(error)) }
    }
    let clock = Task {
        try await Task.sleep(for: .seconds(seconds))
        line.yield(.failure(TooSlow()))
    }
    defer { work.cancel(); clock.cancel() }
    for await result in first { return try result.get() }
    throw CancellationError()
}
