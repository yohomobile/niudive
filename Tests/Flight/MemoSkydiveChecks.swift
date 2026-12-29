import Foundation

protocol VoiceInput: AnyObject {
    func pushPCM(_ pcm: Data)
    var deliveredFrames: UInt { get }
    var droppedFrames: UInt { get }
}

final class Heard: VoiceInput, @unchecked Sendable {
    private let lock = NSLock()
    private var all = [Data]()
    var frames: [Data] { lock.withLock { all } }
    var slow: DispatchSemaphore?
    var deliveredFrames: UInt { UInt(frames.count) }
    var droppedFrames: UInt { 0 }
    func pushPCM(_ pcm: Data) { slow?.wait(); lock.withLock { all.append(pcm) } }
}

@main struct MemoSkydiveChecks {
    static func main() {
        var switched = [String]()
        let skydive = Heard(), phone = Heard()
        let mic = SkydiveInput(remote: skydive, enable: { switched.append("on \($0)") }, stop: { switched.append("stop") })
        let words = (0..<40).map { Data(repeating: UInt8($0 + 1), count: 960) }
        mic.pushPCM(words[0])
        precondition(skydive.frames.isEmpty && switched.isEmpty)
        mic.arm(); mic.arm()
        // Every frame is the owner's voice, untouched and in order, with or without a listener.
        words[..<20].forEach(mic.pushPCM)
        mic.listener = phone
        words[20...].forEach(mic.pushPCM)
        mic.settle()
        precondition(skydive.frames == words && phone.frames == Array(words[20...]) && switched == ["on true"])

        // A listener that hangs costs Skydive nothing, and loses sound rather than piling it up.
        let stuck = Heard(), gate = DispatchSemaphore(value: 0)
        stuck.slow = gate
        mic.listener = stuck
        let start = DispatchTime.now().uptimeNanoseconds
        for number in 0..<500 { mic.pushPCM(words[number % 40]) }
        let took = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        precondition(skydive.frames.count == 540 && took < 250, "\(took) ms")
        for _ in 0..<500 { gate.signal() }
        mic.settle()
        precondition(stuck.frames.count == 100, "\(stuck.frames.count)")

        mic.stop(); mic.stop(); mic.arm()
        mic.pushPCM(words[0])
        precondition(skydive.frames.count == 540 && switched == ["on true", "stop"])
        print(String(format: "PASS Skydive hears the owner's own voice; a stuck listener cost it %.3f ms a frame", took / 500))
    }
}
