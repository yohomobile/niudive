import Foundation

private final class OfflineMemoStore: MemoTokenStore {
    var tokens: MemoTokens? = MemoTokens(access: "fixture", refresh: "fixture", expires: .distantFuture,
                                           voiceClient: true, proposals: false)
    func read() -> MemoTokens? { tokens }
    func write(_ tokens: MemoTokens) { self.tokens = tokens }
    func clear() { tokens = nil }
}

/// Reproduce the paging boundary with the real client and the same synthetic
/// records as the server regression. The double applies focus BEFORE limit.
private final class RecallFixture: URLProtocol, @unchecked Sendable {
    static let space = MemoWorkspace(id: UUID(), name: "QA", slug: "qa", isDefault: true)
    static let longBody = String(repeating: "请整理合成资料。\n", count: 44) + "东京青庭旅馆，房费 418.50 美元。"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "fixture.example.test", url.path == "/mcp" else {
            preconditionFailure("All traffic must remain in the fixture")
        }
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                precondition(count >= 0)
                if count == 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        let rpc = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        var result: [String: Any]?
        switch rpc["method"] as? String {
        case "initialize":
            result = ["protocolVersion": "2025-11-25"]
        case "notifications/initialized":
            break
        case "tools/call":
            let parameters = rpc["params"] as! [String: Any]
            let space = Self.space
            switch parameters["name"] as? String {
            case "workspace_list":
                result = ["structuredContent": ["workspaces": [[
                    "id": space.id.uuidString, "name": space.name, "slug": space.slug, "isDefault": true
                ]]]]
            case "memory_search":
                let args = parameters["arguments"] as! [String: Any]
                precondition(args["workspace"] as? String == space.id.uuidString.lowercased())
                precondition(args["limit"] as? Int == 20)
                let filter = args["voice"] as! [String: Any]
                let focus = filter["focus"] as! [String]
                precondition(Set(focus) == Set(["东京", "東京", "tokyo"]))
                let query = args["query"] as! String
                precondition(query.contains("旅馆") && query.contains("价格"))
                let records = (1...25).map { ("上海酒店价格 \($0)", "上海酒店住宿，每晚 239 美元。") }
                    + [("四月出差报销", Self.longBody)]
                let hits = records.filter { title, content in
                    focus.contains(where: (title + content).contains)
                }.prefix(20).map { title, content in
                    ["id": UUID().uuidString, "title": title, "content": content,
                     "stale": false, "disputed": false] as [String: Any]
                }
                result = ["structuredContent": ["memories": hits]]
            default:
                preconditionFailure("Unexpected API action")
            }
        default: preconditionFailure("Unexpected method")
        }
        let response = HTTPURLResponse(url: url, statusCode: result == nil ? 202 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let result {
            let envelope = ["jsonrpc": "2.0", "id": rpc["id"]!, "result": result] as [String: Any]
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: envelope))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main @MainActor private struct MemoIntentChecks {
    private typealias Intent = MemoVoiceIntent

    static func main() async throws {
        for (words, note) in [("记住我的狗叫大米", "我的狗叫大米"), ("NiuMemo，记一下周五去公园", "周五去公园"), ("Please remember that my tea is plain", "my tea is plain")] {
            precondition(Intent.remembers(words) && Intent.note(words) == note, words)
        }
        for words in ["记住我的狗可能叫大米", "记住我喜欢靠窗然后打开微信", "Remember my dog's name?"] { precondition(Intent.remembers(words) && Intent.note(words) == nil, words) }
        for words in ["打开备忘录", "你还记得我的狗叫什么吗", "记住了吗", "继续上个月的蓝鲸项目", "NiuMemo 里有什么？"] { precondition(!Intent.remembers(words), words) }
        precondition(Intent.focus("蓝鲸 项目 承诺") == ["蓝鲸"])
        precondition(Intent.focus("昨天 项目").isEmpty && Intent.focus("项目 承诺").isEmpty)
        precondition(Intent.focus("我上次的API key").isEmpty)
        precondition(Intent.sensitive("我的API key是什么"))
        precondition(Intent.sensitive(String(repeating: "读", count: 281)))
        precondition(Intent.query("NiuMemo，请读我保存的密码").isEmpty)
        let note = MemoEntry(id: UUID(), title: "报销", content: RecallFixture.longBody, stale: false, disputed: false)
        let unsafe = MemoEntry(id: UUID(), title: "Hidden", content: note.content + "\nmy password", stale: false, disputed: false)
        precondition(Intent.safeForPlayback(note) && !Intent.safeForPlayback(unsafe))
        // A secret hides itself, not the rest of the page it is on.
        let secret = MemoEntry(id: UUID(), title: "Hidden", content: "my password is fixture-word-1", stale: false, disputed: false)
        precondition(Intent.recentTitles([unsafe, note]) == ["Hidden", "报销"] && Intent.recentTitles([secret, note]) == ["报销"])

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecallFixture.self]
        let client = NiuMemoClient(origin: URL(string: "https://fixture.example.test"),
                                   store: OfflineMemoStore(), configuration: config) { _ in
            preconditionFailure("Unexpected sign-in")
        }
        _ = try client.loadCallSetting()
        try client.selectWorkspace(RecallFixture.space)
        let fromHome = try await client.recall("东京 酒店 价格", in: RecallFixture.space, voice: MemoSearchFilter())
        precondition(fromHome.count == 1 && fromHome.first?.title == "四月出差报销")
        print("PASS what counts as a note to keep, scoped search before paging, long notes and privacy")
    }
}
