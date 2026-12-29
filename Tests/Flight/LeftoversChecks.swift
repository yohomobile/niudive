import Foundation

/// What earlier builds left behind goes. Everything still in use stays.
@main struct LeftoversChecks {
    static func main() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "leftovers-" + UUID().uuidString)
        let suite = "leftovers-" + UUID().uuidString, store = UserDefaults(suiteName: suite)!
        defer { try? files.removeItem(at: home); store.removePersistentDomain(forName: suite) }
        func write(_ path: String, _ words: String = "x") throws {
            let file = home.appending(path: path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(words.utf8).write(to: file)
        }
        func has(_ path: String) -> Bool { files.fileExists(atPath: home.appending(path: path).path) }

        // A new install has nothing to clear and must not fail.
        Leftovers.clearLog(in: home, store: store)
        Leftovers.clearVoice(in: home, store: store)
        precondition(!files.fileExists(atPath: home.path))
        store.removePersistentDomain(forName: suite)

        let voice = ["BetterVoice/mandarin-v1/verified", "BetterVoice/mandarin-v1/kokoro-82m-coreml/ANE-zh/voices/zf_001.bin", "BetterVoice/trying-mandarin"]
        let kept = ["BetterVoice/model.bin", "BetterVoice/trying", "Mind-1/weights.bin", "coreai-cache/part"]
        let log = "on-this-iphone.log"
        for path in voice + kept + [log] { try write(path) }
        let gone = ["flight.mandarinTimbre", "flight.betterVoice.mandarin"]
        let settings = ["flight.betterVoice", "NiuMemoSpeechLanguage", "brain", "tokenqiao-on", "tokenqiao-model", "crash-notes"]
        for key in gone + settings { store.set("set", forKey: key) }

        Leftovers.clearLog(in: home, store: store)
        precondition(!has(log))
        precondition(voice.allSatisfy(has), "clearing the log must leave the voice to its own step")
        Leftovers.clearVoice(in: home, store: store)
        precondition(!has("BetterVoice/mandarin-v1") && !has("BetterVoice/trying-mandarin"))
        for path in kept { precondition(has(path), path) }
        for key in gone { precondition(store.object(forKey: key) == nil, key) }
        for key in settings { precondition(store.string(forKey: key) == "set", key) }

        // The log written since then belongs to this build and stays.
        try write(log, "new")
        Leftovers.clearLog(in: home, store: store)
        precondition(has(log))
        // A voice folder that was only half removed goes at the next launch.
        try write(voice[1])
        Leftovers.clearVoice(in: home, store: store)
        precondition(!has("BetterVoice/mandarin-v1") && has("BetterVoice/model.bin"))
        print("PASS leftovers: Mandarin voice and old log go, everything in use stays")
    }
}
