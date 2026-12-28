import Foundation

/// Deliberately returns a result after cancellation. The production gate must
/// discard it independently of the recognizer and of the next private turn.
enum PhoneEars {
    static func waitForPrivateExit(_ task: Task<Void, Never>) {
        precondition(task.isCancelled)
    }
}

@MainActor enum MemoSkydiveSpeech {
    static var waiting: [CheckedContinuation<String?, Never>] = []

    static func listen(to audio: AsyncStream<Data>, onReady: () -> Void) async throws -> String? {
        onReady()
        return await withCheckedContinuation { waiting.append($0) }
    }

    static func returnFirst(_ words: String) { waiting.removeFirst().resume(returning: words) }
}

@MainActor final class PrivateSessionHarness {
    private final class Clock { var now = 1.0 }
    private struct Channel {
        enum ReadyState { case open }
        let readyState = ReadyState.open
    }

    private var active = true
    private var channel: Channel? = Channel()
    private var asked: UUID?
    private var checking = false
    private var memoTurn: (id: UUID, status: @MainActor (MemoSkydiveStatus) -> Void)?
    private var memoTask: Task<Void, Never>?
    private var memoPreparation: Task<Void, Never>?
    private let clock = Clock()
    private let remote = RemoteVoice()
    private lazy var memoInput = MemoSkydiveInput(remote: remote, enable: remote.enable, stop: remote.stop,
        clock: { [clock] in clock.now })

    private func fence() {}

    private func close() {
        active = false
        memoInput.stop()
        cancelPrivateMemo()
    }

    static func check() async {
        let session = Self()
        session.memoInput.arm()
        var states: [MemoSkydiveStatus] = []
        var heard: [String] = []
        func start() -> Bool {
            session.beginPrivateMemo(status: { states.append($0) }, receive: { heard.append($0) })
        }

        session.asked = UUID()
        precondition(!start())
        session.asked = nil
        precondition(start())
        await waitUntil { MemoSkydiveSpeech.waiting.count == 1 }
        session.cancelPrivateMemo()
        precondition(states == [.preparing, .listening, .finished])
        session.clock.now += 1

        precondition(start())
        await waitUntil { MemoSkydiveSpeech.waiting.count == 2 }
        MemoSkydiveSpeech.returnFirst("obsolete transcript")
        MemoSkydiveSpeech.returnFirst("authorized transcript")
        await waitUntil { states.last == .finished }
        precondition(heard == ["authorized transcript"])
        precondition(states.suffix(4) == [.preparing, .listening, .processing, .finished])

        session.clock.now += 1
        precondition(start())
        await waitUntil { MemoSkydiveSpeech.waiting.count == 1 }
        session.close()
        MemoSkydiveSpeech.returnFirst("closed transcript")
        for _ in 0..<20 { await Task.yield() }
        precondition(states.suffix(3) == [.preparing, .listening, .finished])
        precondition(heard == ["authorized transcript"])
        precondition(session.remote.events.last == .stop && !start())
    }

    private static func waitUntil(_ predicate: () -> Bool) async {
        for _ in 0..<100 {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        preconditionFailure("Timed out waiting for the private voice gate")
    }
    // Production PhoneSession methods are appended here by MemoSkydive.sh.
}
