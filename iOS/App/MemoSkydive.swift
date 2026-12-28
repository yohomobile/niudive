import Foundation

/// Calls transcribed on this phone send silence to Skydive for the entire call,
/// including while the local recognizer pauses or restarts.
final class MemoSkydiveInput: VoiceInput, @unchecked Sendable {
    private let remote: any VoiceInput
    private let local: (any VoiceInput)?
    private let enableRemote: (Bool) -> Void
    private let stopRemote: () -> Void
    private let clock: () -> Double
    private let lock = NSLock()
    /// Wait for in-flight delivery before stopping or draining. The local
    /// converter can query state without holding the audio state lock.
    private let localDelivery = NSRecursiveLock()
    private var armed = false
    private var stopped = false
    /// Drain late samples and speaker echo when replacing a session.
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
    var suppressing: Bool { lock.withLock { !stopped && (local != nil || clock() < silentUntil) } }

    func arm() {
        lock.withLock {
            guard !stopped else { return }
            armed = true
            enableRemote(true)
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
            let draining = clock() < silentUntil
            remote.pushPCM(local != nil || draining ? Data(count: pcm.count) : pcm)
            return local != nil && !draining
        }
    }
}
