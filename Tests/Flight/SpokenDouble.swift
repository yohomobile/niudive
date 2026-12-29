import Foundation
import NaturalLanguage

// Stand-ins for the iPhone's audio, on a clock that runs ten times as fast.
struct AVAudioFormat { let sampleRate: Double; init?(standardFormatWithSampleRate rate: Double, channels: Int) { sampleRate = rate } }
typealias AVAudioFrameCount = Int
final class AVAudioPCMBuffer {
    var frameLength = 0, floatChannelData: [UnsafeMutablePointer<Float>]?
    let frameCapacity: Int
    init?(pcmFormat: AVAudioFormat, frameCapacity: Int) {
        self.frameCapacity = frameCapacity
        floatChannelData = [.allocate(capacity: max(1, frameCapacity))]
    }
}
@MainActor final class AVAudioPlayerNode {
    var isPlaying = false
    func playAudio() throws { isPlaying = true }
    func stop() { isPlaying = false; Heard.pack = .distantPast; Heard.log.append("cut") }
    func scheduleBuffer(_ buffer: AVAudioPCMBuffer, completionHandler: (() -> Void)?) {
        if Heard.iphone { Heard.log.append("overlap") }
        Heard.pack = max(Heard.pack, Date()).addingTimeInterval(0.1)
        Heard.log.append("pack " + BetterVoice.shared.made.removeFirst())
    }
}
@MainActor final class AVAudioEngine {
    var isRunning = false
    let mainMixerNode = 0
    func attach(_ player: AVAudioPlayerNode) {}
    func connectNode(_ player: AVAudioPlayerNode, to: Int, format: AVAudioFormat) throws {}
    func start() throws { isRunning = true }
    func stop() { isRunning = false }
}
final class AVSpeechSynthesisVoice {}
final class AVSpeechUtterance { let words: String; var voice: AVSpeechSynthesisVoice?; init(string: String) { words = string } }
@MainActor final class AVSpeechSynthesizer {
    enum Boundary { case immediate }
    var usesApplicationAudioSession = true, isSpeaking = false
    func speak(_ utterance: AVSpeechUtterance) {
        if Heard.pack > Date().addingTimeInterval(0.02) { Heard.log.append("overlap") }
        Heard.log.append("iphone " + utterance.words)
        Heard.iphone = true
        isSpeaking = true
        Task { try? await Task.sleep(for: .milliseconds(120)); isSpeaking = false; Heard.iphone = false }
    }
    func stopSpeaking(at: Boundary) { isSpeaking = false; Heard.iphone = false; Heard.log.append("cut") }
}
@MainActor final class AVAudioSession {
    struct Port { enum Kind { case headphones, bluetoothHFP, bluetoothLE, speaker }; let portType = Kind.speaker }
    struct Route { let outputs = [Port()] }
    let currentRoute = Route()
    static func sharedInstance() -> AVAudioSession { AVAudioSession() }
}
enum PhoneVoice { static func best(for language: String) -> AVSpeechSynthesisVoice? { nil } }
enum SpeechChoice { static let aloud = true, open = true }
@MainActor final class MicRoute { func speaking(muted: Bool) {}; func listening() -> String { "" } }
@MainActor enum Heard { static var log = [String](), iphone = false, pack = Date.distantPast }

/// A voice whose speed and failures the check decides.
@MainActor final class BetterVoice {
    static let shared = BetterVoice()
    var chosen = true, broken: String?, slow = 10, made = [String]()
    func warm() {}
    func pieces(of text: String, language: String) -> [String] { chosen && language == "zh" ? Pieces.pieces(of: text) : [text] }
    func sound(for text: String, language: String) async -> [Float]? {
        guard chosen, language == "zh" else { return nil }
        try? await Task.sleep(for: .milliseconds(slow))
        guard !Task.isCancelled, text != broken else { return nil }
        made.append(text)
        // 0.1 s each.
        return Array(repeating: 0, count: 2_400)
    }
}
