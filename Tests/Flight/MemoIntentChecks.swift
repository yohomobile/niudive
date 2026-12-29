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
        for text in ["NiuMemo", "Niu Memo，能读到吗？", "牛米莫连接好了吗？",
                     "你能讀到我連接的牛memo裡面的記憶嗎？", "你能读取到我的长期记忆吗",
                     "你现在可以读到我连接的记忆内容吗？", "Is my New Memo connected?",
                     "这次会话有 NiuMemo MCP 工具吗？", "你有 Niu Memo MCP 工具吗？", "Do you have the NiuMemo MCP tool?"] {
            precondition(Intent.route(text) == .status, text)
        }
        for text in ["给我看看我都有些什么记忆", "读一下所有的记忆", "可以帮我念一下牛米莫里面存的全部记忆吗",
                     "Niu Memo 里有什么？", "Niu Memo 的记忆有哪些？", "我的 NiuMemo 里面有什么记忆？",
                     "读取我连接的NiuMemo记忆库", "你能读一下我记忆里面的所有内容吗",
                     "Show me the memories I have in NiuMemo", "What have I saved in Niu Memo?"] {
            precondition(Intent.route(text) == .recent, text)
        }
        precondition(Intent.route("我最近在忙什么？") == .lookup("工作"))
        precondition(Intent.route("这周我都在跟进哪些项目？") == .lookup("项目"))
        precondition(Intent.route("提醒我上周承诺的事情") == .lookup("承诺"))
        precondition(Intent.route("我之前告诉过你我的猫叫什么？") == .lookup("猫"))
        precondition(Intent.route("我最喜欢喝什么咖啡") == .lookup("咖啡"))
        precondition(Intent.route("帮我像上次一样订酒店") == .preference("酒店"))
        // The place decides which hotel is meant, so it must reach the search.
        for words in ["帮我看看上次去东京住的酒店，下周六还有没有房", "帮我订上次东京那家酒店，下周六"] {
            guard case .preference(let query)? = Intent.route(words) else { preconditionFailure(words) }
            precondition(query.contains("酒店") && query.contains("东京") && MemoPersonal.filter(words, query: query).focus.contains("tokyo"), query)
        }
        precondition(Intent.route("继续上个月的蓝鲸项目") == .preference("蓝鲸 项目"))
        precondition(Intent.route("总结我对蓝鲸项目过去一年的所有承诺") == .lookup("蓝鲸 项目 承诺"))
        precondition(Intent.focus("蓝鲸 项目 承诺") == ["蓝鲸"])
        precondition(Intent.focus("昨天 项目").isEmpty && Intent.focus("项目 承诺").isEmpty)
        precondition(Intent.focus("我上次的API key").isEmpty)
        precondition(Intent.sensitive("我的API key是什么"))
        precondition(Intent.sensitive(String(repeating: "读", count: 281)))
        precondition(Intent.query("NiuMemo，请读我保存的密码").isEmpty)
        for text in ["打开蓝鲸项目进度", "打开相册里的回忆", "帮我搜昨天曼联的比赛", "Open the notes app",
                     "What is a project?", "你在忙什么？", "你最近在忙什么？", "这是什么项目？"] {
            precondition(Intent.route(text) == nil && !Intent.isMemoryRequest(text), text)
        }

        let note = MemoEntry(id: UUID(), title: "报销", content: RecallFixture.longBody, stale: false, disputed: false)
        let unsafe = MemoEntry(id: UUID(), title: "Hidden", content: note.content + "\nmy password", stale: false, disputed: false)
        let unknown = MemoEntry(id: UUID(), title: "项目", content: "操作", stale: false, disputed: false, state: "unknown")
        precondition(Intent.safeForPlayback(note) && !Intent.safeForPlayback(unsafe))
        // A secret hides itself, not the rest of the page it is on.
        let secret = MemoEntry(id: UUID(), title: "Hidden", content: "my password is fixture-word-1", stale: false, disputed: false)
        precondition(Intent.recentTitles([unsafe, note]) == ["Hidden", "报销"] && Intent.recentTitles([secret, note]) == ["报销"])
        precondition(!Intent.reply([unsafe], question: "报销").contains("password"))
        precondition(!Intent.reply([secret], question: "Hidden").contains("fixture-word-1"))
        precondition(Intent.reply([unknown], question: "什么项目").contains("未知"))

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecallFixture.self]
        let client = NiuMemoClient(origin: URL(string: "https://fixture.example.test"),
                                   store: OfflineMemoStore(), configuration: config) { _ in
            preconditionFailure("Unexpected sign-in")
        }
        _ = try client.loadCallSetting()
        try client.selectWorkspace(RecallFixture.space)
        try client.setCallMemory(true, in: RecallFixture.space)
        let conversation = MemoConversation(client: client)
        let answer = await conversation.respond(to: "查一下记忆里的东京酒店价格")
        precondition(answer?.speech.contains("418.50") == true && answer?.speech.contains("239") == false)
        precondition(answer?.continueTask == false && conversation.status == .matched(1))
        let fromHome = try await client.recall("东京 酒店 价格", in: RecallFixture.space, voice: MemoSearchFilter())
        precondition(fromHome.count == 1 && fromHome.first?.title == "四月出差报销")
        print("PASS NiuMemo speech variants, status, scoped recall before paging, long notes and privacy")

        // A loose offline regression ceiling allows for parallel make jobs.
        // This is local planning only, excluding audio, network and playback.
        let commands = ["打开计算器算一下四十七乘以二十九", "去 Safari 看一下今天东京的天气", "把媒体音量调小一点",
                        "Open Calculator and multiply 47 by 29.", "Show me today's weather in Tokyo.", "Turn the media volume down a little."]
        var samples: [UInt64] = []
        for i in 0..<110 {
            for command in commands {
                let start = DispatchTime.now().uptimeNanoseconds
                let planned = conversation.plan(command)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                precondition(planned == nil, command)
                if i >= 10 { samples.append(elapsed) }
            }
        }
        let p95 = samples.sorted()[samples.count * 95 / 100 - 1]
        precondition(p95 < 3_000_000, "Unexpected slow ordinary command routing")
        print("PASS offline ordinary planning P95 \(Double(p95) / 1_000_000) ms over \(samples.count) samples")
    }
}
