import Foundation

/// Hears the owner beside Skydive, on this phone, for what they want kept in
/// NiuMemo. It never passes a request on, answers one or holds a step back, and
/// a call goes on without it.
@MainActor final class OwnerEars {
    let input = LiveVoice(rate: 16_000)
    private let makeEars: () -> any CallEars
    private let pause: (Int) -> Duration
    private var listener: Task<Void, Never>?
    private var ears: (any CallEars)?
    private var closed = false

    /// Not while the phone's own voice speaks or a question is on the screen.
    var permitted: () -> Bool = { true }
    /// What the owner said, first in parts and then whole.
    var hearing: (String) -> Void = { _ in }
    var said: (String) -> Void = { _ in }

    init(pause: @escaping (Int) -> Duration = { .seconds(min(30, 1 << min($0, 5))) }, makeEars: @escaping () -> any CallEars) {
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
                    while let words = try await source.next() {
                        guard !closed, !Task.isCancelled else { break }
                        failures = 0
                        hear(words.text, final: words.final)
                    }
                } catch {}
                source.close()
                guard let self, !closed, !Task.isCancelled else { return }
                input.enabled = false
                input.send = nil
                ears = nil
                failures += 1
                do { try await Task.sleep(for: pause(failures)) } catch { return }
            }
        }
    }
    func close() {
        closed = true
        listener?.cancel()
        listener = nil
        ears?.close()
        ears = nil
        input.stop()
    }
    private func hear(_ words: String, final: Bool) {
        guard permitted(), words.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        if final { said(words) } else { hearing(words) }
    }
}
