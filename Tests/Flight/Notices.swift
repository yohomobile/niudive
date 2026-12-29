import Foundation

@main enum NoticeChecks {
    @MainActor static func main() async throws {
        var got = [SessionNotices.Event]()
        let notices = SessionNotices(delay: .milliseconds(15), retryDelay: .milliseconds(25)) { got.append($0) }
        notices.answer("The")
        notices.answer("The result is 42")
        notices.answer("The result is 42")
        try await Task.sleep(for: .milliseconds(100))
        precondition(got == [.answer("The result is 42")])
        // A whole sentence doesn't wait for more.
        var early = [SessionNotices.Event]()
        let quick = SessionNotices(delay: .seconds(9)) { early.append($0) }
        quick.answer("Still going")
        quick.answer("你的邮箱找到了。")
        try await Task.sleep(for: .milliseconds(400))
        precondition(early == [.answer("你的邮箱找到了。")])
        notices.stalled()
        notices.recovered()
        try await Task.sleep(for: .milliseconds(80))
        precondition(got.count == 1)
        notices.stalled()
        notices.stalled()
        try await Task.sleep(for: .milliseconds(100))
        precondition(got.count == 2 &&
                     got.last == .issue("NiuDive can’t tap or type right now. Check your connection or stop sharing."))
        notices.recovered()
        notices.stalled()
        notices.issue("Repeat")
        try await Task.sleep(for: .milliseconds(75))
        precondition(got.count == 2)
        notices.answer("Another result")
        notices.finish(nil)
        precondition(got.last == .answer("Another result"))
        notices.stalled()
        notices.finish("Connection lost")
        try await Task.sleep(for: .milliseconds(80))
        precondition(got.count == 4 && got.last == .issue("Connection lost"))
        print("Passed answer coalescing, issue suppression, recovery, hangup and interruption checks")
    }
}
