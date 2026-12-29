import Foundation

/// The log of earlier builds goes once. Voices, settings and keys stay.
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
        Leftovers.clear(in: home, store: store)
        precondition(!files.fileExists(atPath: home.path))
        store.removePersistentDomain(forName: suite)

        let kept = ["BetterVoice/mandarin-v1/verified", "BetterVoice/kokoro/a.bin", "BetterVoice/trying", "Mind-1/weights.bin"], log = "on-this-iphone.log"
        for path in kept + [log] { try write(path) }
        let gone = ["flight.mandarinTimbre", "flight.betterVoice.mandarin"]
        let settings = ["flight.betterVoice", "flight.voice.chinese", "NiuMemoSpeechLanguage", "brain", "tokenqiao-on", "tokenqiao-model", "crash-notes"]
        for key in gone + settings { store.set("set", forKey: key) }
        Leftovers.clear(in: home, store: store)
        precondition(!has(log))
        for path in kept { precondition(has(path), path) }
        for key in gone { precondition(store.object(forKey: key) == nil, key) }
        for key in settings { precondition(store.string(forKey: key) == "set", key) }
        // The log written since then belongs to this build and stays.
        try write(log, "new")
        Leftovers.clear(in: home, store: store)
        precondition(has(log))
        print("PASS leftovers: the old log goes once, voices, settings and keys stay")
    }
}
