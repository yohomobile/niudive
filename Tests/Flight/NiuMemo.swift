import Foundation

private final class TestVault: MemoTokenStore {
    var saved: MemoTokens? = MemoTokens(access: "test-access", refresh: "test-refresh", expires: .distantFuture)
    func read() -> MemoTokens? { saved }
    func write(_ tokens: MemoTokens) { saved = tokens }
    func clear() { saved = nil }
}

/// Simulate an already-authorized search arriving after the owner revokes access.
private final class MemoStub: URLProtocol, @unchecked Sendable {
    @MainActor static var pending: MemoStub?
    @MainActor static var revocationStatus = 503
    @MainActor static var unauthorized = false
    static let space = UUID()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Task { @MainActor in
            precondition(request.url?.host == "memo.example.test" && request.httpMethod == "POST")
            if request.url?.path == "/oauth/revoke" {
                respond(Self.revocationStatus)
                return
            }
            precondition(request.url?.path == "/mcp")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-access")
            if Self.unauthorized {
                respond(401)
                return
            }
            switch payload["method"] as? String {
            case "initialize": respond(200, ["protocolVersion": "2025-11-25"])
            case "notifications/initialized": respond(202)
            case "tools/call":
                let params = payload["params"] as! [String: Any]
                switch params["name"] as? String {
                case "workspace_list":
                    let space: [String: Any] = ["id": Self.space.uuidString, "name": "Lab", "slug": "lab", "isDefault": true]
                    respond(200, ["structuredContent": ["workspaces": [space]]])
                case "memory_search":
                    let args = params["arguments"] as! [String: Any]
                    precondition(args["workspace"] as? String == Self.space.uuidString.lowercased())
                    Self.pending = self
                default: fatalError("Unexpected tool")
                }
            default: fatalError("Unexpected method")
            }
        }
    }

    private lazy var payload: [String: Any] = {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
        }
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }()

    func respond(_ status: Int, _ result: [String: Any]? = nil) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let result {
            let reply: [String: Any] = ["jsonrpc": "2.0", "id": payload["id"]!, "result": result]
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: reply))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct MemoChecks {
    static let origin = URL(string: "https://memo.example.test")!

    static func checkCallback() throws {
        let flow = try MemoAuthorization(origin: origin)
        let query = URLComponents(url: flow.url, resolvingAgainstBaseURL: false)!.queryItems!
        let state = query.first { $0.name == "state" }!.value!
        precondition(query.first { $0.name == "scope" }?.value == "memory:read")
        precondition(query.first { $0.name == "code_challenge_method" }?.value == "S256")
        let valid = MemoAuthorization.callback + "?state=\(state)&iss=https://memo.example.test&code=test-code"
        let code = try flow.code(from: URL(string: valid)!)
        precondition(code == "test-code")
        for invalid in [valid + "&code=second", valid + "&state=second", valid + "#fragment",
                        valid.replacingOccurrences(of: state, with: "other-state"),
                        valid.replacingOccurrences(of: "memo.example.test", with: "other.example.test"),
                        valid.replacingOccurrences(of: "/oauth/niumemo", with: "/other")] {
            do {
                _ = try flow.code(from: URL(string: invalid)!)
                fatalError("Accepted a mismatched callback")
            } catch MemoError.authorization {}
        }
    }

    static func checkVoice() throws {
        precondition(MemoVoiceIntent.parse("请帮我记住，我出差喜欢靠窗的位置。") == .remember("我出差喜欢靠窗的位置"))
        precondition(MemoVoiceIntent.parse("Please remember that I prefer a window seat.") == .remember("I prefer a window seat"))
        precondition(MemoVoiceIntent.parse("记住") == nil)
        precondition(MemoVoiceIntent.parse("  ") == nil)
        precondition(MemoVoiceIntent.parse("What do you remember about packing?") == .search("What do you remember about packing"))
        precondition(MemoVoiceIntent.parse("记住了吗？") == .search("记住了吗"))
        precondition(MemoVoiceIntent.parse("Remembering lessons") == .search("Remembering lessons"))
        precondition(MemoVoiceIntent.query("我上次说过喜欢什么座位？").contains("靠窗"))
        precondition(MemoVoiceIntent.query("我的咖啡怎么点？").contains("coffee"))
        precondition(MemoVoiceIntent.query("What is my project number?") == "project number")
        precondition(MemoVoiceIntent.query("What do you remember?").isEmpty)
        let example = MemoEntry(id: UUID(), title: "Demo coffee order / 咖啡", content: "Hot oat latte. 示例咖啡：热燕麦拿铁。", stale: true, disputed: true)
        let english = MemoVoiceIntent.reply([example], question: "Coffee?")
        let chinese = MemoVoiceIntent.reply([example], question: "咖啡")
        precondition(english.contains("Hot oat latte") && !english.contains("示例") && english.contains("disputed"))
        precondition(chinese.contains("拿铁") && chinese.contains("过时") && chinese.contains("争议") && !chinese.contains("Hot"))
        let voice = try MemoAuthorization(origin: origin, allowWriting: true)
        let items = URLComponents(url: voice.url, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(items.first { $0.name == "client_id" }?.value == "niudive-ios-voice-beta")
        precondition(items.first { $0.name == "scope" }?.value == "memory:read memory:propose")
        print("PASS voice questions, explicit drafts, bilingual speech, advisory labels and optional consent")
    }

    @MainActor static func main() async throws {
        try checkCallback()
        try checkVoice()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MemoStub.self]
        let store = TestVault()
        let client = NiuMemoClient(origin: origin, store: store, configuration: config) { _ in
            fatalError("Restoring a grant must not start an interactive login")
        }
        let workspace = try await client.restore()!.first!
        let other = MemoWorkspace(id: UUID(), name: "Other", slug: "other", isDefault: true)
        precondition(client.reviewURL?.path == "/approvals")
        precondition(client.preferredWorkspace(in: [workspace]) == workspace)
        precondition(client.preferredWorkspace(in: [workspace, other]) == nil)
        try client.selectWorkspace(workspace)
        precondition(client.preferredWorkspace(in: [other, workspace]) == workspace)
        precondition(client.preferredWorkspace(in: [other, other]) == nil)
        precondition(!client.canWrite)
        do {
            _ = try await client.propose(title: "Example", content: "Example", in: workspace)
            fatalError("Read-only clients cannot submit drafts")
        } catch MemoError.authorization {}
        let upgrade = NiuMemoClient(origin: origin, store: store, configuration: config) { _ in throw CancellationError() }
        do {
            _ = try await upgrade.connect(allowWriting: true)
            fatalError("Cancelled authorization must not succeed")
        } catch is CancellationError {}
        precondition(upgrade.connected && !upgrade.canWrite && store.saved?.selectedWorkspaceID == workspace.id)
        do {
            try await client.revoke()
            fatalError("Reported success before server confirmed revocation")
        } catch MemoError.revokeFailed {}
        precondition(client.connected && store.saved != nil)
        let search = Task { try await client.search("example", in: workspace) }
        for _ in 0..<200 where MemoStub.pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        guard let pending = MemoStub.pending else { fatalError("Search never started") }
        MemoStub.revocationStatus = 200
        try await client.revoke()
        pending.respond(200, ["structuredContent": ["memories": []]])
        do {
            _ = try await search.value
            fatalError("Returned a response from a revoked connection")
        } catch is CancellationError {}
        precondition(!client.connected && store.saved == nil)
        store.saved = TestVault().saved
        _ = try await client.restore()
        MemoStub.unauthorized = true
        do {
            _ = try await client.search("example", in: workspace)
            fatalError("Remote revocation should end access")
        } catch MemoError.disconnected {}
        precondition(!client.connected && store.saved == nil)
        print("PASS NiuMemo OAuth callback validation, revoke retry, late response and remote revocation")
    }
}
