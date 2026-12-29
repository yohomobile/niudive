import Foundation
#if os(iOS)
import UIKit
import UserNotifications
#endif

enum SessionStep: Equatable { case failed, success, review }

/// One answer per utterance, even when ink streams in fragments.
/// Transient input failures are withdrawn when a follow-up action succeeds.
@MainActor final class SessionNotices {
    enum Event: Equatable {
        case answer(String), issue(String)
    }
    private let post: (Event) -> Void
    private let delay: Duration
    private let retryDelay: Duration
    private var queued: Task<Void,Never>?
    private var trouble: Task<Void,Never>?
    private var pending: String?
    private var extra: String?
    private var delivered: String?
    private var warned = false
    private var reportedOutage = false
    private var lastIssue: TimeInterval?

    init(delay: Duration = .milliseconds(380), retryDelay: Duration = .seconds(20),
         post: @escaping (Event) -> Void) {
        self.delay = delay
        self.retryDelay = retryDelay
        self.post = post
    }

    func answer(_ raw: String) {
        let value = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(420))
        guard !value.isEmpty else { return }
        recovered()
        guard value != pending else { return }
        queued?.cancel()
        pending = value
        wait()
    }
    /// The phone's own receipt, such as for a saved note. It goes along with an
    /// answer of the same moment, before it, and never replaces one.
    func aside(_ line: String) {
        extra = line
        if queued == nil { wait() }
    }
    private func wait() {
        queued = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.flush()
        }
    }
    private func flush() {
        queued?.cancel()
        queued = nil
        defer { pending = nil; extra = nil }
        let fresh = pending == delivered ? nil : pending
        if let fresh { delivered = fresh }
        let lines = [extra, fresh].compactMap { $0 }
        if !lines.isEmpty { post(.answer(lines.joined(separator: "\n"))) }
    }
    func recovered() {
        trouble?.cancel()
        trouble = nil
        warned = false
    }
    func stalled() {
        guard trouble == nil, !warned, !reportedOutage else { return }
        trouble = Task { [weak self, retryDelay] in
            do { try await Task.sleep(for: retryDelay) } catch { return }
            guard let self, !Task.isCancelled else {return}
            self.reportedOutage = true
            self.issue(String(localized: "NiuDive can’t tap or type right now. Check your connection or stop sharing."))
        }
    }
    func issue(_ text: String) {
        trouble?.cancel()
        trouble = nil
        let now=ProcessInfo.processInfo.systemUptime
        guard !warned, lastIssue.map({now-$0 >= 60}) ?? true else { return }
        lastIssue=now
        warned = true
        post(.issue(text))
    }
    func finish(_ reason: String?) {
        recovered()
        flush()
        if let reason, !reason.isEmpty { post(.issue(reason)) }
        delivered = nil
        lastIssue = nil
        reportedOutage = false
        warned = false
    }
}

#if os(iOS)
extension SessionNotices {
    static func requestIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert])
    }

    static func local(_ desk: NoticeDesk, spoken: @escaping (String) -> Void) -> SessionNotices {
        SessionNotices { event in
            if case .answer(let value) = event { spoken(value) }
            guard UIApplication.shared.applicationState != .active,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            let content = UNMutableNotificationContent()
            let key: String
            switch event {
            case .answer(let value):
                key = "answer"
                let question = value.hasSuffix("?") || value.hasSuffix("？")
                content.title = question ? String(localized: "Reply to continue") : TokenQiao.active ? TokenQiao.name : Brain.chosen.name
                content.body = value
                content.categoryIdentifier = NoticeDesk.reply
                if question { desk.asked() }
            case .issue(let message):
                key = "issue"
                content.title = "NiuDive"
                content.body = String(localized: .init(message))
            }
            content.threadIdentifier = "mobile-dive-live"
            let request = UNNotificationRequest(identifier: "mobile-dive-" + key, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { _ in }
        }
    }
}

/// Lets the owner answer Skydive from any app. Only a tap on one of these
/// buttons counts, and only for the question that is open now. Skydive can't
/// act on the phone while its question waits, so it can't press them itself.
@MainActor final class NoticeDesk: NSObject, UNUserNotificationCenterDelegate {
    static let reply = "mobile-dive-reply"
    private static let consent = "mobile-dive-consent", asking = "mobile-dive-ask"
    var onChoice: ((UUID, Bool) -> Void)?
    var onReply: ((String) -> Void)?
    /// A question went out, and no notification can show it.
    var onUnseen: (() -> Void)?
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
        let answer = UNTextInputNotificationAction(identifier: "reply", title: String(localized: "Reply"), options: [.authenticationRequired],
            textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Write a reply"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.reply, actions: [answer], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.consent, actions: [
                UNNotificationAction(identifier: "allow", title: String(localized: "Allow"), options: [.authenticationRequired]),
                UNNotificationAction(identifier: "deny", title: String(localized: "Don’t Allow"), options: [.destructive]),
            ], intentIdentifiers: []),
        ])
    }
    private func visible() async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
    }
    /// True when the question is on screen as a notification.
    func show(_ ask: OwnerAsk) async -> Bool {
        guard await visible() else { return false }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Allow this step?")
        content.body = ask.text
        content.categoryIdentifier = Self.consent
        content.threadIdentifier = "mobile-dive-live"
        content.userInfo = ["ask": ask.id.uuidString]
        return (try? await center.add(UNNotificationRequest(identifier: Self.asking, content: content, trigger: nil))) != nil
    }
    func withdraw() {
        center.removeDeliveredNotifications(withIdentifiers: [Self.asking])
        center.removePendingNotificationRequests(withIdentifiers: [Self.asking])
    }
    func asked() { Task { if await !visible() { onUnseen?() } } }

    /// iOS ends the app if this is finished anywhere but the main thread. An
    /// `async` version finishes on a background one, so it has to be this form.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let action = response.actionIdentifier
        let id = (response.notification.request.content.userInfo["ask"] as? String).flatMap(UUID.init)
        let words = (response as? UNTextInputNotificationResponse)?.userText
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch action {
                case "allow": if let id { self.onChoice?(id, true) }
                case "deny": if let id { self.onChoice?(id, false) }
                case "reply": if let words { self.onReply?(words) }
                default: break
                }
            }
            done()
        }
    }
}
#endif
