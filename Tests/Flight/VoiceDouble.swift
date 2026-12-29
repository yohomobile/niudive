import Foundation

/// What the stand-in voices do. Set between steps, never during one.
public enum Fake {
    nonisolated(unsafe) public static var slow = 0, hangs = false, fails = false, halfway = false
    /// Loads and sounds, and which marks were there meanwhile.
    nonisolated(unsafe) public static var log = [String]()
    static let lock = NSLock()
    static func work(_ name: String, _ folder: URL) async throws {
        let marks = ["trying", "trying-mandarin"].filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
        lock.withLock { log.append(([name] + marks).joined(separator: " ")) }
        if hangs { await withCheckedContinuation { (stuck: CheckedContinuation<Void, Never>) in lock.withLock { waiting.append(stuck) } } }
        if slow > 0 { try? await Task.sleep(for: .milliseconds(slow)) }
        if fails { throw CocoaError(.fileReadUnknown) }
    }
    nonisolated(unsafe) static var waiting = [CheckedContinuation<Void, Never>]()
    static func fetch(_ name: String, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        if halfway { throw URLError(.networkConnectionLost) }
        try Data().write(to: folder.appending(path: name + "/all"))
    }
    static func there(_ name: String, _ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: name).path) }
}
public enum VoiceFiles {
    public static let bytes = 28_000_000
    public static func complete(in folder: URL) -> Bool { Fake.there("dive/all", folder) }
    public static func stored(in folder: URL) -> Bool { Fake.there("dive", folder) }
    public static func remove(from folder: URL) { try? FileManager.default.removeItem(at: folder.appending(path: "dive")) }
    public static func download(to folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws { try Fake.fetch("dive", to: folder) }
}
public enum MandarinVoiceFiles {
    public static let bytes = 94_000_000
    public static func complete(in folder: URL) -> Bool { Fake.there("mandarin/all", folder) }
    public static func stored(in folder: URL) -> Bool { Fake.there("mandarin", folder) }
    public static func remove(from folder: URL) { try? FileManager.default.removeItem(at: folder.appending(path: "mandarin")) }
    public static func download(to folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws { try Fake.fetch("mandarin", to: folder) }
}
public actor ReplyVoice {
    let folder: URL
    public static func speaks(_ language: String) -> Bool { language == "en" }
    public init(_ folder: URL) { self.folder = folder }
    public func load() async throws { try await Fake.work("load dive", folder) }
    public func sound(for text: String, language: String) async throws -> [Float] { try await Fake.work("dive", folder); return [1] }
}
public actor MandarinVoice {
    public enum Speaker: String, Sendable { case male, female }
    let folder: URL
    public init(_ folder: URL, english: ReplyVoice) { self.folder = folder }
    public func load(_ speaker: Speaker) async throws { try await Fake.work("load " + speaker.rawValue, folder) }
    public func sound(for text: String, speaker: Speaker) async throws -> [Float] { try await Fake.work(speaker.rawValue, folder); return [1] }
    public static func pieces(of text: String) -> [String] { [text] }
}
