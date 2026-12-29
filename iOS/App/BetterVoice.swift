import Foundation
import Observation
#if canImport(DiveVoice)
import DiveVoice
#endif

enum MandarinTimbre: String, CaseIterable {
    case male, female

    var title: String { self == .male ? "Male" : "Female" }
    #if canImport(DiveVoice)
    var speaker: MandarinVoice.Speaker { self == .male ? .zm009 : .zf001 }
    #endif
}

/// Downloads the on-device voices when spoken replies are turned on.
/// The phone's own voice speaks while a voice pack is unavailable.
@MainActor @Observable final class BetterVoice {
    static let shared = BetterVoice()
    enum State: Equatable { case none, loading(Double), ready, failed }
    private(set) var state = State.none
    /// The Mandarin pack, offered to everyone from Settings.
    private(set) var mandarinState = State.none
    enum MandarinFallback {
        case unavailable, synthesis, playback

        var description: String {
            switch self {
            case .unavailable: "The Mandarin voice pack was unavailable."
            case .synthesis: "The Mandarin voice pack couldn’t generate audio."
            case .playback: "iOS didn’t allow playback from the voice pack."
            }
        }
    }
    /// The last route chosen in this process. No utterance or history.
    enum MandarinRoute { case pack, system(MandarinFallback) }
    private(set) var lastMandarinRoute: MandarinRoute?
    private(set) var mandarinTimbre = MandarinTimbre(rawValue: UserDefaults.standard.string(forKey: "flight.mandarinTimbre") ?? "") ?? .male
    private var warmedMandarin = Set<MandarinTimbre>()
    var mandarinPrepared: Bool { mandarinState == .ready && warmedMandarin.contains(mandarinTimbre) }
    func selectMandarin(_ timbre: MandarinTimbre) {
        guard mandarinTimbre != timbre else { return }
        mandarinTimbre = timbre
        UserDefaults.standard.set(timbre.rawValue, forKey: "flight.mandarinTimbre")
        warm("zh")
    }
    func usedMandarinPack(fallback: MandarinFallback?) {
        lastMandarinRoute = fallback.map(MandarinRoute.system) ?? .pack
    }
    /// False once it has taken the app down on this phone.
    @ObservationIgnored private var trusted = UserDefaults.standard.object(forKey: SpeechChoice.better) as? Bool ?? true

    #if canImport(DiveVoice)
    @ObservationIgnored private let folder = URL.applicationSupportDirectory.appending(path: "BetterVoice")
    /// There while the voice works. Still there at launch, it took the app down.
    @ObservationIgnored private lazy var trying = folder.appending(path: "trying")
    @ObservationIgnored private lazy var tryingMandarin = folder.appending(path: "trying-mandarin")
    @ObservationIgnored private lazy var voice = ReplyVoice(folder)
    @ObservationIgnored private var warmingMandarin = Set<MandarinTimbre>()
    private static let mandarinTrustKey = SpeechChoice.better + ".mandarin"
    @ObservationIgnored private var mandarinTrusted = UserDefaults.standard.object(forKey: BetterVoice.mandarinTrustKey) as? Bool ?? true
    @ObservationIgnored private var voiceBusy = false
    @ObservationIgnored private var waitingVoices = [CheckedContinuation<Void, Never>]()

    private init() {
        let files = FileManager.default
        if VoiceFiles.complete(in: folder) {
            state = .ready
            if files.fileExists(atPath: trying.path) {
                try? files.removeItem(at: trying)
                trusted = false
                UserDefaults.standard.set(false, forKey: SpeechChoice.better)
            }
        }
        if MandarinVoiceFiles.complete(in: folder) { mandarinState = .ready }
        if files.fileExists(atPath: tryingMandarin.path) {
            mandarinTrusted = false
            UserDefaults.standard.set(false, forKey: Self.mandarinTrustKey)
            try? files.removeItem(at: tryingMandarin)
        }
        if !mandarinTrusted { mandarinState = .failed }
    }
    private func fetch(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        try await VoiceFiles.download(to: folder, progress: progress)
    }
    private var prefersMandarin: Bool {
        Locale.preferredLanguages.contains { Locale.Language(identifier: $0).languageCode == .chinese }
    }
    /// Automatic: only for phones that prefer Chinese.
    private func getMandarin() {
        guard prefersMandarin, mandarinTrusted else { return }
        loadMandarin()
    }
    /// Asked for in Settings, whatever the phone's language. Trusts the
    /// voice again, as a fresh launch clears its marker and tries again.
    func downloadMandarin() {
        guard mandarinState == .none || mandarinState == .failed else { return }
        try? FileManager.default.removeItem(at: tryingMandarin)
        mandarinTrusted = true
        UserDefaults.standard.set(true, forKey: Self.mandarinTrustKey)
        loadMandarin()
    }
    private func loadMandarin() {
        guard mandarinState == .none || mandarinState == .failed else { return }
        lastMandarinRoute = nil
        mandarinState = .loading(0)
        Task {
            do {
                try await MandarinVoiceFiles.download(to: folder) { part in
                    Task { @MainActor in
                        if case .loading = BetterVoice.shared.mandarinState { BetterVoice.shared.mandarinState = .loading(part) }
                    }
                }
                mandarinState = .ready
                warm("zh")
            } catch { mandarinState = .failed }
        }
    }
    func reads(_ language: String) -> Bool {
        if language == "zh" { return mandarinTrusted && mandarinState == .ready }
        return trusted && state == .ready && ReplyVoice.speaks(language)
    }
    /// Load it before the first answer needs it.
    func warm() {
        warm("en")
        // Ready only once fetched, so no need to ask the phone's language.
        warm("zh")
    }
    private func warm(_ language: String) {
        guard reads(language) else { return }
        if language == "zh" {
            let timbre = mandarinTimbre
            guard !warmedMandarin.contains(timbre), warmingMandarin.insert(timbre).inserted else { return }
            Task {
                await claimVoice()
                defer {
                    warmingMandarin.remove(timbre)
                    releaseVoice()
                }
                guard reads("zh") else { return }
                if warmedMandarin.contains(timbre) { return }
                do {
                    try await withMandarinMarker { try await voice.load(language: "zh", speaker: timbre.speaker) }
                    warmedMandarin.insert(timbre)
                } catch {
                    if !Task.isCancelled { mandarinState = .failed }
                }
            }
            return
        }
        Task { _ = await sounds(for: "", language: language) }
    }

    private func withMandarinMarker<T>(_ work: () async throws -> T) async throws -> T {
        guard FileManager.default.createFile(atPath: tryingMandarin.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: tryingMandarin) }
        return try await work()
    }
    /// Give each engine an exclusive turn so a crash leaves only its marker.
    private func claimVoice() async {
        if voiceBusy {
            await withCheckedContinuation { waitingVoices.append($0) }
        } else {
            voiceBusy = true
        }
    }
    private func releaseVoice() {
        if waitingVoices.isEmpty {
            voiceBusy = false
        } else {
            waitingVoices.removeFirst().resume()
        }
    }
    /// One buffer per Mandarin sentence, or one buffer for other voices.
    /// Nil when the phone's own voice should speak instead.
    func sounds(for text: String, language: String, timbre: MandarinTimbre? = nil) async -> [[Float]]? {
        guard reads(language) else { return nil }
        let timbre = timbre ?? mandarinTimbre
        await claimVoice()
        defer { releaseVoice() }
        guard !Task.isCancelled, reads(language) else { return nil }
        if language == "zh" {
            do {
                let sounds = try await withMandarinMarker {
                    try await voice.sentenceSounds(for: text, speaker: timbre.speaker)
                }
                guard !sounds.isEmpty else { return nil }
                warmedMandarin.insert(timbre)
                return sounds
            } catch {
                if !Task.isCancelled, !warmedMandarin.contains(timbre) || !MandarinVoiceFiles.complete(in: folder) {
                    mandarinState = .failed
                }
                return nil
            }
        }
        FileManager.default.createFile(atPath: trying.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: trying) }
        if text.isEmpty { try? await voice.load(); return nil }
        guard let sound = try? await voice.sound(for: text, language: language), !sound.isEmpty else { return nil }
        return [sound]
    }
    #else
    private init() {}
    func downloadMandarin() {}
    func reads(_ language: String) -> Bool { false }
    func sounds(for text: String, language: String, timbre: MandarinTimbre? = nil) async -> [[Float]]? { nil }
    private func warm(_ language: String) {}
    private func fetch(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        for step in 1...10 { try await Task.sleep(for: .milliseconds(150)); progress(Double(step) / 10) }
    }
    #endif

    /// Safe to call any time. It picks up where an earlier try stopped.
    func get() {
        warm("zh")
        #if canImport(DiveVoice)
        getMandarin()
        #endif
        guard trusted, state == .none || state == .failed else { return }
        state = .loading(0)
        Task {
            do {
                try await fetch { part in
                    Task { @MainActor in if case .loading = BetterVoice.shared.state { BetterVoice.shared.state = .loading(part) } }
                }
                state = .ready
                warm("en")
            } catch { state = .failed }
        }
    }
    var percent: Int {
        if case .loading(let part) = state { return Int(part * 100) }
        return 0
    }
}
