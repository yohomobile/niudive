import Foundation

enum MemoSkydiveStatus: Equatable { case preparing, listening, processing, unavailable, finished }

/// Skydive gets silence during a private turn, and throughout a locally transcribed call.
final class MemoSkydiveInput: VoiceInput, @unchecked Sendable {
    struct Turn {
        let id: UUID
        let audio: AsyncStream<Data>
    }

    private let remote: any VoiceInput
    private let local: (any VoiceInput)?
    private let enableRemote: (Bool) -> Void
    private let stopRemote: () -> Void
    private let clock: () -> Double
    private let lock = NSLock()
    /// A local consumer can run its converter without holding the audio state
    /// lock. Entering a private turn waits for that earlier delivery to finish.
    private let localDelivery = NSRecursiveLock()
    private var armed = false
    private var stopped = false
    private var turn: UUID?
    private var sink: AsyncStream<Data>.Continuation?
    /// Let late capture samples and speaker echo drain before restoring the remote mic.
    private var silentUntil = 0.0
    private static let drain = 0.35

    init(remote: any VoiceInput, local: (any VoiceInput)? = nil,
         enable: @escaping (Bool) -> Void, stop: @escaping () -> Void,
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.remote = remote
        self.local = local
        enableRemote = enable
        stopRemote = stop
        self.clock = clock
    }

    var deliveredFrames: UInt { remote.deliveredFrames }
    var droppedFrames: UInt { remote.droppedFrames }
    var suppressing: Bool { lock.withLock { !stopped && (local != nil || turn != nil || clock() < silentUntil) } }

    func arm() {
        lock.withLock {
            guard !stopped else { return }
            armed = true
            enableRemote(true)
        }
    }

    func begin() -> Turn? {
        localDelivery.withLock {
            lock.withLock {
                guard armed, !stopped, turn == nil, clock() >= silentUntil else { return nil }
                let id = UUID()
                let (audio, sink) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(16))
                // SoloAudio disabling clears queued data and waits for an in-flight frame.
                enableRemote(false)
                turn = id
                self.sink = sink
                enableRemote(true)
                return Turn(id: id, audio: audio)
            }
        }
    }

    func endSamples(_ id: UUID) {
        lock.withLock {
            guard turn == id else { return }
            sink?.finish()
            sink = nil
        }
    }

    func end(_ id: UUID) {
        lock.withLock {
            guard turn == id else { return }
            sink?.finish()
            sink = nil
            silentUntil = clock() + Self.drain
            turn = nil
        }
    }

    func drainAfterRejoin() {
        localDelivery.withLock {
            lock.withLock { silentUntil = max(silentUntil, clock() + Self.drain) }
        }
    }

    func stop() {
        localDelivery.withLock {
            lock.withLock {
                guard !stopped else { return }
                stopped = true
                armed = false
                stopRemote()
                sink?.finish()
                sink = nil
                turn = nil
            }
        }
    }

    func pushPCM(_ pcm: Data) {
        guard let local else { _ = route(pcm); return }
        localDelivery.withLock {
            if route(pcm) { local.pushPCM(pcm) }
        }
    }

    /// Returns true only when the configured automatic recognizer may receive this frame.
    private func route(_ pcm: Data) -> Bool {
        lock.withLock {
            guard armed, !stopped else { return false }
            if turn != nil || clock() < silentUntil {
                // CaptureAudio limits each piece to 960 samples. Bound this
                // buffer independently so malformed input cannot linger here.
                if pcm.count <= 1920, pcm.count.isMultiple(of: 2) { sink?.yield(pcm) }
                remote.pushPCM(Data(count: pcm.count))
                return false
            }
            let onPhone = local != nil
            remote.pushPCM(onPhone ? Data(count: pcm.count) : pcm)
            return onPhone
        }
    }
}

#if os(iOS)
import AVFAudio
import Speech

/// A bounded on-device recognizer for the existing shared mic. It never opens
/// the microphone, retains a transcript after the turn, or writes diagnostics.
@MainActor enum MemoSkydiveSpeech {
    private enum Failure: Error { case unavailable }
    private enum Event {
        case words(String, final: Bool)
        case pause(UUID)
        case endInput
        case complete
    }

    static func listen(to audio: AsyncStream<Data>, onReady: () -> Void) async throws -> String? {
        await PhoneEars.waitForClose()
        try Task.checkCancellation()
        let language = UserDefaults.standard.string(forKey: "NiuMemoSpeechLanguage") ?? ""
        let preferred = language.isEmpty ? Locale.current : Locale(identifier: language)
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: preferred),
              let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true) else {
            throw Failure.unavailable
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        guard await AssetInventory.status(forModules: [transcriber]) == .installed,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure.unavailable
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        let (samples, sampleSink) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(24))
        defer {
            sampleSink.finish()
            PhoneEars.retire(analyzer)
        }
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        try await analyzer.start(inputSequence: samples)
        try Task.checkCancellation()
        onReady()

        let (events, eventSink) = AsyncThrowingStream<Event, Error>.makeStream(bufferingPolicy: .bufferingNewest(40))
        let writer = Task {
            let converter = AnalyzerInputConverter(analyzerFormat: format)
            defer { sampleSink.finish() }
            do {
                for await piece in audio {
                    guard !Task.isCancelled else { return }
                    guard let buffer = pcmBuffer(piece, source: source) else { continue }
                    for item in try converter.convert(buffer, at: nil) { sampleSink.yield(item) }
                }
            } catch {
                if !Task.isCancelled { eventSink.finish(throwing: error) }
            }
        }
        let reader = Task {
            do {
                for try await result in transcriber.results {
                    guard !Task.isCancelled else { return }
                    eventSink.yield(.words(String(result.text.characters), final: result.isFinal))
                }
                eventSink.yield(.complete)
            } catch {
                if !Task.isCancelled { eventSink.finish(throwing: error) }
            }
        }
        let limit = Task {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            eventSink.yield(.endInput)
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            eventSink.yield(.complete)
        }
        var quiet: Task<Void, Never>?
        var finalize: Task<Void, Never>?
        var lastUpdate = UUID()
        var finalized: [String] = []
        var latest = ""
        var ending = false
        defer {
            writer.cancel()
            reader.cancel()
            limit.cancel()
            quiet?.cancel()
            finalize?.cancel()
            eventSink.finish()
        }

        func endInput() {
            guard !ending else { return }
            ending = true
            writer.cancel()
            sampleSink.finish()
            finalize = Task {
                // Bound decoder shutdown separately from the audio timeout.
                async let finishing: Void? = try? analyzer.finalizeAndFinishThroughEndOfInput()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                eventSink.yield(.complete)
                _ = await finishing
            }
        }

        for try await event in events {
            try Task.checkCancellation()
            switch event {
            case .words(let text, let final):
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard words.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                if final { finalized.append(words) }
                guard !ending, words != latest else { continue }
                latest = words
                quiet?.cancel()
                lastUpdate = UUID()
                let id = lastUpdate
                quiet = Task {
                    do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                    eventSink.yield(.pause(id))
                }
            case .pause(let id):
                if id == lastUpdate { endInput() }
            case .endInput:
                endInput()
            case .complete:
                let words = finalized.joined(separator: " ")
                return words.isEmpty ? nil : String(words.prefix(4000))
            }
        }
        return nil
    }

    private static func pcmBuffer(_ data: Data, source: AVAudioFormat) -> AVAudioPCMBuffer? {
        let size = MemoryLayout<Int16>.stride
        guard !data.isEmpty, data.count.isMultiple(of: size),
              let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(data.count / size)),
              let samples = buffer.int16ChannelData?.pointee else { return nil }
        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: data.count))
        buffer.frameLength = buffer.frameCapacity
        return buffer
    }
}
#endif
