import Foundation

protocol VoiceInput: AnyObject {
    func pushPCM(_ pcm: Data)
    var deliveredFrames: UInt { get }
    var droppedFrames: UInt { get }
}

final class RemoteVoice: VoiceInput {
    enum Event: Equatable { case enable(Bool), sample(Data), stop }
    private(set) var events: [Event] = []
    var deliveredFrames: UInt { UInt(events.count) }
    var droppedFrames: UInt { 0 }

    func pushPCM(_ pcm: Data) { events.append(.sample(pcm)) }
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
        await PrivateSessionHarness.check()
        print("Skydive private mic: normal passthrough, remote silence, private capture, stale turn rejection and safe rejoin passed")
    }
}
