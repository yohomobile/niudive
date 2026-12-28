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
    static func main() async {
        let normal = Data(repeating: 0x31, count: 960)
        let privateWords = Data(repeating: 0x57, count: 960)
        let silent = Data(count: privateWords.count)
        let clock = { ProcessInfo.processInfo.systemUptime }
        let remote = RemoteVoice()
        var now = clock()
        let audio = MemoSkydiveInput(remote: remote, enable: remote.enable, stop: remote.stop, clock: { now })
        audio.pushPCM(normal)
        precondition(audio.begin() == nil && remote.events.isEmpty)

        audio.arm()
        audio.pushPCM(normal)
        let first = audio.begin()!
        precondition(remote.events == [.enable(true), .sample(normal), .enable(false), .enable(true)])
        precondition(audio.begin() == nil)
        var firstSamples = first.audio.makeAsyncIterator()
        audio.pushPCM(privateWords)
        let spoken = await firstSamples.next()
        precondition(spoken == privateWords && remote.events.last == .sample(silent))
        audio.endSamples(first.id)
        audio.pushPCM(privateWords)
        let ended = await firstSamples.next()
        precondition(ended == nil && remote.events.last == .sample(silent))

        audio.end(first.id)
        audio.pushPCM(privateWords)
        precondition(audio.suppressing && remote.events.last == .sample(silent))
        now += 1
        audio.pushPCM(normal)
        precondition(!audio.suppressing && remote.events.last == .sample(normal))

        let second = audio.begin()!
        audio.end(first.id)
        audio.endSamples(first.id)
        DispatchQueue.concurrentPerform(iterations: 32) { _ in audio.pushPCM(privateWords) }
        precondition(Array(remote.events.suffix(32)) == Array(repeating: .sample(silent), count: 32))
        var secondSamples = second.audio.makeAsyncIterator()
        let fresh = await secondSamples.next()
        precondition(fresh == privateWords && audio.suppressing)

        let nextRemote = RemoteVoice()
        let replacement = MemoSkydiveInput(remote: nextRemote, enable: nextRemote.enable, stop: nextRemote.stop, clock: { now })
        if audio.suppressing { replacement.drainAfterRejoin() }
        audio.stop()
        audio.end(second.id)
        audio.arm()
        audio.pushPCM(privateWords)
        precondition(remote.events.last == .stop && audio.begin() == nil)

        replacement.arm()
        replacement.pushPCM(privateWords)
        precondition(nextRemote.events.last == .sample(silent) && replacement.begin() == nil)
        now += 1
        replacement.pushPCM(normal)
        precondition(nextRemote.events.last == .sample(normal))
        precondition(!remote.events.contains(.sample(privateWords)) && !nextRemote.events.contains(.sample(privateWords)))
        await checkAutomatic(normal: normal, privateWords: privateWords, silent: silent)
        checkGateSerialization(normal: normal, privateWords: privateWords, silent: silent)
        await PrivateSessionHarness.check()
        print("Skydive mic: direct and automatic routes, exclusive private capture, drain, stop and safe rejoin passed")
    }

    private static func checkAutomatic(normal: Data, privateWords: Data, silent: Data) async {
        let remote = RemoteVoice(), local = RemoteVoice()
        var now = 1.0
        let audio = MemoSkydiveInput(remote: remote, local: local, enable: remote.enable, stop: remote.stop, clock: { now })

        audio.pushPCM(normal)
        precondition(remote.events.isEmpty && local.events.isEmpty && audio.suppressing)
        audio.arm()
        audio.pushPCM(normal)
        precondition(remote.events == [.enable(true), .sample(silent)] && local.events == [.sample(normal)])

        let turn = audio.begin()!
        var samples = turn.audio.makeAsyncIterator()
        audio.pushPCM(privateWords)
        let spoken = await samples.next()
        precondition(spoken == privateWords && local.events == [.sample(normal)] && remote.events.last == .sample(silent))

        audio.endSamples(turn.id)
        audio.pushPCM(privateWords)
        let finished = await samples.next()
        precondition(finished == nil && local.events == [.sample(normal)])

        audio.end(turn.id)
        audio.pushPCM(privateWords)
        precondition(local.events == [.sample(normal)] && remote.events.last == .sample(silent))
        now += 1
        audio.pushPCM(normal)
        precondition(local.events == [.sample(normal), .sample(normal)] && remote.events.last == .sample(silent))

        let nextRemote = RemoteVoice(), nextLocal = RemoteVoice()
        let replacement = MemoSkydiveInput(remote: nextRemote, local: nextLocal, enable: nextRemote.enable,
            stop: nextRemote.stop, clock: { now })
        if audio.suppressing { replacement.drainAfterRejoin() }
        audio.stop()
        audio.arm()
        audio.pushPCM(privateWords)
        precondition(audio.begin() == nil && !audio.suppressing && remote.events.last == .stop)
        precondition(local.events == [.sample(normal), .sample(normal)])

        replacement.arm()
        replacement.pushPCM(privateWords)
        precondition(nextLocal.events.isEmpty && nextRemote.events.last == .sample(silent))
        now += 1
        replacement.pushPCM(normal)
        precondition(nextLocal.events == [.sample(normal)] && nextRemote.events.last == .sample(silent))
        let sent = (remote.events + nextRemote.events).compactMap { event -> Data? in
            if case .sample(let pcm) = event { return pcm }
            return nil
        }
        precondition(!sent.isEmpty && sent.allSatisfy { $0 == silent })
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
            precondition(audio.begin() != nil)
            gateReady.signal()
        }
        precondition(gateRequested.wait(timeout: .now() + 2) == .success)
        precondition(gateReady.wait(timeout: .now() + 0.05) == .timedOut)
        localMayFinish.signal()
        precondition(gateReady.wait(timeout: .now() + 2) == .success)
        audio.pushPCM(privateWords)
        precondition(local.events == [.sample(normal)] && remote.events.last == .sample(silent))
        audio.stop()
    }
}
