import Foundation

/// The hotel task from beginning to end, with a scripted model: nothing here
/// is a real person, place to stay or account.
@main @MainActor struct TaskBrainChecks {
    static let rows = [
        MemoEntry(title: "东京行程", content: "4 月住在东京湾示例酒店，高层安静。护照号 E12345678。房费走公司卡。", updatedAt: "2026-04-09T00:00:00Z"),
        MemoEntry(title: "体检结果", content: "东京体检血压偏高。"),
        MemoEntry(title: "银行", content: "东京账户 123456789012"),
        MemoEntry(title: "东京旧笔记", content: "住过别的酒店", stale: true),
        MemoEntry(title: "关于我", content: "我的名字是示例甲\n我的个人邮箱是 owner@example.test\n我的手机号是 +65 8000 0000", category: "profile"),
    ]
    static func json(_ body: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self) }
    static func text(_ filled: TaskBrain.Filled) -> String {
        guard case .text(let whole) = filled, let body = try? JSONSerialization.jsonObject(with: Data(whole.utf8)) as? [String: Any] else { return "\(filled)" }
        return body["text"] as? String ?? ""
    }

    static func main() async throws {
        let client = NiuMemoClient(sharePreferences: false, rows: rows)
        client.shareNotes = true
        let memory = MemoConversation(client: client)
        await memory.prefetch { _ in }?.value
        let brain = TaskBrain(memory: memory), gate = SpendGate()
        let request = "帮我看看上次去东京住的酒店，下周六还有没有房，有的话告诉我价格，先别下单"
        gate.hear(request)
        brain.begin(request)
        await brain.ready()
        let first = brain.words(holding: gate.holding)
        precondition(first.contains("东京湾示例酒店") && first.contains("2026-04-09") && first.contains("not to order"), first)
        for secret in ["E12345678", "血压", "123456789012", "owner@example.test", "8000", "示例甲", "别的酒店", "公司卡"] { precondition(!first.contains(secret), secret) }
        precondition(first.contains("{{me.email.personal}}") && first.contains("{{me.phone}}"))

        // Its notes, a correction and an interruption later.
        let noted = await brain.carryOut("task_update", id: "1", arguments: json(["goal": "查东京湾示例酒店周六的房价", "details": [["name": "日期", "value": "周六"], ["name": "酒店", "value": "东京湾示例酒店"]], "next": "看房价"]))
        precondition(noted?.ok == true)
        gate.hear("换成周日呢"); brain.begin("换成周日呢")
        _ = await brain.carryOut("task_update", id: "2", arguments: json(["goal": "", "details": [["name": "日期", "value": "周日"]]]))
        let second = brain.words(holding: gate.holding)
        precondition(second.contains("日期: 周日") && !second.contains("日期: 周六") && second.contains("酒店: 东京湾示例酒店") && second.contains("换成周日呢") && second.contains("not to order"), second)
        // The line drops. The next call has the task, and no notes.
        let next = TaskBrain(memory: memory, board: brain.board)
        precondition(next.board == brain.board && next.words(holding: true).contains("日期: 周日") && !next.words(holding: true).contains("4 月"))

        // A search is lent for one request. History only ever has the step.
        let found = await brain.carryOut("memory_search", id: "s1", arguments: json(["query": "东京 酒店"]))
        let history: [[String: Any]] = [["role": "tool", "tool_call_id": "s1", "content": found!.note]]
        precondition(!found!.note.contains("东京湾") && (brain.lend(history)[0]["content"] as! String).contains("东京湾示例酒店"))
        for number in 0..<8 { _ = await brain.carryOut("memory_search", id: "m\(number)", arguments: json(["query": "东京 酒店"])) }
        let last = brain.lend([["role": "tool", "tool_call_id": "m7", "content": ""]])[0]["content"] as! String
        precondition(last.contains("No more notes"), last)
        let secret = await brain.carryOut("memory_search", id: "p", arguments: json(["query": "我的银行密码"]))
        precondition(secret?.ok == true && !(brain.lend([["tool_call_id": "p", "content": ""]])[0]["content"] as! String).contains("1234"))
        brain.end()
        precondition(brain.lend(history)[0]["content"] as? String == found!.note)

        // Typed without the model ever having them. Asked first, unless the owner said so.
        var questions = [String](), yes = false
        func ask(_ words: String) async -> Bool { questions.append(words); return yes }
        let mail = json(["text": "{{me.email.personal}}", "submit": true])
        let refused = await brain.fill(mail, consent: ask)
        precondition(questions.count == 1 && !questions[0].contains("@") && questions[0].contains("邮箱"), "\(questions)")
        guard case .refused = refused else { preconditionFailure() }
        yes = true
        let allowed = await brain.fill(mail, consent: ask)
        precondition(text(allowed) == "owner@example.test" && questions.count == 2)
        brain.begin("用我的邮箱登录"); brain.begin("帮我注册这个网站")
        _ = await brain.fill(mail, consent: ask)
        precondition(questions.count == 3, "leave given for one request isn't for the next")
        brain.begin("用我的邮箱登录")
        let meant = await brain.fill(mail, consent: ask), plain = await brain.fill(json(["text": "hello"]), consent: ask), none = await brain.fill(json(["text": "{{me.passport}}"]), consent: ask)
        precondition(text(meant) == "owner@example.test" && questions.count == 3 && plain == .same)
        guard case .refused(let why) = none, why.contains("me.passport") else { preconditionFailure() }

        // Two searches at once share one allowance, and a late one says nothing to the next request.
        client.rows = (0..<9).map { MemoEntry(title: "东京酒店 \($0)", content: "东京酒店笔记") }
        client.holdNext = true
        brain.begin(request)
        async let asked = brain.carryOut("memory_search", id: "both", arguments: json(["query": "东京 酒店"]))
        while client.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        client.release()
        _ = await asked
        let both = brain.words(holding: false) + (brain.lend([["tool_call_id": "both", "content": ""]])[0]["content"] as! String)
        precondition(both.components(separatedBy: "东京酒店笔记").count - 1 <= TaskBrain.share, both)
        client.holdNext = true
        brain.begin(request)
        while client.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        brain.begin("打开计算器")
        client.release()
        try await Task.sleep(for: .milliseconds(30))
        precondition(!brain.words(holding: false).contains("notes can’t") && !brain.words(holding: false).contains("东京酒店笔记"))

        let noteworthy = json(["goal": "查东京湾示例酒店"])
        // The price is there. Whatever the model does, nothing is ordered.
        guard case .ask(let question) = gate.judge("提交订单") else { preconditionFailure() }
        precondition(question.text.contains("先别下单"))
        gate.answer(question.id, false)
        precondition(gate.judge("提交订单") == .no)

        // What it noted stays on the board and never in the conversation.
        precondition(!TaskBrain.kept("task_update", noteworthy).contains("东京湾") && TaskBrain.kept("tap", "").contains("{}"))
        let call = Forgetful()
        call.memory = memory; call.brain = brain; call.board = brain.board; call.history = history
        precondition(!call.forget() && call.history.count == 1)

        // Taken back in the middle of a call, everything stops at once.
        client.shareNotes = false
        precondition(call.forget() && call.history.isEmpty && call.board.empty && call.brain == nil && !call.forget())
        let gone = await brain.carryOut("memory_search", id: "x", arguments: json(["query": "东京"])), unfilled = await brain.fill(mail, consent: ask)
        precondition(gone?.ok == false && brain.words(holding: false).isEmpty)
        guard case .refused = unfilled else { preconditionFailure() }
        client.callID = nil
        let revoked = await memory.notes("东京", limit: 5)
        precondition(revoked == nil && memory.card == nil)
        print("PASS the hotel task: notes without private parts, a correction, a dropped line, details typed unseen, and no order")
    }
}
