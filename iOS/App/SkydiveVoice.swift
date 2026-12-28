import Foundation

/// An opted-in call uses the owner's text channel for regular commands. The
/// WebRTC microphone receives silence even during startup, a failure or revoke.
@MainActor final class SkydiveVoice {
    let input = LiveVoice(rate: 16_000)
    private let memory: MemoConversation
    private let makeEars: () -> any CallEars
    private var ears: (any CallEars)?
    private var listener: Task<Void, Never>?
    private var reply: Task<Void, Never>?
    private var epoch = 0
    private var turn = 0
    private var closed = false

    var permitted: () -> Bool = { false }
    var forward: (String) -> Bool = { _ in false }
    var speak: (String) async -> Void = { _ in }
    var failed: () -> Void = {}
    var heard: () -> Void = {}

    init(memory: MemoConversation, makeEars: @escaping () -> any CallEars) {
        self.memory = memory
        self.makeEars = makeEars
    }

    /// Prepare before going live, so the first question doesn't disappear
    /// while the speech model is loading. Never retry with cloud audio.
    func prepare() async throws {
        guard !closed else { throw CancellationError() }
        if ears != nil { return }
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

    func start() {
        guard !closed, listener == nil else { return }
        let id = epoch
        listener = Task { [weak self] in
            do {
                try await self?.prepare()
                guard let source = self?.ears, self?.epoch == id, !Task.isCancelled else { return }
                self?.input.send = { [weak source] in source?.send($0) }
                self?.input.enabled = true
                while let words = try await source.next() {
                    guard self?.epoch == id, !Task.isCancelled else { return }
                    if words.final { self?.accept(words.text) }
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
        memory.cancelTurn(clearTopic: clearTopic)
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
        input.stop()
    }

    private func accept(_ raw: String) {
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:(?:hey|hi)[\s,]+|[嘿嗨][\s，、]*)?sky\s*dive(?![a-z])[\s,，。:：、.]*"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
        guard permitted(), words.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        heard()
        let start = ProcessInfo.processInfo.systemUptime
        let plan = memory.plan(words)
        interrupt(clearTopic: plan == nil)
        let number = turn
        let zh = MemoVoiceIntent.chinese(words)
        if plan == nil {
            if MemoVoiceIntent.sensitive(words) {
                reply = Task { [weak self] in
                    guard let self, turn == number, !Task.isCancelled, permitted() else { return }
                    await speak(zh ? "这句话没有发送，请换个简短的说法，避免敏感内容。" :
                        "I didn’t send that. Try a shorter request without sensitive details.")
                }
            } else if !forward(words) {
                failed()
            } else {
                memory.record("Ordinary command forwarded", since: start)
            }
            return
        }
        reply = Task { [weak self, memory] in
            guard !Task.isCancelled, self?.turn == number, self?.permitted() == true else { return }
            let answer = await memory.respond(to: words)
            guard let self, turn == number, !Task.isCancelled, permitted() else { return }
            memory.record(memory.status.label, since: start)
            guard let answer else {
                await speak(zh ? "暂时无法读取记忆，请检查 NiuMemo 授权。" :
                    "I couldn’t access your memories. Check your NiuMemo connection.")
                return
            }
            // There is no separate preference field in Skydive. Never put a
            // memory, a generated instruction or a hint in an owner message.
            let depends = MemoResponse.requiresPreference(words)
            // If no preference matched an independent request, do not
            // serialize a negative spoken response before handling it.
            if !depends, answer.continueTask, memory.enabled, memory.status == .missing {
                if !forward(words) { failed() }
                return
            }
            let clarify = depends && answer.continueTask
            let next = zh ? " 请告诉我下一步怎么做。" : " Tell me what to do next."
            await speak(answer.speech + (clarify ? next : ""))
            guard turn == number, !Task.isCancelled, permitted(), memory.enabled,
                  case .preference = plan, answer.continueTask, !depends else { return }
            if !forward(words) { failed() }
        }
    }
}
