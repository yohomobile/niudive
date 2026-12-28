import AVFAudio
import NaturalLanguage
import Speech
import SwiftUI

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
        playback.current = nil
        speaker.stopSpeaking(at: .immediate)
    }

    static func sayMatches(_ found: [MemoEntry], question: String) {
        if question.isEmpty {
            let titles = MemoVoiceIntent.recentTitles(found)
            let zh = (UserDefaults.standard.string(forKey: "NiuMemoSpeechLanguage") ?? "").hasPrefix("zh") ||
                (titles.first.map(MemoVoiceIntent.chinese) ?? false)
            if titles.isEmpty {
                say(zh ? "已连接，当前工作区没有可以朗读的近期标题。" : "Connected. No recent titles are available to read in this workspace.")
            } else {
                say(zh ? "近期记忆有：" + titles.joined(separator: "、") : "Recent memories include " + titles.joined(separator: ", "))
            }
            return
        }
        say(MemoVoiceIntent.reply(found, question: question, focus: question))
    }

    static func say(_ text: String) {
        stop()
        guard !text.isEmpty else { return }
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

/// One foreground utterance, isolated from the call microphone, transcript logs
/// and AI providers. Only the resulting question or confirmed draft leaves iOS.
@MainActor @Observable private final class MemoListener {
    var active = false
    var listening = false
    var transcript = ""
    var notice: String?
    private var recording: AVAudioEngine?
    private var analysis: SpeechAnalyzer?
    private var reader: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var pause: Task<Void, Never>?
    private var conversion: Task<Void, Never>?
    private var input: AsyncStream<AVReadOnlyAudioPCMBuffer>.Continuation?
    private var turn = UUID()
    private var deliver: ((MemoVoiceIntent) -> Void)?
    private var leaving: Task<Void, Never>?

    func begin(language: String, onIntent: @escaping (MemoVoiceIntent) -> Void) {
        guard !active else { return }
        MemoSpeech.stop()
        active = true
        notice = "Preparing on-device speech…"
        deliver = onIntent
        let id = turn
        reader = Task {
            do {
                guard await AVAudioApplication.requestRecordPermission() else {
                    if id == turn { stop("Allow microphone access in Settings to use voice.") }
                    return
                }
                try Task.checkCancellation()
                await leaving?.value
                let preferred = language.isEmpty ? Locale.current : Locale(identifier: language)
                guard SpeechTranscriber.isAvailable,
                      let locale = await SpeechTranscriber.supportedLocale(equivalentTo: preferred) else {
                    if id == turn { stop("On-device speech is unavailable. Select another language or type a search.") }
                    return
                }
                try Task.checkCancellation()
                let model = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
                if let files = try await AssetInventory.assetInstallationRequest(supporting: [model]) {
                    try Task.checkCancellation()
                    notice = "Downloading the speech model for \(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)…"
                    try await files.downloadAndInstall()
                }
                try Task.checkCancellation()
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [model]) else {
                    throw MemoError.unavailable
                }
                try Task.checkCancellation()
                let analyzer = SpeechAnalyzer(modules: [model], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
                analysis = analyzer
                let (stream, source) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(80))
                try await analyzer.prepareToAnalyze(in: format)
                try Task.checkCancellation()
                try await analyzer.start(inputSequence: stream)
                try Task.checkCancellation()
                try record(format: format, source: source, id: id)
                var finalized = ""
                for try await result in model.results {
                    guard turn == id, !Task.isCancelled else { return }
                    let part = String(result.text.characters)
                    let all = (finalized + part).trimmingCharacters(in: .whitespacesAndNewlines)
                    if result.isFinal { finalized = all + " " }
                    guard all != transcript, !all.isEmpty else { continue }
                    transcript = all
                    pause?.cancel()
                    pause = Task {
                        do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
                        if id == turn { finish() }
                    }
                }
                if id == turn { finish() }
            } catch {
                if id == turn { stop("Couldn’t start on-device speech. Check your microphone and speech language, then try again.") }
            }
        }
    }

    private func record(format: AVAudioFormat, source: AsyncStream<AnalyzerInput>.Continuation, id: UUID) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try session.setActive(true)
        let engine = AVAudioEngine()
        recording = engine
        let mic = engine.inputNode
        let hardware = mic.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw MemoError.unavailable }
        let (frames, tap) = AsyncStream<AVReadOnlyAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingNewest(48))
        try mic.installAudioTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in tap.yield(buffer) }
        input = tap
        conversion = Task {
            let converter = AnalyzerInputConverter(analyzerFormat: format)
            defer { source.finish() }
            do {
                for await frame in frames {
                    guard id == turn, !Task.isCancelled else { return }
                    for item in try converter.convert(AVAudioPCMBuffer(copying: frame), at: nil) {
                        source.yield(item)
                    }
                }
            } catch {
                if id == turn { stop("Couldn’t read the microphone. Try again.") }
            }
        }
        try engine.start()
        listening = true
        notice = "Listening…"
        deadline = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if id == turn { stop("Listening timed out. Try a shorter question.") }
        }
    }

    func finish() {
        guard listening else { return }
        let send = deliver
        guard let intent = MemoVoiceIntent.standalone(transcript) else {
            stop("Didn’t catch that. Try speaking again.")
            return
        }
        stop()
        send?(intent)
    }

    func stop(_ message: String? = nil) {
        turn = UUID()
        reader?.cancel()
        pause?.cancel()
        deadline?.cancel()
        conversion?.cancel()
        if let recording {
            recording.stop()
            if input != nil { recording.inputNode.removeTap(onBus: 0) }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        input?.finish()
        input = nil
        recording = nil
        if let analysis {
            leaving = Task { await analysis.cancelAndFinishNow() }
            self.analysis = nil
        }
        deliver = nil
        active = false
        listening = false
        transcript = ""
        notice = message
    }
}

@MainActor struct MemoVoiceControls: View {
    let autoStart: Bool
    let onIntent: (MemoVoiceIntent) -> Void
    @AppStorage("NiuMemoSpeechLanguage") private var language = ""
    @Environment(\.scenePhase) private var scene
    @Environment(\.isSceneCaptured) private var captured
    @State private var listener = MemoListener()
    @State private var didStart = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if listener.active {
                    if listener.listening {
                        Button("Done", systemImage: "checkmark", action: listener.finish)
                            .accessibilityIdentifier("memo.voice.done")
                    } else { ProgressView() }
                    Spacer()
                    Button("Cancel", role: .cancel) { listener.stop() }
                } else {
                    Button("Ask NiuMemo", systemImage: "mic.fill", action: start)
                        .font(.headline).accessibilityIdentifier("memo.voice")
                    Spacer()
                    Picker("Speech language", selection: $language) {
                        Text("System").tag("")
                        Text("English").tag("en-US")
                        Text("普通话").tag("zh-CN")
                        Text("國語").tag("zh-TW")
                    }.pickerStyle(.menu)
                }
            }.buttonStyle(.borderless).frame(minHeight: 44)
            if MemoSpeech.speaking {
                Button("Stop speaking", systemImage: "stop.fill", action: MemoSpeech.stop)
                    .buttonStyle(.bordered).accessibilityIdentifier("memo.voice.stop")
            } else if !listener.transcript.isEmpty {
                Text(verbatim: listener.transcript).font(.body)
            } else if let notice = listener.notice {
                Text(notice).font(.subheadline)
                if AVAudioApplication.shared.recordPermission == .denied {
                    Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                }
            } else {
                Text(language.hasPrefix("zh") || (language.isEmpty && Locale.current.language.languageCode == .chinese)
                     ? "试试“我的咖啡怎么点？”或“帮我记住，我喜欢靠窗的座位”。停顿后自动查询或打开草稿。"
                     : "Try “What’s my coffee order?” or “Remember I prefer a window seat.” Pause to search or review a draft.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            guard autoStart, !didStart else { return }
            didStart = true
            start()
        }
        .onDisappear { listener.stop() }
        .onChange(of: captured) { _, value in if value { listener.stop() } }
        .onChange(of: scene) { _, value in if value != .active { listener.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            if listener.listening { listener.stop("Listening interrupted. Tap the microphone to try again.") }
        }
    }

    private func start() {
        guard scene == .active, !captured else { return }
        listener.begin(language: language, onIntent: onIntent)
    }
}
