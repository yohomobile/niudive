import Foundation

/// The microphone of a Skydive call. Skydive gets every frame first and as it
/// is. A listener on this phone may get a copy, on its own queue, so nothing it
/// does can hold the call up.
final class SkydiveInput: VoiceInput, @unchecked Sendable {
    private let remote: any VoiceInput
    private let enableRemote: (Bool) -> Void
    private let stopRemote: () -> Void
    private let queue = DispatchQueue(label: "NiuDive.listener", qos: .utility)
    private let lock = NSLock()
    private var armed = false, stopped = false, waiting = 0
    private var side: (any VoiceInput)?
    /// About a second of sound. A listener that far behind loses the rest.
    private static let backlog = 100

    init(remote: any VoiceInput, enable: @escaping (Bool) -> Void, stop: @escaping () -> Void) {
        self.remote = remote
        enableRemote = enable
        stopRemote = stop
    }

    var deliveredFrames: UInt { remote.deliveredFrames }
    var droppedFrames: UInt { remote.droppedFrames }
    var listener: (any VoiceInput)? {
        get { lock.withLock { side } }
        set { lock.withLock { side = newValue } }
    }

    func arm() {
        guard lock.withLock({ guard !stopped, !armed else { return false }; armed = true; return true }) else { return }
        enableRemote(true)
    }
    func stop() {
        guard lock.withLock({ guard !stopped else { return false }; stopped = true; armed = false; side = nil; return true }) else { return }
        stopRemote()
    }

    func pushPCM(_ pcm: Data) {
        let (live, copy): (Bool, (any VoiceInput)?) = lock.withLock {
            guard armed else { return (false, nil) }
            guard let side, waiting < Self.backlog else { return (true, nil) }
            waiting += 1
            return (true, side)
        }
        guard live else { return }
        remote.pushPCM(pcm)
        guard let copy else { return }
        queue.async { [self] in
            copy.pushPCM(pcm)
            lock.withLock { waiting -= 1 }
        }
    }
    /// For checks: everything so far has reached the listener.
    func settle() { queue.sync {} }
}
