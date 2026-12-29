import Foundation

struct MemoWorkspace {
    let id = UUID()
    var isSolo: Bool?
}

struct MemoEntry: Decodable {
    var id = UUID()
    let title: String
    var content: String
    var category: String?
    var kind: String?, key: String?, state: String?, updatedAt: String?, version: Int?
    var isPersonal: Bool { kind != nil && key != nil }
    var stale = false, disputed = false
}

/// Network requests are replaced by a fixture. A held request deliberately
/// finishes even when canceled to exercise the real gates above the transport.
@MainActor final class NiuMemoClient {
    var workspace = MemoWorkspace()
    var callID: UUID? = UUID()
    let shelf = MemoShelf()
    var callWorkspaceID: UUID? { workspace.id }
    var pendingCallDraft: String?
    var canWrite = false
    var canPersonal = false
    private(set) var applied = [MemoPersonalEdit]()
    func commitConfirmed(_ change: MemoPersonalEdit, in workspace: MemoWorkspace) async throws -> Bool {
        precondition(canPersonal && workspace.id == self.workspace.id)
        applied.append(change)
        return true
    }
    func searchPage(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil,
                    cursor: String? = nil) async throws -> MemoPageResult {
        cursors.append(cursor)
        return MemoPageResult(memories: try await search(query, in: workspace, voice: voice), nextCursor: cursors.count < pages ? "next" : nil)
    }
    var rows: [MemoEntry]
    var pages = 1
    private(set) var cursors = [String?]()
    var holdNext = false
    private(set) var searches: [String] = []
    private(set) var pending: CheckedContinuation<[MemoEntry], Never>?

    init(rows: [MemoEntry]) {
        self.rows = rows
    }

    func loadCallSetting() throws -> UUID? { callID }
    var member = true
    func restore() async throws -> [MemoWorkspace]? { member ? [workspace] : [] }
    func propose(title: String, content: String, in workspace: MemoWorkspace, requireSolo: Bool = false) async throws -> MemoProposalReceipt {
        precondition(canWrite && requireSolo && workspace.isSolo == true && workspace.id == callWorkspaceID)
        rows.insert(MemoEntry(title: title, content: content), at: 0)
        return .saved
    }
    func stageCallDraft(_ words: String, for consent: UUID) -> Bool { false }

    func search(_ words: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil) async throws -> [MemoEntry] {
        precondition(workspace.id == self.workspace.id)
        searches.append(words)
        let found: [MemoEntry]
        if holdNext {
            holdNext = false
            found = await withCheckedContinuation { pending = $0 }
        } else {
            found = rows
        }
        return found
    }

    func release() {
        let completion = pending
        pending = nil
        completion?.resume(returning: rows)
    }
}
