import Foundation

protocol VoiceInput: AnyObject {
    func pushPCM(_ pcm: Data)
    var deliveredFrames: UInt { get }
    var droppedFrames: UInt { get }
}

final class RemoteVoice: VoiceInput {
    enum Event: Equatable { case enable(Bool), sample(Data), stop }
    private(set) var events: [Event] = []
    var onSample: (() -> Void)?
    var deliveredFrames: UInt { UInt(events.count) }
    var droppedFrames: UInt { 0 }

    func pushPCM(_ pcm: Data) { events.append(.sample(pcm)); onSample?() }
    func enable(_ on: Bool) { events.append(.enable(on)) }
    func stop() { events.append(.stop) }
}

@main struct MemoSkydiveChecks {
    static func main() {
        let normal = Data(repeating: 0x31, count: 960)
        let privateWords = Data(repeating: 0x57, count: 960)
        let silent = Data(count: privateWords.count)
        let remote = RemoteVoice()
        let audio = MemoSkydiveInput(remote: remote, enable: remote.enable, stop: remote.stop)
        audio.pushPCM(normal)
        precondition(remote.events.isEmpty && !audio.suppressing)
        audio.arm()
        audio.pushPCM(normal)
        audio.stop()
        audio.arm()
        audio.pushPCM(privateWords)
        precondition(remote.events == [.enable(true), .sample(normal), .stop])

        checkAutomatic(normal: normal, privateWords: privateWords, silent: silent)
        checkGateSerialization(normal: normal, privateWords: privateWords, silent: silent)
        print("Skydive mic: direct and on-device speech, remote silence, rejoin drain and serialized stop passed")
    }

    private static func checkAutomatic(normal: Data, privateWords: Data, silent: Data) {
        let remote = RemoteVoice(), local = RemoteVoice()
        var now = 1.0
        let audio = MemoSkydiveInput(remote: remote, local: local, enable: remote.enable, stop: remote.stop, clock: { now })
        audio.pushPCM(normal)
        precondition(remote.events.isEmpty && local.events.isEmpty && audio.suppressing)
        audio.arm()
        audio.pushPCM(normal)
        precondition(remote.events == [.enable(true), .sample(silent)] && local.events == [.sample(normal)])
        DispatchQueue.concurrentPerform(iterations: 32) { _ in audio.pushPCM(privateWords) }
        precondition(Array(remote.events.dropFirst(2)) == Array(repeating: .sample(silent), count: 32))
        precondition(Array(local.events.dropFirst()) == Array(repeating: .sample(privateWords), count: 32))

        // A reconnect must drain late samples, including when consent was
        // withdrawn and the new session has no local recognizer.
        let nextRemote = RemoteVoice(), nextLocal = RemoteVoice(), direct = RemoteVoice()
        let replacement = MemoSkydiveInput(remote: nextRemote, local: nextLocal, enable: nextRemote.enable,
            stop: nextRemote.stop, clock: { now })
        let directReplacement = MemoSkydiveInput(remote: direct, enable: direct.enable, stop: direct.stop, clock: { now })
        if audio.suppressing {
            replacement.drainAfterRejoin()
            directReplacement.drainAfterRejoin()
        }
        let beforeStop = (remote.events, local.events)
        audio.stop()
        audio.stop()
        audio.arm()
        audio.pushPCM(privateWords)
        precondition(!audio.suppressing && remote.events == beforeStop.0 + [.stop])
        precondition(local.events == beforeStop.1)
        for route in [replacement, directReplacement] {
            route.arm()
            route.pushPCM(privateWords)
            precondition(route.suppressing)
        }
        precondition(nextLocal.events.isEmpty && nextRemote.events.last == .sample(silent))
        precondition(direct.events == [.enable(true), .sample(silent)])
        now += 1
        replacement.pushPCM(normal)
        directReplacement.pushPCM(normal)
        precondition(nextLocal.events == [.sample(normal)] && nextRemote.events.last == .sample(silent))
        precondition(!directReplacement.suppressing && direct.events.last == .sample(normal))
    }

    private static func checkGateSerialization(normal: Data, privateWords: Data, silent: Data) {
        let remote = RemoteVoice(), local = RemoteVoice()
        let audio = MemoSkydiveInput(remote: remote, local: local, enable: remote.enable, stop: remote.stop)
        let localStarted = DispatchSemaphore(value: 0), localMayFinish = DispatchSemaphore(value: 0)
        let gateRequested = DispatchSemaphore(value: 0), gateReady = DispatchSemaphore(value: 0)
        local.onSample = { [weak audio] in
            precondition(audio?.suppressing == true, "Local callbacks must not hold the audio state lock")
            localStarted.signal()
            precondition(localMayFinish.wait(timeout: .now() + 2) == .success)
        }
        audio.arm()
        DispatchQueue.global().async { audio.pushPCM(normal) }
        precondition(localStarted.wait(timeout: .now() + 2) == .success)
        DispatchQueue.global().async {
            gateRequested.signal()
            audio.stop()
            gateReady.signal()
        }
        precondition(gateRequested.wait(timeout: .now() + 2) == .success)
        precondition(gateReady.wait(timeout: .now() + 0.05) == .timedOut)
        localMayFinish.signal()
        precondition(gateReady.wait(timeout: .now() + 2) == .success)
        audio.pushPCM(privateWords)
        precondition(local.events == [.sample(normal)] && remote.events == [.enable(true), .sample(silent), .stop])
    }
}
