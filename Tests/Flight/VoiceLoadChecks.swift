import DiveVoice
import Foundation

enum SpeechChoice { static let better = "flight.betterVoice" }
enum Phone {
    static let home = URL(filePath: CommandLine.arguments[1]), folder = home.appending(path: "BetterVoice")
    static let suite = "niudive-voice-load-" + UUID().uuidString
    nonisolated(unsafe) static let store = UserDefaults(suiteName: suite)!
}

/// Which voice reads after a download, a crash, a hang, a removal and a new launch.
@main struct VoiceLoadChecks {
    @MainActor static func until(_ note: String, _ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(done(), note)
    }
    static func rest() async { try? await Task.sleep(for: .milliseconds(80)) }
    static func mark(_ name: String) -> Bool { FileManager.default.fileExists(atPath: Phone.folder.appending(path: name).path) }

    @MainActor static func main() async throws {
        defer { Phone.store.removePersistentDomain(forName: Phone.suite) }
        Task.detached { try? await Task.sleep(for: .seconds(20)); fatalError("an answer waited for ever") }
        // Nothing is fetched before a choice.
        var voice = BetterVoice()
        voice.get()
        await rest()
        precondition(voice.state == .none && !voice.stored && Fake.log.isEmpty)
        precondition(voice.missing(.iphone, .male) == 122 && voice.missing(.dive, .iphone) == 28)

        // The Chinese voice loads once it's here, without marks: this is no call.
        voice.choose(ChineseVoice.male)
        await until("loaded") { Fake.log.count == 2 }
        precondition(Fake.log == ["load dive", "load male"], "\(Fake.log)")
        precondition(voice.reads("zh") && !voice.reads("en"))

        // The next launch doesn't change who reads English, and the home screen loads nothing.
        Fake.log = []
        voice = BetterVoice()
        precondition(voice.english == .iphone && voice.chinese == .male && voice.state == .ready)
        voice.get()
        await rest()
        precondition(Fake.log.isEmpty, "\(Fake.log)")

        // A call does, one voice after the other, and marks them while it does.
        voice.choose(EnglishVoice.dive)
        await until("chosen") { Fake.log.count == 2 }
        await rest()
        Fake.log = []
        voice.warm(); voice.warm()
        await until("warm") { Fake.log.count == 2 }
        await rest()
        precondition(Fake.log == ["load dive trying", "load male trying-mandarin"], "\(Fake.log)")
        precondition(!mark("trying") && !mark("trying-mandarin"))
        Fake.log = []
        let sound1 = await voice.sound(for: "好", language: "zh")
        precondition(sound1 != nil)
        let sound2 = await voice.sound(for: "Done", language: "en")
        precondition(sound2 != nil)
        let sound3 = await voice.sound(for: "Fertig", language: "de")
        precondition(sound3 == nil)
        let sound4 = await voice.sample("好", .female)
        precondition(sound4 != nil)
        let sound5 = await voice.sample("Done", .dive)
        precondition(sound5 != nil)
        precondition(Fake.log == ["male trying-mandarin", "dive trying", "female", "dive"], "\(Fake.log)")

        // A voice that fails, or never answers, holds an answer up a few times at most.
        Fake.hangs = true
        for turn in 1...4 {
            let start = Date()
            let sound6 = await voice.sound(for: "好", language: "zh")
            precondition(sound6 == nil)
            let took = Date().timeIntervalSince(start)
            precondition(turn < 4 ? took > 0.35 && took < 1 : took < 0.1, "\(turn): \(took)")
        }
        // Whoever says something else meanwhile doesn't wait at all, and that is no failure.
        Fake.hangs = false
        voice.warm()
        await rest()
        Fake.hangs = true
        for _ in 1...4 {
            let start = Date(), asked = Task { await voice.sound(for: "好", language: "zh") }
            try await Task.sleep(for: .milliseconds(20))
            asked.cancel()
            let given = await asked.value
            precondition(given == nil && Date().timeIntervalSince(start) < 0.3)
        }
        Fake.hangs = false
        let sound7 = await voice.sound(for: "好", language: "zh")
        precondition(sound7 != nil, "loading again brings it back")

        // One that hung or crashed left its mark. Only that one is given up.
        precondition(mark("trying-mandarin"))
        voice = BetterVoice()
        precondition(voice.chinese == .iphone && voice.english == .dive && !mark("trying-mandarin"))
        precondition(BetterVoice().chinese == .iphone)

        // While it's still loading an answer waits even less.
        voice.choose(ChineseVoice.female)
        await rest()
        voice = BetterVoice()
        Fake.slow = 300
        let start = Date()
        let sound8 = await voice.sound(for: "好", language: "zh")
        precondition(sound8 == nil)
        precondition(Date().timeIntervalSince(start) < 0.28)
        Fake.slow = 0
        await rest()

        voice.remove()
        precondition(!voice.stored && !voice.reads("en") && !voice.reads("zh") && BetterVoice().english == .iphone)

        // Half a download can be removed, and tried again.
        Fake.halfway = true
        voice.choose(ChineseVoice.male)
        await until("failed") { voice.state == .failed }
        precondition(voice.stored && !voice.reads("zh") && BetterVoice().stored)
        voice.remove()
        precondition(!voice.stored && !BetterVoice().stored && voice.state == .none)
        Fake.halfway = false
        print("PASS voice loading: choices stay, crashes and hangs give way, no marks outside calls, removal")
    }
}
