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
        // A receipt of the phone's own never replaces a question, whichever comes first.
        for late in [false, true] {
            var both = [SessionNotices.Event]()
            let busy = SessionNotices(delay: .milliseconds(30)) { both.append($0) }
            if late { busy.answer("Which hotel?"); busy.aside("Saved.") } else { busy.aside("Saved."); busy.answer("Which hotel?") }
            try await Task.sleep(for: .milliseconds(120))
            precondition(both == [.answer("Saved.\nWhich hotel?")], "\(both)")
            busy.aside("Saved.")
            try await Task.sleep(for: .milliseconds(120))
            precondition(both.last == .answer("Saved.") && both.count == 2)
        }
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
