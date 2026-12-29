import Foundation

struct MemoWorkspace: Decodable, Identifiable, Hashable {
    let id: UUID
    let name: String
    let slug: String
    let isDefault: Bool
    var isSolo: Bool?
}

struct MemoEntry: Decodable, Identifiable, Hashable {
    let id: UUID
    let title: String
    var content: String
    let stale: Bool
    let disputed: Bool
    var version: Int?
    var category: String?
    var kind: String?
    var key: String?
    var state: String?
    var updatedAt: String?

    var isPersonal: Bool { kind != nil && key != nil && version != nil }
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

    static func canonical(_ key: String) -> String {
        key.precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

struct MemoPageResult: Decodable {
    let memories: [MemoEntry]
    var nextCursor: String?
    var total: Int?
}

enum MemoProposalReceipt { case saved, pending, duplicate, needsReview, soloRequired }

enum MemoError: LocalizedError {
    case authorization, disconnected, storage, unavailable, invalidReply, revokeFailed

    var errorDescription: String? {
        switch self {
        case .authorization: "Couldn’t confirm your NiuMemo sign-in. Try connecting again."
        case .disconnected: "NiuMemo access has ended. Connect again to search."
        case .storage: "Couldn’t access your NiuMemo sign-in. Unlock your iPhone and try again."
        case .unavailable: "Couldn’t reach NiuMemo. Check your connection and try again."
        case .invalidReply: "NiuMemo couldn’t complete this request. Try again."
        case .revokeFailed: "Couldn’t confirm revocation. Retry or revoke NiuDive in NiuMemo Connections."
        }
    }
}

private final class MemoRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The voice grant allows new notes under the selected workspace’s save policy.
@MainActor final class NiuMemoClient {
    private let origin: URL?
    private let store: any MemoTokenStore
    private let browser: @MainActor (URL) async throws -> URL
    private let http: URLSession
    private var tokens: MemoTokens?
    private var refreshing: Task<MemoTokens, Error>?
    private var connecting = false
    private var revoking = false
    private var generation = 0
    var connected: Bool { tokens != nil }
    var reviewURL: URL? { origin?.appendingPathComponent("approvals") }
    var canWrite: Bool { tokens?.voiceClient == true && tokens?.proposals == true }

    var canPersonal: Bool { tokens?.personalClient == true && tokens?.personal == true }
    var localChoices: Bool { callID != nil && tokens?.localChoices == true }
    private var callDraft: (id: UUID, expiry: TimeInterval, text: String)?

    // Read the local consent without starting a browser or a network request.
    func loadCallSetting() throws -> UUID? {
        guard !revoking, !connecting else { return nil }
        if tokens == nil { tokens = try store.read() }
        return callID
    }

    var callID: UUID? {
        guard !revoking, !connecting, tokens?.selectedWorkspaceID != nil else { return nil }
        return tokens?.callMemoryID
    }
    var lastResult: (UUID, String)?
    var lastTurnDiagnostic: String? {
        guard let callID, lastResult?.0 == callID else { return nil }
        return lastResult?.1
    }
    var callWorkspaceID: UUID? { callID == nil ? nil : tokens?.selectedWorkspaceID }
    var sharePreferences: Bool { callID != nil && tokens?.sharePreferences == true }

    var shareNotes: Bool { callID != nil && tokens?.shareNotes == true }

    func setCallMemory(_ enabled: Bool, in workspace: MemoWorkspace, sharePreferences: Bool = false, localChoices: Bool = false, shareNotes: Bool = false) throws {
        guard !connecting, !revoking, var saved = tokens, saved.selectedWorkspaceID == workspace.id
        else { throw MemoError.disconnected }
        if enabled == (callID != nil), self.sharePreferences == (enabled && sharePreferences), self.localChoices == (enabled && localChoices), self.shareNotes == (enabled && shareNotes) { return }
        saved.callMemoryID = enabled ? UUID() : nil
        saved.sharePreferences = enabled && sharePreferences
        saved.localChoices = enabled && localChoices
        saved.shareNotes = enabled && shareNotes
        try store.write(saved)
        if enabled, let id = saved.callMemoryID, var draft = callDraft, draft.id == callID {
            draft.id = id
            callDraft = draft
        } else { callDraft = nil }
        tokens = saved
    }

    // A single unsent draft, in RAM only. Never transfer it to a different grant.
    var pendingCallDraft: String? {
        guard let draft = callDraft, draft.id == callID, canWrite,
              draft.expiry > ProcessInfo.processInfo.systemUptime else { return nil }
        return draft.text
    }
    func stageCallDraft(_ text: String, for id: UUID) -> Bool {
        guard callID == id, canWrite, pendingCallDraft == nil else { return false }
        callDraft = (id, ProcessInfo.processInfo.systemUptime + 900, text)
        return true
    }
    func discardCallDraft() { callDraft = nil }

    func preferredWorkspace(in spaces: [MemoWorkspace]) -> MemoWorkspace? {
        if spaces.count == 1 { return spaces.first }
        return spaces.first { $0.id == tokens?.selectedWorkspaceID }
    }

    func selectWorkspace(_ workspace: MemoWorkspace) throws {
        guard !revoking, !connecting, var saved = tokens else { throw MemoError.disconnected }
        guard saved.selectedWorkspaceID != workspace.id else { return }
        saved.selectedWorkspaceID = workspace.id
        saved.callMemoryID = nil
        saved.sharePreferences = nil
        saved.localChoices = nil
        saved.shareNotes = nil
        try store.write(saved)
        callDraft = nil
        tokens = saved
    }

    init(origin: URL?, store: any MemoTokenStore, configuration: URLSessionConfiguration = .ephemeral,
         browser: @escaping @MainActor (URL) async throws -> URL) {
        self.origin = origin
        self.store = store
        self.browser = browser
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        http = URLSession(configuration: configuration, delegate: MemoRedirectPolicy(), delegateQueue: nil)
    }

    deinit { http.invalidateAndCancel() }

    func restore() async throws -> [MemoWorkspace]? {
        guard !connecting, !revoking else { throw CancellationError() }
        if tokens == nil { tokens = try store.read() }
        guard tokens != nil else { return nil }
        return try await workspaces()
    }

    func connect(allowWriting: Bool = false, personal: Bool = false) async throws -> [MemoWorkspace] {
        guard !connecting, !revoking else { throw CancellationError() }
        if (!allowWriting || canWrite) && (!personal || canPersonal) {
            if let saved = try await restore() { return saved }
        }
        if tokens == nil { tokens = try store.read() }
        if let refreshing { _ = try await refreshing.value }
        guard let origin else { throw MemoError.unavailable }
        connecting = true
        defer { connecting = false }
        let request = try MemoAuthorization(origin: origin, allowWriting: allowWriting || canWrite, personal: personal || canPersonal)
        let response = try await browser(request.url)
        try Task.checkCancellation()
        let code = try request.code(from: response)
        var issued = try await exchange([
            "grant_type": "authorization_code", "code": code,
            "redirect_uri": MemoAuthorization.callback, "code_verifier": request.verifier
        ], clientID: request.client)
        if let previous = tokens {
            // The owner can cancel an upgrade without losing the existing connection.
            // Never leave an old grant behind after switching clients.
            do { try await revokeGrant(previous) }
            catch {
                try? await revokeGrant(issued)
                throw MemoError.revokeFailed
            }
            generation += 1
            issued.selectedWorkspaceID = previous.selectedWorkspaceID
            callDraft = nil
        }
        try await save(issued)
        return try await workspaces()
    }

    /// Revoke the whole grant on the server before forgetting how to retry.
    func revoke() async throws {
        guard !revoking, !connecting else { throw CancellationError() }
        revoking = true
        generation += 1
        defer { revoking = false }
        if let refreshing { _ = await refreshing.result }
        if tokens == nil { tokens = try store.read() }
        guard let saved = tokens else { return }
        do {
            try await revokeGrant(saved)
        } catch {
            throw MemoError.revokeFailed
        }
        try forget()
    }

    private func revokeGrant(_ saved: MemoTokens) async throws {
        _ = try await form("oauth/revoke", ["token": saved.refresh, "token_type_hint": "refresh_token"], clientID: saved.clientID)
    }

    private func forget() throws {
        generation += 1
        tokens = nil
        callDraft = nil
        try store.clear()
    }

    private func save(_ issued: MemoTokens) async throws {
        do {
            try store.write(issued)
            tokens = issued
        } catch {
            // A rotated refresh token cannot be used twice. Retire the grant on storage failure.
            try? await revokeGrant(issued)
            try? forget()
            throw MemoError.storage
        }
    }

    private func currentTokens() async throws -> MemoTokens {
        guard !revoking, let saved = tokens else { throw MemoError.disconnected }
        if let refreshing { return try await refreshing.value }
        guard saved.expires.timeIntervalSinceNow < 60 else { return saved }
        // The server revokes a grant on refresh-token replay. All readers await one rotation.
        let rotation = Task {
            defer { refreshing = nil }
            do {
                var next = try await exchange(["grant_type": "refresh_token", "refresh_token": saved.refresh],
                                              clientID: saved.clientID)
                next.selectedWorkspaceID = tokens?.selectedWorkspaceID
                next.callMemoryID = tokens?.callMemoryID
                next.sharePreferences = tokens?.sharePreferences
                next.localChoices = tokens?.localChoices
                next.shareNotes = tokens?.shareNotes
                try await save(next)
                return next
            } catch MemoError.disconnected {
                try forget()
                throw MemoError.disconnected
            }
        }
        refreshing = rotation
        return try await rotation.value
    }

    private struct Issued: Decodable {
        let access_token, refresh_token, token_type, scope, client_id: String
        let expires_in: Int
    }

    private func exchange(_ fields: [String: String], clientID: String) async throws -> MemoTokens {
        guard let origin else { throw MemoError.unavailable }
        var body = fields
        body["resource"] = origin.appendingPathComponent("mcp").absoluteString
        let data = try await form("oauth/token", body, clientID: clientID)
        guard let issued = try? JSONDecoder().decode(Issued.self, from: data),
              issued.client_id == clientID,
              issued.token_type.lowercased() == "bearer", !issued.access_token.isEmpty,
              !issued.refresh_token.isEmpty, issued.expires_in > 0 else { throw MemoError.authorization }
        let scopes = Set(issued.scope.components(separatedBy: " "))
        let personal = clientID == MemoAuthorization.personalClientID
        let voice = clientID == MemoAuthorization.voiceClientID || personal
        var allowed = Set([MemoAuthorization.scope])
        if voice { allowed.insert(MemoAuthorization.proposalScope) }
        if personal { allowed.insert(MemoAuthorization.personalScope) }
        guard scopes.contains(MemoAuthorization.scope), scopes.isSubset(of: allowed)
        else { throw MemoError.authorization }
        return MemoTokens(access: issued.access_token, refresh: issued.refresh_token,
                          expires: Date().addingTimeInterval(TimeInterval(issued.expires_in)),
                          voiceClient: voice, proposals: scopes.contains(MemoAuthorization.proposalScope),
                          personalClient: personal, personal: scopes.contains(MemoAuthorization.personalScope))
    }

    private func form(_ path: String, _ fields: [String: String], clientID: String) async throws -> Data {
        guard let origin else { throw MemoError.unavailable }
        var request = URLRequest(url: origin.appendingPathComponent(path), timeoutInterval: 18)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) } +
            [URLQueryItem(name: "client_id", value: clientID)]
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, status) = try await send(request)
        if fields["grant_type"] == "refresh_token", status == 400 || status == 401,
           let error = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           error["error"] as? String == "invalid_grant" {
            throw MemoError.disconnected
        }
        guard status == 200 else { throw MemoError.authorization }
        return data
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await http.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw MemoError.unavailable }
            return (data, response.statusCode)
        } catch {
            try Task.checkCancellation()
            throw MemoError.unavailable
        }
    }

    private static let version = "2025-11-25"

    private func rpc(_ method: String, _ params: [String: Any], notification: Bool = false) async throws -> Data {
        guard let origin else { throw MemoError.unavailable }
        let current = generation
        let selected = tokens?.selectedWorkspaceID
        let consent = callID
        let session = try await currentTokens()
        try Task.checkCancellation()
        guard current == generation, !revoking else { throw CancellationError() }
        if params["name"] as? String == "memory_propose" {
            guard selected == tokens?.selectedWorkspaceID, consent == callID, canWrite, !connecting else { throw CancellationError() }
        }
        var request = URLRequest(url: origin.appendingPathComponent("mcp"), timeoutInterval: 18)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + session.access, forHTTPHeaderField: "Authorization")
        request.setValue(Self.version, forHTTPHeaderField: "MCP-Protocol-Version")
        var payload: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        let id = UUID().uuidString
        if !notification { payload["id"] = id }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, status) = try await send(request)
        try Task.checkCancellation()
        guard current == generation, tokens?.access == session.access, !revoking else { throw CancellationError() }
        if status == 401 {
            try forget()
            throw MemoError.disconnected
        }
        if notification, status == 202 { return data }
        guard status == 200,
              let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              reply["jsonrpc"] as? String == "2.0", reply["id"] as? String == id,
              reply["error"] == nil, let result = reply["result"] as? [String: Any],
              result["isError"] as? Bool != true else { throw MemoError.invalidReply }
        return try JSONSerialization.data(withJSONObject: result)
    }

    private struct ToolResult<Output: Decodable>: Decodable { let structuredContent: Output }
    private struct Spaces: Decodable { let workspaces: [MemoWorkspace] }
    private struct Detail: Decodable { let memory: MemoEntry }

    private func call<Output: Decodable>(_ name: String, _ arguments: [String: Any],
                                         as type: Output.Type) async throws -> Output {
        let data = try await rpc("tools/call", ["name": name, "arguments": arguments])
        guard let result = try? JSONDecoder().decode(ToolResult<Output>.self, from: data)
        else { throw MemoError.invalidReply }
        return result.structuredContent
    }

    private func workspaces() async throws -> [MemoWorkspace] {
        let data = try await rpc("initialize", [
            "protocolVersion": Self.version, "capabilities": [String: String](),
            "clientInfo": ["name": "NiuDive", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"]
        ])
        guard let hello = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              hello["protocolVersion"] as? String == Self.version else { throw MemoError.invalidReply }
        _ = try await rpc("notifications/initialized", [:], notification: true)
        return try await call("workspace_list", [:], as: Spaces.self).workspaces
    }

    func searchPage(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil,
                    cursor: String? = nil) async throws -> MemoPageResult {
        var args: [String: Any] = ["workspace": workspace.id.uuidString.lowercased(), "query": query, "limit": 20]
        if let voice { args["voice"] = voice.fields }
        if let cursor { args["cursor"] = cursor }
        return try await call("memory_search", args, as: MemoPageResult.self)
    }

    func search(_ query: String, in workspace: MemoWorkspace, voice: MemoSearchFilter? = nil) async throws -> [MemoEntry] {
        try await searchPage(query, in: workspace, voice: voice).memories
    }

    private struct Receipt: Decodable {
        let status: String
        var memory: MemoEntry?
    }

    // Only after an explicit, single-use confirmation for these exact fields.
    func commitConfirmed(_ change: MemoPersonalEdit, in workspace: MemoWorkspace) async throws -> Bool {
        guard canPersonal, tokens?.selectedWorkspaceID == workspace.id else { throw MemoError.authorization }
        var args: [String: Any] = ["workspace": workspace.id.uuidString.lowercased(), "confirmed": true]
        if let prior = change.replacing {
            guard prior.kind == change.kind, prior.key == change.key, let version = prior.version else { throw MemoError.invalidReply }
            args["id"] = prior.id.uuidString.lowercased()
            args["base_version"] = version
        }
        if change.removing {
            guard change.replacing != nil else { throw MemoError.invalidReply }
        } else {
            args["kind"] = change.kind
            args["key"] = change.key
            args["title"] = change.title
            args["content"] = change.content
            if let state = change.state { args["state"] = state }
        }
        let receipt = try await call(change.removing ? "personal_forget" : "personal_save", args, as: Receipt.self)
        if receipt.status == "conflict" { return false }
        if change.removing && receipt.status == "forgotten" { return true }
        guard !change.removing, receipt.status == "saved", let row = receipt.memory,
              row.kind == change.kind, row.key == MemoPersonalEdit.canonical(change.key), row.version != nil,
              change.replacing == nil || row.id == change.replacing?.id else { throw MemoError.invalidReply }
        return true
    }

    private struct Proposal: Decodable { let status: String }

    func propose(title: String, content: String, in workspace: MemoWorkspace,
                 requireSolo: Bool = false) async throws -> MemoProposalReceipt {
        guard connected else { throw MemoError.disconnected }
        guard canWrite, tokens?.selectedWorkspaceID == workspace.id else { throw MemoError.authorization }
        if requireSolo && workspace.isSolo != true { return .soloRequired }
        var args: [String: Any] = ["workspace": workspace.id.uuidString.lowercased(), "title": title,
                                   "content": content, "category": "note", "accept_direct_save": true]
        // The server rechecks membership at the write, even for a warm call.
        if requireSolo { args["require_solo"] = true }
        switch try await call("memory_propose", args, as: Proposal.self).status {
        case "created": return .saved
        case "solo_required": return .soloRequired
        case "pending": return .pending
        case "skipped_duplicate": return .duplicate
        case "resolution_required": return .needsReview
        default: throw MemoError.invalidReply
        }
    }

    func get(_ id: UUID, in workspace: MemoWorkspace) async throws -> MemoEntry {
        let args = ["workspace": workspace.id.uuidString.lowercased(), "id": id.uuidString.lowercased()]
        let entry = try await call("memory_get", args, as: Detail.self).memory
        guard entry.id == id else { throw MemoError.invalidReply }
        return entry
    }
}
