#if !targetEnvironment(simulator)
#error("Never build the NiuMemo UI double on a device")
#endif
import SwiftUI

struct MemoWorkspace: Identifiable, Hashable {
    let id = UUID()
    let name, slug: String
    let isDefault: Bool
}

struct MemoEntry: Identifiable, Hashable {
    let id = UUID()
    let title, content: String
    let stale, disputed: Bool
    var kind: String?, state: String?, key: String?, updatedAt: String?, version: Int?
    var isPersonal: Bool { kind != nil }
}

struct MemoSearchFilter {
    var focus: [String] = []
    var from: String?
    var to: String?
    var kind: String = "all"
    var personalOnly = false
    var key: String?
    var historyId: UUID?
    var fields: [String: Any] {
        var data: [String: Any] = ["kind": kind]
        if personalOnly { data["personalOnly"] = true }
        if !focus.isEmpty { data["focus"] = Array(focus.prefix(8)) }
        if let from { data["from"] = from }
        if let to { data["to"] = to }
        if let key { data["key"] = key }
        if let historyId { data["historyId"] = historyId.uuidString.lowercased() }
        return data
    }
}

struct MemoPersonalEdit {
    var kind: String
    var key: String
    var title: String
    var content: String
    var state: String?
    var replacing: MemoEntry?
    var removing = false
    static func canonical(_ key: String) -> String { key.lowercased() }
}

struct MemoPageResult {
    let memories: [MemoEntry]
    var nextCursor: String?
    var total: Int?
}

enum MemoProposalReceipt { case pending, duplicate, needsReview }
enum MemoVoiceIntent {
    case search(String), remember(String)
    static func sensitive(_ text: String) -> Bool { text.localizedCaseInsensitiveContains("password") }
}

struct MemoVoiceControls: View {
    let autoStart: Bool
    let onIntent: (MemoVoiceIntent) -> Void
    @State private var started = false

    var body: some View {
        Button("Voice", systemImage: "mic", action: dictate)
            .accessibilityIdentifier("memo.voice.fixture")
            .task {
                guard autoStart, !started else { return }
                started = true
                dictate()
            }
    }

    private func dictate() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--test-memo-sensitive") {
            onIntent(.remember("My password is a synthetic fixture."))
        } else if args.contains("--test-memo-remember") {
            onIntent(.remember("The synthetic flight boards at noon on January 15, 2027."))
        } else {
            onIntent(.search("Where is my test itinerary?"))
        }
    }
}

@MainActor enum MemoSpeech {
    static func stop() {}
    static func say(_ text: String) {}
    static func sayMatches(_ found: [MemoEntry], question: String) {}
}

@MainActor final class NiuMemoClient {
    static let shared = NiuMemoClient()
    private(set) var connected = false
    private(set) var canWrite = false
    private(set) var callWorkspaceID: UUID?
    private(set) var sharePreferences = false
    private(set) var pendingCallDraft: String?
    var lastTurnDiagnostic: String?
    var localChoices = false
    var canPersonal = false
    let reviewURL = URL(string: "https://example.test/approvals")
    private var selected: UUID?
    private let workspaces = [
        MemoWorkspace(name: "Lab", slug: "lab", isDefault: true),
        MemoWorkspace(name: "Sandbox", slug: "sandbox", isDefault: false),
    ]
    private let memory = MemoEntry(title: "Simulated travel note", content: "A synthetic itinerary for UI checks.", stale: false, disputed: false)

    private var granted: [MemoWorkspace] {
        ProcessInfo.processInfo.arguments.contains("--test-memo-single") ? Array(workspaces.prefix(1)) : workspaces
    }

    func restore() async throws -> [MemoWorkspace]? { connected ? granted : nil }

    func connect(allowWriting: Bool = false, personal: Bool = false) async throws -> [MemoWorkspace] {
        if !connected || (allowWriting && !canWrite) { clearCallMemory() }
        connected = true
        canWrite = allowWriting
        canPersonal = personal
        return granted
    }

    func revoke() async throws {
        connected = false
        canWrite = false
        selected = nil
        clearCallMemory()
    }

    func preferredWorkspace(in workspaces: [MemoWorkspace]) -> MemoWorkspace? {
        workspaces.count == 1 ? workspaces.first : workspaces.first { $0.id == selected }
    }

    func selectWorkspace(_ workspace: MemoWorkspace) throws {
        if selected != workspace.id { clearCallMemory() }
        selected = workspace.id
    }

    func setCallMemory(_ enabled: Bool, in workspace: MemoWorkspace, sharePreferences: Bool = false, localChoices: Bool = false) throws {
        guard connected, selected == workspace.id else { throw Failure.revoked }
        if enabled {
            if callWorkspaceID == nil, canWrite, ProcessInfo.processInfo.arguments.contains("--test-memo-call-draft") {
                pendingCallDraft = "The synthetic call draft mentions a window seat."
            }
            callWorkspaceID = workspace.id
            self.sharePreferences = sharePreferences
            self.localChoices = localChoices
        } else { clearCallMemory() }
    }

    func discardCallDraft() { pendingCallDraft = nil }

    private func clearCallMemory() {
        callWorkspaceID = nil
        sharePreferences = false
        discardCallDraft()
    }

    func seatPreview(in workspace: MemoWorkspace) async throws -> String? { "window" }
    func searchPage(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil, cursor: String? = nil) async throws -> MemoPageResult {
        MemoPageResult(memories: try await search(query, in: workspace))
    }
    func commitConfirmed(_ change: MemoPersonalEdit, in workspace: MemoWorkspace) async throws -> Bool { false }
    func search(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil) async throws -> [MemoEntry] {
        if query == "revoked" { connected = false; throw Failure.revoked }
        guard connected else { throw Failure.revoked }
        return workspace.id == workspaces.first?.id && (query == "trip" || query.isEmpty) ? [memory] : []
    }

    func recall(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil) async throws -> [MemoEntry] {
        try await search(query == "Where is my test itinerary?" ? "trip" : query, in: workspace)
    }

    func get(_ id: UUID, in workspace: MemoWorkspace) async throws -> MemoEntry {
        guard connected else { throw Failure.revoked }
        guard id == memory.id, workspace.id == workspaces.first?.id else { throw Failure.missing }
        return memory
    }

    func propose(title: String, content: String, in workspace: MemoWorkspace) async throws -> MemoProposalReceipt {
        guard connected, canWrite, workspace.id == workspaces.first?.id else { throw Failure.revoked }
        return .pending
    }

    private enum Failure: LocalizedError {
        case revoked, missing
        var errorDescription: String? {
            switch self {
            case .revoked: "NiuMemo access was revoked. Connect again to continue."
            case .missing: "This memory is unavailable."
            }
        }
    }
}
