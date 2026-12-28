import Foundation

private final class ConversationVault: MemoTokenStore {
    var tokens: MemoTokens?

    init(proposals: Bool, personal: Bool = false) {
        tokens = MemoTokens(access: "offline-access", refresh: "offline-refresh", expires: .distantFuture,
                            voiceClient: true, proposals: proposals, personalClient: personal, personal: personal)
    }

    func read() -> MemoTokens? { tokens }
    func write(_ tokens: MemoTokens) { self.tokens = tokens }
    func clear() { tokens = nil }
}

private final class ConversationProvider: URLProtocol, @unchecked Sendable {
    static let origin = URL(string: "https://memo.example.test")!
    static let first = MemoWorkspace(id: UUID(), name: "First", slug: "first", isDefault: true)
    static let second = MemoWorkspace(id: UUID(), name: "Second", slug: "second", isDefault: false)

    @MainActor static var calls: [String] = []
    @MainActor static var queries: [String] = []
    @MainActor static var available = [first, second]
    @MainActor static var workspaceStatus = 200
    @MainActor static var proposalStatus = "created"
    @MainActor static var proposals: [[String: Any]] = []
    @MainActor static var nextRows: [[String: Any]] = []
    @MainActor static var holdNextSearch = false
    @MainActor static var held: ConversationProvider?
    @MainActor static var heldRows: [[String: Any]] = []

    private var requestID: String?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Task { @MainActor in dispatch() }
    }

    @MainActor private func dispatch() {
        precondition(request.url?.host == Self.origin.host && request.httpMethod == "POST")
        if request.url?.path == "/oauth/revoke" {
            Self.calls.append("revoke")
            respond(200)
            return
        }
        precondition(request.url?.path == "/mcp")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer offline-access")
        let data = request.httpBody ?? (try! request.httpBodyStream!.readConversationBody())
        let payload = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        requestID = payload["id"] as? String
        switch payload["method"] as? String {
        case "initialize":
            Self.calls.append("initialize")
            respond(200, result: ["protocolVersion": "2025-11-25"])
        case "notifications/initialized":
            respond(202)
        case "tools/call":
            let parameters = payload["params"] as! [String: Any]
            let name = parameters["name"] as! String
            Self.calls.append(name)
            switch name {
            case "workspace_list":
                guard Self.workspaceStatus == 200 else { respond(Self.workspaceStatus); return }
                let spaces = Self.available.map { workspace -> [String: Any] in
                    var row: [String: Any] = ["id": workspace.id.uuidString, "name": workspace.name,
                                              "slug": workspace.slug, "isDefault": workspace.isDefault]
                    row["isSolo"] = workspace.isSolo
                    return row
                }
                respond(200, result: ["structuredContent": ["workspaces": spaces]])
            case "memory_propose":
                let arguments = parameters["arguments"] as! [String: Any]
                precondition(arguments["workspace"] as? String == Self.first.id.uuidString.lowercased())
                precondition(arguments["accept_direct_save"] as? Bool == true)
                Self.proposals.append(arguments)
                respond(200, result: ["structuredContent": ["status": Self.proposalStatus]])
            case "memory_search":
                let arguments = parameters["arguments"] as! [String: Any]
                let workspace = arguments["workspace"] as? String
                precondition([Self.first, Self.second].contains { $0.id.uuidString.lowercased() == workspace })
                if let filter = arguments["voice"] as? [String: Any], filter["kind"] as? String == "note" {
                    precondition(filter["personalOnly"] as? Bool == true && filter["key"] as? String == "狗")
                }
                Self.queries.append(arguments["query"] as! String)
                if Self.holdNextSearch {
                    Self.holdNextSearch = false
                    Self.held = self
                    Self.heldRows = Self.nextRows
                } else {
                    returnRows(Self.nextRows)
                }
            case "personal_save", "personal_forget":
                let args = parameters["arguments"] as! [String: Any]
                precondition(args["confirmed"] as? Bool == true)
                precondition(args["workspace"] as? String == Self.first.id.uuidString.lowercased())
                let prior = Self.nextRows.first
                precondition(args["id"] as? String == prior?["id"] as? String)
                precondition(args["base_version"] as? Int == prior?["version"] as? Int)
                if name == "personal_forget" {
                    precondition(prior != nil)
                    Self.nextRows = []
                    respond(200, result: ["structuredContent": ["status": "forgotten"]])
                } else {
                    precondition(args["kind"] as? String == "note" && args["key"] as? String == "狗")
                    var row = args
                    row["id"] = (prior?["id"] as? String) ?? UUID().uuidString.lowercased()
                    row["version"] = ((prior?["version"] as? Int) ?? 0) + 1
                    row["stale"] = false
                    row["disputed"] = false
                    Self.nextRows = [row]
                    respond(200, result: ["structuredContent": ["status": "saved", "memory": row]])
                }
            default:
                preconditionFailure("Unexpected provider tool in offline conversation test")
            }
        default:
            preconditionFailure("Unexpected MCP request in offline conversation test")
        }
    }

    @MainActor static func releaseSearch() {
        let request = held
        held = nil
        request?.returnRows(heldRows)
        heldRows = []
    }

    @MainActor private func returnRows(_ rows: [[String: Any]]) {
        respond(200, result: ["structuredContent": ["memories": rows]])
    }

    @MainActor private func respond(_ status: Int, result: [String: Any]? = nil) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let result {
            let envelope: [String: Any] = ["jsonrpc": "2.0", "id": requestID!, "result": result]
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: envelope))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

private extension InputStream {
    func readConversationBody() throws -> Data {
        open()
        defer { close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while hasBytesAvailable {
            let count = read(&buffer, maxLength: buffer.count)
            if count < 0 { throw streamError ?? CocoaError(.fileReadUnknown) }
            if count == 0 { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

@main @MainActor struct MemoConversationChecks {
    private static let first = ConversationProvider.first
    private static let second = ConversationProvider.second

    private static func entry(_ title: String, _ content: String, stale: Bool = false,
                              disputed: Bool = false) -> [String: Any] {
        ["id": UUID().uuidString, "title": title, "content": content, "stale": stale, "disputed": disputed]
    }

    private static func client(proposals: Bool = true, personal: Bool = false) throws -> NiuMemoClient {
        ConversationProvider.calls = []
        ConversationProvider.queries = []
        ConversationProvider.available = [first, second]
        ConversationProvider.workspaceStatus = 200
        ConversationProvider.proposalStatus = "created"
        ConversationProvider.proposals = []
        ConversationProvider.nextRows = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConversationProvider.self]
        let client = NiuMemoClient(origin: ConversationProvider.origin,
                                   store: ConversationVault(proposals: proposals, personal: personal), configuration: config) { _ in
            preconditionFailure("Offline conversation must not open the authorization browser")
        }
        _ = try client.loadCallSetting()
        try client.selectWorkspace(first)
        return client
    }

    private static func waitForSearch() async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ConversationProvider.held == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(ConversationProvider.held != nil, "Expected an in-flight provider search")
    }

    /// Turning it on reads the notes for the next call. Checks count from there.
    private static func allow(_ client: NiuMemoClient, in space: MemoWorkspace) async throws {
        try client.setCallMemory(true, in: space)
        await client.shelf.refresh(client)?.value
        ConversationProvider.calls = []
        ConversationProvider.queries = []
    }

    private static func permissionsAndDrafts() async throws {
        let readOnly = try client(proposals: false)
        let disabled = MemoConversation(client: readOnly)
        let without = await disabled.keep("Remember that my tea is plain")
        precondition(!disabled.enabled && without == nil && disabled.status == .off && disabled.words.isEmpty)
        precondition(ConversationProvider.calls.isEmpty)
        do {
            try readOnly.setCallMemory(true, in: second)
            preconditionFailure("Call memory requires an explicitly selected workspace")
        } catch MemoError.disconnected {}
        ConversationProvider.nextRows = [entry("Tea", "Plain tea at the synthetic cafe")]
        try await allow(readOnly, in: first)
        precondition(!disabled.enabled && disabled.words.isEmpty, "An open call does not gain permission retroactively")
        let readCall = MemoConversation(client: readOnly)
        precondition(readCall.words.contains("synthetic cafe") && !readCall.words.contains("确认保存"))
        let refused = await readCall.keep("Remember that my tea is plain")
        precondition(refused?.contains("Not saved") == true && readCall.status == .blocked && readOnly.pendingCallDraft == nil)

        let writer = try client()
        try await allow(writer, in: first)
        let call = MemoConversation(client: writer)
        let staged = await call.keep("Remember that my tea is plain")
        precondition(staged != nil && call.status == .review && writer.pendingCallDraft == "my tea is plain")
        _ = await call.keep("Remember that my tea is green")
        precondition(writer.pendingCallDraft == "my tea is plain", "A second voice turn must not replace the pending draft")
        precondition(!ConversationProvider.calls.contains("memory_propose") && !ConversationProvider.calls.contains("memory_search"))
        call.end()
        precondition(writer.pendingCallDraft == "my tea is plain")
        writer.discardCallDraft()
        precondition(writer.pendingCallDraft == nil)
    }

    private static func directSave() async throws {
        let writer = try client()
        var solo = first
        solo.isSolo = true
        ConversationProvider.available = [solo, second]
        try await allow(writer, in: first)
        let call = MemoConversation(client: writer)
        let saved = await call.keep("记住我的狗叫大米")
        precondition(saved?.contains("已保存") == true)
        precondition(call.status == .workspaceSaved && writer.pendingCallDraft == nil)
        precondition(ConversationProvider.proposals.count == 1)
        let sent = ConversationProvider.proposals[0]
        precondition(sent["require_solo"] as? Bool == true && sent["category"] as? String == "note")
        precondition(sent["content"] as? String == "我的狗叫大米")
        precondition(ConversationProvider.calls.prefix(3) == ["initialize", "workspace_list", "memory_propose"])
        // One after the other: the second doesn't undo the first.
        async let one = call.keep("记住我的猫叫阿福")
        await Task.yield()
        async let two = call.keep("记住我的鸟叫豆豆")
        let lines = await [one, two]
        precondition(lines.allSatisfy { $0?.contains("已保存") == true } && ConversationProvider.proposals.count == 3, "\(lines)")
        ConversationProvider.proposals.removeLast(2)
        for text in ["记住我的狗叫什么？", "记住我的狗不是大米", "记住我的密码是123456",
                     "记住我的狗叫大米然后打开微信", "新建记忆，我的狗可能叫大米", "Remember my dog's name?"] {
            _ = await call.keep(text)
        }
        precondition(ConversationProvider.proposals.count == 1 && writer.pendingCallDraft == nil)
        let replies: [(String, MemoCallStatus)] = [
            ("pending", .pendingApproval), ("skipped_duplicate", .duplicate), ("resolution_required", .needsReview),
            ("unexpected_status", .unavailable), ("solo_required", .review)
        ]
        for (receipt, expected) in replies {
            ConversationProvider.proposalStatus = receipt
            let before = ConversationProvider.proposals.count
            let reply = await call.keep("新建记忆，周五要去公园")
            precondition(ConversationProvider.proposals.count == before + 1)
            precondition(reply?.contains("已保存") == false)
            precondition(call.status == expected)
        }
        precondition(writer.pendingCallDraft == "周五要去公园")
        try writer.setCallMemory(false, in: first)
        let count = ConversationProvider.proposals.count
        _ = await call.keep("记住我的猫叫小米")
        precondition(ConversationProvider.proposals.count == count)
        do {
            _ = try await writer.propose(title: "Another", content: "Another", in: second)
            preconditionFailure("An unselected workspace must not receive a note")
        } catch MemoError.authorization {}
        let shared = try client()
        var team = first
        team.isSolo = false
        ConversationProvider.available = [team]
        try await allow(shared, in: team)
        let teamCall = MemoConversation(client: shared)
        _ = await teamCall.keep("记住我的狗叫大米")
        precondition(ConversationProvider.proposals.isEmpty && shared.pendingCallDraft == "我的狗叫大米")
        let guarded = try await shared.propose(title: "New", content: "Text", in: team, requireSolo: true)
        precondition(guarded == .soloRequired && ConversationProvider.proposals.isEmpty)
        let reviewed = try await shared.propose(title: "New", content: "Text", in: team)
        precondition(reviewed == .saved && ConversationProvider.proposals.count == 1)
        precondition(ConversationProvider.proposals[0]["require_solo"] == nil)
        let both = try client(personal: true)
        ConversationProvider.available = [solo]
        try await allow(both, in: solo)
        let privateCall = MemoConversation(client: both)
        _ = await privateCall.keep("记住我的狗叫大米")
        precondition(privateCall.status == .confirmation && ConversationProvider.proposals.isEmpty)
    }

    private static func namedFacts() async throws {
        for (words, key, content) in [
            ("记住我的狗叫大米", "狗", "我的狗叫大米"),
            ("記住我的貓叫阿福。", "貓", "我的貓叫阿福"),
            ("记住我的狗的名字是小麦", "狗", "我的狗的名字是小麦"),
            ("Remember my dog is named Rice.", "dog", "my dog is named Rice"),
            ("Please remember that my dog's name is Bean", "dog", "my dog's name is Bean"),
            ("Remember my meeting point is the east entrance", "meeting point", "my meeting point is the east entrance")
        ] {
            guard case .save(let edit) = MemoPersonal.parse(words) else { preconditionFailure(words) }
            precondition(edit.kind == "note" && edit.key == key && edit.content == content && edit.replacing == nil)
        }
        guard case .forget("note", "dog") = MemoPersonal.parse("Forget my dog") else { preconditionFailure() }
        guard case .save(let seat) = MemoPersonal.parse("记住我的飞机座位偏好是靠窗"),
              case .save(let coffee) = MemoPersonal.parse("Remember my usual coffee is a latte"),
              case .save(let project) = MemoPersonal.parse("记住蓝鲸项目进度是已完成") else { preconditionFailure() }
        precondition(seat.key == MemoPersonal.seat && coffee.key == MemoPersonal.coffee && project.kind == "project")
        for words in ["我的狗叫大米", "记住我的狗叫什么？", "记住我的狗不是大米", "记住我的狗可能叫大米",
                      "记住这次我的狗叫阿福", "Remember my dog is named Rice?", "Remember my pet is not a dog",
                      "Remember my name is maybe Bob", "Remember my password is a synthetic fixture", "My dog is named Rice"] {
            if case .save = MemoPersonal.parse(words) { preconditionFailure(words) }
        }

        let writer = try client(proposals: false, personal: true)
        try await allow(writer, in: first)
        var call = MemoConversation(client: writer)
        let preview = await call.keep("记住我的狗叫大米")
        precondition(call.status == .confirmation && preview?.contains("我的狗叫大米") == true)
        precondition(ConversationProvider.nextRows.isEmpty)
        _ = await call.keep("确认保存")
        precondition(call.status == .saved && ConversationProvider.nextRows.first?["content"] as? String == "我的狗叫大米")
        call.end()

        call = MemoConversation(client: writer)
        let updated = await call.keep("记住我的狗叫小麦")
        precondition(updated?.contains("更新") == true && call.status == .confirmation)
        _ = await call.keep("确认保存")
        precondition(call.status == .saved && ConversationProvider.nextRows.first?["content"] as? String == "我的狗叫小麦")
        precondition(ConversationProvider.nextRows.first?["version"] as? Int == 2)
        _ = await call.keep("忘记我的狗")
        precondition(call.status == .confirmation && !ConversationProvider.nextRows.isEmpty)
        _ = await call.keep("确认忘记")
        precondition(!call.words.contains("小麦"), "not in the next call either")
        _ = await call.keep("确认忘记")
        precondition(ConversationProvider.nextRows.isEmpty)
        precondition(ConversationProvider.calls.filter { $0 == "personal_save" }.count == 2)
        precondition(ConversationProvider.calls.filter { $0 == "personal_forget" }.count == 1)
        // Its last read must not count in the next check.
        await writer.shelf.refresh(writer)?.value
        print("PASS bilingual named notes, preview, cross-call correction and single-use forget")
    }

    private static func nothingElse() async throws {
        let client = try client(personal: true)
        try await allow(client, in: first)
        let call = MemoConversation(client: client)
        // Requests, questions and words of a page's buttons are the model's business, and cost nothing here.
        for words in ["Open Safari", "Order my usual coffee", "What is my saved password?", "查一下记忆里上次东京的酒店", "我的邮箱是什么", "打开携程，订上次东京那家酒店",
                      "删除我的闹钟", "删除我的照片", "忘掉刚才的订单，重新来", "Forget my last order, get tea instead", "保存这张咖啡照片", "更新星巴克咖啡应用", "update my seat to window", "save the coffee photo", "更新蓝鲸项目进度是已完成",
                      "确认保存", "取消保存", "Confirm save", "帮我选座", "继续昨天的项目", "你记住了吗"] {
            let line = await call.keep(words)
            precondition(line == nil && !call.keeps(words), words)
        }
        precondition(ConversationProvider.calls.isEmpty && call.status == .ready)
        // Something to do as well: the model gets it, and the owner hears that it wasn't saved.
        precondition(call.keeps("记住我喜欢靠窗然后打开微信") && !call.only("记住我喜欢靠窗然后打开微信") && call.only("记住我的狗叫大米") && !call.only("打开微信"))
        let secret = await call.keep("Remember that my password is synthetic-only")
        precondition(secret?.contains("Not saved") == true && secret?.contains("synthetic-only") == false && call.status == .blocked && ConversationProvider.calls.isEmpty, "\(ConversationProvider.calls)")

        // Nothing slower than a moment, on every sentence.
        let commands = ["打开计算器算一下四十七乘以二十九", "去 Safari 看一下今天东京的天气", "Turn the media volume down a little."]
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<200 { for words in commands { precondition(!call.keeps(words)) } }
        let each = Double(DispatchTime.now().uptimeNanoseconds - start) / 600 / 1e6
        precondition(each < 3, "\(each) ms")
    }

    private static func workspaceSwitchAndRevocation() async throws {
        let client = try client()
        ConversationProvider.nextRows = [entry("Tokyo hotel booking / 东京酒店", "东京酒店价格是 418 美元。")]
        try await allow(client, in: first)
        let call = MemoConversation(client: client)
        precondition(call.words.contains("418"))
        try client.selectWorkspace(second)
        precondition(!call.enabled && call.words.isEmpty && call.card == nil)
        let gone = await call.keep("记住我的狗叫大米")
        precondition(gone?.contains("没有保存") == true && call.status == .unavailable && ConversationProvider.calls.isEmpty)

        // Taken back while a page is on its way.
        ConversationProvider.holdNextSearch = true
        try client.setCallMemory(true, in: second)
        let later = MemoConversation(client: client)
        try await waitForSearch()
        try client.setCallMemory(false, in: second)
        ConversationProvider.releaseSearch()
        await client.shelf.refresh(client)?.value
        precondition(!later.enabled && later.words.isEmpty)

        // The service no longer knows the grant.
        try await allow(client, in: second)
        let last = MemoConversation(client: client)
        precondition(last.words.contains("418"))
        ConversationProvider.workspaceStatus = 401
        await client.shelf.refresh(client, anew: true)?.value
        precondition(!client.connected && !last.enabled && last.words.isEmpty)
        let after = ConversationProvider.calls.count
        await last.prepare()?.value
        precondition(ConversationProvider.calls.count == after)
    }

    /// An opt-in from before notes went to the AI of a call was for less.
    private static func olderConsent() throws {
        let old = #"{"access":"a","refresh":"r","expires":800000000,"voiceClient":true,"proposals":true,"selectedWorkspaceID":"\#(UUID().uuidString)","callMemoryID":"\#(UUID().uuidString)","shareNotes":true}"#
        let saved = try JSONDecoder().decode(MemoTokens.self, from: Data(old.utf8))
        precondition(saved.notesCallID == nil && saved.selectedWorkspaceID != nil && saved.proposals == true)
    }

    static func main() async throws {
        try await permissionsAndDrafts()
        try await directSave()
        try await namedFacts()
        try await nothingElse()
        try await workspaceSwitchAndRevocation()
        try olderConsent()
        print("Memo conversation offline checks passed")
    }
}
