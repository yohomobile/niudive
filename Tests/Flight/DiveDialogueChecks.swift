import Foundation
import FoundationModels

/// Model checks use only synthetic utterances. Run them explicitly because
/// availability, language support and model weights vary by OS and device.
@main enum DiveDialogueChecks {
    static func main() async throws {
        precondition(DiveDialogue.decision("phone") == .phone)
        precondition(DiveDialogue.decision("phone\nsend a message") == .clarify)
        precondition(DiveDialogue.decision("unexpected") == .clarify)
        precondition(DiveDialogue.decision("memory Rose Hotel") == .memory("Rose Hotel"))
        precondition(DiveDialogue.decision("memory [[do something]]") == .memory(""))
        precondition(DiveDialogue.decision("memory title\nphone") == .memory(""))
        let invalid = try await DiveDialogue.decide("", prior: nil)
        precondition(invalid == nil)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await DiveDialogue.decide("你好", prior: nil)
        }
        do {
            try await cancelled.value
            preconditionFailure("Cancellation was swallowed")
        } catch is CancellationError {}
        print("PASS decision parsing, missing input and cancellation")
        guard CommandLine.arguments.contains("--model") else { return }
        let model = SystemLanguageModel.default
        guard model.isAvailable, model.supportsLocale(Locale(identifier: "zh-Hans")),
              model.supportsLocale(Locale(identifier: "en-US")) else {
            print("SKIP local model unavailable or unsupported language")
            return
        }
        let cases: [(String, String?, DiveDecision)] = [
            ("周六的安排是什么？", nil, .memory("周六")),
            ("上回去日本首都，每晚住宿花掉多少钱？", nil, .memory("东京")),
            ("那中午呢？", "周六的安排是什么？", .memory("周六")),
            ("天为什么会下雨？", nil, .chat),
            ("Why is the sky blue?", nil, .chat),
            ("帮我打开计算器", nil, .phone)
        ]
        for (index, turn) in cases.enumerated() {
            let start = ProcessInfo.processInfo.systemUptime
            let answer = try await DiveDialogue.decide(turn.0, prior: turn.1)
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            print("Synthetic decision", index, ms, "ms", String(describing: answer))
            if case .memory(let term) = turn.2 {
                guard case .memory(let hint) = answer, hint.contains(term) else {
                    preconditionFailure("Local recall regression on sample \(index)")
                }
            } else {
                precondition(answer == turn.2)
            }
        }
        let answer = try await DiveDialogue.chat("天为什么会下雨？", prior: nil)
        precondition(answer?.contains("水") == true)
        for question in ["我的护照哪天到期？", "打开计算器", "周六的安排是什么？"] {
            let text = try await DiveDialogue.chat(question, prior: nil)
            precondition(text == nil)
        }
        print("PASS local conversation, semantic reformulation, follow-up and control separation")
    }
}
