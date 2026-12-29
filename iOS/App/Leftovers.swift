import Foundation

/// What builds before 59 left on this iPhone and nothing reads any more. The
/// downloaded voices, the AI on this iPhone and every key stay. TokenQiao still
/// reads its key from the place of the old custom endpoint, so that isn't one.
enum Leftovers {
    private static let slot = "leftovers.log"

    /// Before anything is logged. Once, because the log since then is this
    /// build's own.
    static func clear(in home: URL = .applicationSupportDirectory, store: UserDefaults = .standard) {
        guard !store.bool(forKey: slot) else { return }
        for key in ["flight.mandarinTimbre", "flight.betterVoice.mandarin"] { store.removeObject(forKey: key) }
        let log = home.appending(path: "on-this-iphone.log")
        try? FileManager.default.removeItem(at: log)
        if !FileManager.default.fileExists(atPath: log.path) { store.set(true, forKey: slot) }
    }
}
