import Foundation

/// A long Chinese answer is spoken piece by piece, whole and in order.
@main struct SpokenChecks {
    static let a = "银行说今天要还款一千元。", b = "另外两条是广告！", c = "要我现在打开银行吗？"

    @MainActor static func heard(_ note: String, _ run: (SpokenReply) async throws -> Void) async rethrows -> [String] {
        let voice = BetterVoice.shared
        voice.chosen = true; voice.broken = nil; voice.slow = 10; voice.made = []
        Heard.log = []
        let reply = SpokenReply(MicRoute())
        try await run(reply)
        try? await Task.sleep(for: .milliseconds(1_500))
        precondition(!reply.talking, note + ": it has to end")
        let log = Heard.log
        reply.finish()
        return log
    }
    @MainActor static func main() async throws {
        func expect(_ found: [String], _ wanted: [String], _ note: String) { precondition(found == wanted, "\(note): \(found)") }
        let voice = BetterVoice.shared

        expect(await heard("whole") { $0.say(a + b + c) }, ["pack " + a, "pack " + b, "pack " + c], "pieces in order")
        expect(await heard("own") { voice.chosen = false; $0.say(a + b) }, ["iphone " + a + b], "the iPhone voice gets it whole")
        expect(await heard("english") { $0.say("Your bank wants its money back today.") }, ["iphone Your bank wants its money back today."], "other languages are untouched")
        expect(await heard("broken") { voice.broken = b; $0.say(a + b + c) }, ["pack " + a, "iphone " + b + c], "what a voice can't say isn't lost")
        expect(await heard("broken first") { voice.broken = a; $0.say(a + b) }, ["iphone " + a + b], "nor all of it")

        // The answer grows while its second piece is being made: nothing twice, nothing lost.
        expect(try await heard("grows") { reply in
            voice.slow = 60
            reply.say(a + b)
            try await Task.sleep(for: .milliseconds(90))
            reply.say(a + b + c)
        }, ["pack " + a, "pack " + b, "pack " + c], "a growing answer")
        // Also when the voice is slower than the speech, so that it's quiet in between.
        expect(try await heard("gap") { reply in
            voice.slow = 180
            reply.say(a + b)
            try await Task.sleep(for: .milliseconds(320))
            reply.say(a + b + c)
        }, ["pack " + a, "pack " + b, "pack " + c], "a growing answer after a gap")
        // One voice never talks over the other when an answer goes on in another language.
        let e = "Your bank wants its money back today. "
        expect(try await heard("to Chinese") { reply in
            reply.say(e)
            try await Task.sleep(for: .milliseconds(20))
            reply.say(e + a)
        }, ["iphone " + e.trimmingCharacters(in: .whitespaces), "pack " + a], "English, then Chinese")
        expect(try await heard("to English") { reply in
            reply.say(a)
            try await Task.sleep(for: .milliseconds(40))
            reply.say(a + e)
        }, ["pack " + a, "iphone " + e.trimmingCharacters(in: .whitespaces)], "Chinese, then English")
        // What was said isn't repeated when that took the next voice longer than the first one spoke.
        expect(try await heard("late") { reply in
            voice.slow = 250
            reply.say(e)
            try await Task.sleep(for: .milliseconds(60))
            reply.say(e + a)
            try await Task.sleep(for: .milliseconds(150))
            reply.say(e + a + b)
        }, ["iphone " + e.trimmingCharacters(in: .whitespaces), "pack " + a, "pack " + b], "a late voice")
        // Another answer replaces it, and Stop ends it.
        expect(try await heard("replaced") { reply in
            voice.slow = 40
            reply.say(a + b + c)
            try await Task.sleep(for: .milliseconds(60))
            reply.say("好的。")
        }, ["pack " + a, "cut", "pack 好的。"], "a new answer")
        expect(try await heard("stopped") { reply in
            voice.slow = 40
            reply.say(a + b + c)
            try await Task.sleep(for: .milliseconds(60))
            reply.stop()
        }, ["pack " + a, "cut"], "stop")

        // Pieces are the text, and nothing breaks a number or leaves a sign alone.
        for text in [a + b + c, "花了1,250元，时间是7:30。", "好。", "", "“真的吗？”她说。🙂", "第一行\n第二行\n", String(repeating: "长", count: 200)] {
            precondition(Pieces.pieces(of: text).joined() == text, text)
        }
        precondition(Pieces.pieces(of: "花了1,250元，时间是7:30。").allSatisfy { !$0.hasSuffix("1,") && !$0.hasSuffix("7:") })
        precondition(Pieces.pieces(of: "已经打开微信了，请看。🙂").allSatisfy { $0.contains(where: \.isLetter) })
        precondition(Pieces.pieces(of: String(repeating: "长", count: 200)).allSatisfy { $0.count <= 81 })
        // English names go to the reader that knows them, with the rest untouched.
        let runs = Pieces.runs(in: "我用 Google Maps 找到 3 家店，iPhone 18 可以。")
        precondition(runs.map(\.text).joined() == "我用 Google Maps 找到 3 家店，iPhone 18 可以。")
        precondition(runs.filter(\.english).map(\.text) == ["Google Maps", "iPhone"], "\(runs)")
        precondition(Pieces.runs(in: "没有英文。") == [Pieces.Run(text: "没有英文。", english: false)])
        precondition(Pieces.written("一共 1,250,000 元，第 3,4 条，NiuMemo 和 NiuDive。") == "一共 1250000 元，第 3,4 条，牛Memo 和 牛Dive。", Pieces.written("一共 1,250,000 元，第 3,4 条，NiuMemo 和 NiuDive。"))
        print("PASS spoken answers: pieces in order, growing, replaced, stopped and broken voices, English names")
    }
}
