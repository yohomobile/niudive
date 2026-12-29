import Foundation

/// An opted-in call uses the owner's text channel for regular commands. The
/// WebRTC microphone receives silence even during startup, a failure or revoke.
@MainActor final class SkydiveVoice {
    let input = LiveVoice(rate: 16_000)
    private let memory: MemoConversation
    private let assistant: DiveAssistant
    private let makeEars: () -> any CallEars
    private var ears: (any CallEars)?
    private var listener: Task<Void, Never>?
    private var reply: Task<Void, Never>?
    private var epoch = 0
    private var turn = 0
    private var closed = false
    private(set) var localOnly = false

    var permitted: () -> Bool = { false }
    var forward: (String) -> Bool = { _ in false }
    var speak: (String) async -> Void = { _ in }
    var failed: () -> Void = {}
    var answeringPhone: () -> Bool = { false }
    var heard: () -> Void = {}
    var onLocal: () -> Void = {}
    var typedCommand: ((String) -> Bool)?
    var chat: ((String) async -> Void)?
    /// Holds every gesture back, shared with whoever delivers them.
    let latch: StopLatch
    /// The owner said stop, in these words. Heard even when nothing else is.
    var stopped: (String) -> Void = { _ in }
    /// Everything else the owner says, before anything is made of it.
    var said: (String) -> Void = { _ in }

    init(memory: MemoConversation, models: DiveAssistant.Models = .init(), latch: StopLatch = StopLatch(), makeEars: @escaping () -> any CallEars) {
        self.memory = memory
        self.assistant = DiveAssistant(memory: memory, models: models)
        self.makeEars = makeEars
        self.latch = latch
    }

    /// Prepare before going live, so the first question doesn't disappear
    /// while the speech model is loading. Never retry with cloud audio.
    func prepare() async throws {
        guard !closed else { throw CancellationError() }
        if ears != nil { return }
        assistant.prepare()
        let source = makeEars()
        let id = epoch
        do {
            try await source.open()
            guard id == epoch, !closed, !Task.isCancelled else { throw CancellationError() }
            ears = source
        } catch {
            source.close()
            throw error
        }
    }

    /// A transcript cannot cross the boundary between the shared app and
    /// NiuDive. Restart the recognizer even if the inactive event was skipped.
    func start(localOnly: Bool = false) {
        guard !closed else { return }
        if self.localOnly != localOnly {
            if listener != nil || ears != nil { pause() }
            self.localOnly = localOnly
        }
        guard listener == nil else { return }
        let id = epoch
        listener = Task { [weak self] in
            do {
                try await self?.prepare()
                guard let source = self?.ears, self?.epoch == id, !Task.isCancelled else { return }
                self?.input.send = { [weak source] in source?.send($0) }
                self?.input.enabled = true
                while let words = try await source.next() {
                    guard self?.epoch == id, !Task.isCancelled else { return }
                    if words.final { self?.accept(words.text) } else { self?.latch.overhear(words.text) }
                }
            } catch {}
            guard let self, epoch == id, !Task.isCancelled else { return }
            pause()
            failed()
        }
    }

    /// A different question or an explicit owner action invalidates both
    /// the pending HTTP response and any delayed continuation after speech.
    func interrupt(clearTopic: Bool = true) {
        turn &+= 1
        reply?.cancel()
        reply = nil
        assistant.cancel(clear: clearTopic)
    }

    func pause() {
        epoch &+= 1
        listener?.cancel()
        listener = nil
        input.enabled = false
        input.send = nil
        ears?.close()
        ears = nil
        interrupt()
    }

    func close() {
        closed = true
        pause()
        assistant.close()
        input.stop()
    }

    @discardableResult func accept(_ raw: String, typed: Bool = false) -> Bool {
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:(?:hey|hi)[\s,]+|[嘿嗨][\s，、]*)?sky\s*dive(?![a-z])[\s,，。:：、.]*"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
        guard !closed else { return false }
        let answering = answeringPhone()
        // Before anything that can say no: a stop needs no model and no permission.
        if answering, permitted(), StopWords.declines(words) {
            // After a stop, only an answer that was really sent lets go: see `begun`.
            if !latch.stopped { latch.release() }
        } else if latch.decide(words) {
            interrupt(clearTopic: false)
            stopped(words)
            return true
        }
        guard permitted(), words.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        said(words)
        let start = ProcessInfo.processInfo.systemUptime
        let plan = assistant.plan(words, answeringPhone: answering, stopped: latch.stopped)
        guard !localOnly || plan.foreground || (typed && plan == .phone) else { return false }
        heard()
        interrupt(clearTopic: plan == .phone)
        let number = turn
        if plan == .phone {
            let sent = typed ? typedCommand?(words) == true : forward(words)
            if sent { begun(since: start) }
            else if !typed { failed() }
            return sent
        }
        onLocal()
        reply = Task { [weak self, assistant] in
            guard self?.turn == number, !Task.isCancelled, self?.permitted() == true else { return }
            let result: DiveAssistant.Result
            do {
                result = try await assistant.resolve(plan, words: words, localOnly: self?.localOnly != false, typed: typed)
            } catch {
                guard !Task.isCancelled, self?.turn == number else { return }
                result = .speech(MemoVoiceIntent.chinese(words) ? "这次没能完成，请再试一次。" : "Please try again.")
            }
            guard let self, turn == number, !Task.isCancelled, permitted() else { return }
            switch result {
            case .ignored: return
            case .conversation(let line):
                memory.record("On-device conversation", since: start)
                if let chat { await chat(line) } else { await speak(line) }
            case .speech(let line):
                memory.record(memory.status.label, since: start)
                await speak(line)
            case .phone:
                guard typed || !localOnly else { return }
                assistant.cancel(clear: true)
                let sent = typed ? typedCommand?(words) == true : forward(words)
                if sent { begun(since: start) }
                else if typed { await speak(MemoVoiceIntent.chinese(words) ? "没有发出指令，请再试一次。" : "Command not sent. Please try again.") }
                else { failed() }
            case .preview(let preference):
                guard !localOnly, memory.enabled, memory.allowsHints else { return }
                if forward(preference.preview) { latch.release(); memory.record("Confirmed preview", since: start) }
                else { failed() }
            }
        }
        return true
    }

    /// A new request is the only thing that lets the phone move again.
    private func begun(since start: TimeInterval) {
        latch.release()
        assistant.commanded()
        memory.forwardedCommand(since: start)
    }
}
