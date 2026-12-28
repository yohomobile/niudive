import Foundation

/// Hears the owner beside Skydive, on this phone, for three things that can't be
/// left to a model: "停", what they said about paying, and "记住…". It never
/// passes a request on, answers one or holds one back, and a call goes on
/// without it.
@MainActor final class OwnerEars {
    let input = LiveVoice(rate: 16_000)
    private let latch: StopLatch
    private let makeEars: () -> any CallEars
    private let pause: (Int) -> Duration
    private var listener: Task<Void, Never>?
    private var ears: (any CallEars)?
    private var closed = false
    /// Words reach the phone now. Without that, a stop can't be lifted by voice.
    private(set) var listening = false

    /// Its own voice, or a question on the screen: only a stop counts then.
    var permitted: () -> Bool = { true }
    /// Skydive asked something, and "取消" can be the answer.
    var answering: () -> Bool = { false }
    var stopped: (String) -> Void = { _ in }
    /// Anything else the owner said, first in parts and then whole.
    var hearing: (String) -> Void = { _ in }
    var said: (String) -> Void = { _ in }

    init(latch: StopLatch, pause: @escaping (Int) -> Duration = { .seconds(min(30, 1 << min($0, 5))) }, makeEars: @escaping () -> any CallEars) {
        self.latch = latch
        self.pause = pause
        self.makeEars = makeEars
    }

    /// Returns at once. Speech recognition loads behind the call.
    func start() {
        guard !closed, listener == nil else { return }
        listener = Task(priority: .utility) { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let source = self?.makeEars() else { return }
                do {
                    try await source.open()
                    guard let self, !closed, !Task.isCancelled else { source.close(); return }
                    ears = source
                    input.send = { [weak source] in source?.send($0) }
                    input.enabled = true
                    listening = true
                    while let words = try await source.next() {
                        guard !closed, !Task.isCancelled else { break }
                        failures = 0
                        if words.final { hear(words.text) } else { overhear(words.text) }
                    }
                } catch {}
                source.close()
                guard let self, !closed, !Task.isCancelled else { return }
                input.enabled = false
                input.send = nil
                ears = nil
                listening = false
                failures += 1
                let wait = pause(failures)
                // Nobody could say "go on" now, so a stop must not last.
                let held = latch.blocks, count = latch.count
                do { try await Task.sleep(for: held ? min(wait, .seconds(4)) : wait) } catch { return }
                if held, !closed { latch.release(only: count) }
            }
        }
    }
    func close() {
        closed = true
        listening = false
        listener?.cancel()
        listener = nil
        ears?.close()
        ears = nil
        input.stop()
    }

    private func overhear(_ words: String) {
        latch.overhear(words)
        if permitted() { hearing(words) }
    }
    func hear(_ words: String) {
        guard !closed else { return }
        if answering(), permitted(), StopWords.declines(words) {
            // It is an answer, and Skydive heard it. It lifts no stop.
            if !latch.stopped { latch.release() }
            said(words)
            return
        }
        if latch.decide(words) {
            stopped(words)
            return
        }
        guard permitted(), words.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        latch.release()
        said(words)
    }
}
