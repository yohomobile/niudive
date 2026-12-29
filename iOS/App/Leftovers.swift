import Foundation

/// What builds before 59 left on this iPhone and nothing reads any more: the
/// Mandarin voice, about 90 MB, and what their log wrote. The English voice,
/// the AI on this iPhone and every key stay. TokenQiao still reads its key
/// from the place of the old custom endpoint, so that isn't a leftover.
enum Leftovers {
    private static let logSlot = "leftovers.log"

    /// Before anything is logged. The voice is many files, so it goes on the side.
    static func clear() {
        clearLog(in: .applicationSupportDirectory, store: .standard)
        Task.detached(priority: .utility) { clearVoice(in: .applicationSupportDirectory, store: .standard) }
    }
    /// Once. The log since then is this build's own and stays.
    static func clearLog(in home: URL, store: UserDefaults) {
        guard !store.bool(forKey: logSlot), remove(home.appending(path: "on-this-iphone.log")) else { return }
        store.set(true, forKey: logSlot)
    }
    /// At every launch, so that one cut short is finished at the next.
    static func clearVoice(in home: URL, store: UserDefaults) {
        let folder = home.appending(path: "BetterVoice")
        for name in ["mandarin-v1", "trying-mandarin"] { remove(folder.appending(path: name)) }
        for key in ["flight.mandarinTimbre", "flight.betterVoice.mandarin"] { store.removeObject(forKey: key) }
    }
    /// Whether it's gone, also when it was never there.
    @discardableResult private static func remove(_ item: URL) -> Bool {
        try? FileManager.default.removeItem(at: item)
        return !FileManager.default.fileExists(atPath: item.path)
    }
}
