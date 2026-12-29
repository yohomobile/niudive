import AVFAudio
import Foundation

/// Playback for previews and for the Library while there is no active call.
@MainActor final class MandarinPlayback {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var turn: UUID?

    func play(_ sounds: [[Float]], ended: @escaping @MainActor () -> Void) -> Bool {
        stop()
        let samples = sounds.flatMap { $0 }
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let audio = AVAudioSession.sharedInstance()
        engine.attach(player)
        do {
            try audio.setCategory(.playback, options: [.mixWithOthers])
            try audio.setActive(true)
            self.engine = engine
            self.player = player
            try engine.connectNode(player, to: engine.mainMixerNode, format: format)
            try engine.start()
            try player.playAudio()
        } catch {
            stop()
            return false
        }
        let id = UUID()
        turn = id
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.turn == id else { return }
                self.stop()
                ended()
            }
        }
        return true
    }

    func stop() {
        turn = nil
        player?.stop()
        if let engine {
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        player = nil
        engine = nil
    }
}
