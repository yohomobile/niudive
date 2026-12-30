import CoreGraphics
import Foundation

/// A call with TokenQiao. This iPhone writes down what its owner says, and the
/// model gets those words with one picture of the screen and answers with
/// steps. Every step goes through FlightLive's own checks, like Skydive's.
@MainActor final class TokenQiaoCall: PhoneCall {
    private let microphone = LiveVoice(rate: 16_000)
    var voice: any VoiceInput { microphone }
    private(set) var counters = [String: Int]()
    private(set) var errors = 0
    private(set) var mayRejoin = true

    var valid: (() -> Bool)?
    var clear: (() -> Bool)?
    var perform: ((Gesture) async throws -> Bool)?
    var onConnected: (() async throws -> Void)?
    var onAnswer: ((String) -> Void)?
    var onAsk: ((OwnerAsk) async -> Bool)?
    var onAsked: ((OwnerAsk) -> Void)?
    var onStep: ((SessionStep) -> Void)?
    var onFrame: (() -> Void)?
    var onError: ((FlightFault?) -> Void)?
    var onHangup: (() -> Void)?
    var onTrouble: ((String) -> Void)?

    private let access: TokenQiao.Access
    private let makeEars: () -> any CallEars
    private var capture: PhoneCapture?
    private var ears: (any CallEars)?
    private var active = false, closed = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var alive: Bool { active && valid?() == true }

    /// The app or screen in front, as FlightLive counts them.
    private var view: UInt64 = 0
    private var shown: (image: CGImage, view: UInt64, size: (Double, Double))?
    private var fences = 0
    private var excused = false
    private var changedAt = 0.0, seenAt = 0.0, seen = [UInt8]()
    private var pump: Task<Void, Never>?

    private var line = CallLine()
    private var asked: (id: UUID, yes: Bool?)?
    private(set) var history = TokenQiaoHistory()
    /// Steps of the answer that still comes in.
    private var doing: Round?
    /// The request at work, and one that something else cut short.
    private var unfinished: String?
    /// The phone is reading something out.
    var talking: (() -> Bool)?
    private var work: Task<Void, Never>?
    private var workedAt = 0.0, ignored = false, strikes = 0
    var busyAt: Double { work == nil ? workedAt : now }
    private var firsts = [Double](), paces = [Double](), steps = 0, trouble = ""

    init(access: TokenQiao.Access, makeEars: @escaping () -> any CallEars) {
        self.access = access
        self.makeEars = makeEars
    }

    // MARK: Line

    static let noMedia = FlightFault(code: FlightFault.noMedia.code, title: "TokenQiao isn’t getting your screen",
        message: "Your screen or microphone stopped arriving.", steps: FlightFault.noMedia.steps)
    static func fault(_ message: String) -> FlightFault {
        var fault = FlightFault.service(message, by: TokenQiao.name)
        fault.steps = ["Open **Settings › TokenQiao** and tap **Save and test**.", "To use another AI, turn off **Use for calls** there."]
        return fault
    }
    func connect(account: GlideAccount, capture: PhoneCapture, earlier: String?) async throws {
        self.capture = capture
        TokenQiao.said = ""
        var greeted = false, refused = false, failures = 0, opened = Double.infinity
        // If listening stops, the work goes on and it starts again.
        while !closed {
            let ears = makeEars()
            self.ears = ears
            opened = .infinity
            do {
                try await ears.open()
                // Ended meanwhile. iOS allows only one of these at a time.
                if closed { ears.close(); return }
                opened = now
                microphone.send = { [weak ears] in ears?.send($0) }
                if !greeted {
                    greeted = true
                    active = true
                    pump = Task { [weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(20))
                            await self?.follow()
                        }
                    }
                    // The phone isn't ready for a call. Listening again wouldn't help.
                    do { try await onConnected?() } catch { refused = true; throw error }
                }
                while let words = try await ears.next() {
                    guard active else { ears.close(); return }
                    failures = 0
                    if words.final { listen(words.text) }
                }
                // Only closing it ends it without an error.
                throw FlightFault.session("Speech recognition on this iPhone stopped.")
            } catch {
                ears.close()
                if closed { return }
                if refused || error is CancellationError { throw error }
                // One that worked for a while isn't the same trouble again.
                if now - opened > 15 { failures = 0 }
                failures += 1
                errors += 1
                if failures > 6 {
                    throw error as? FlightFault ?? FlightFault.session("Speech recognition on this iPhone didn’t start.").traced("\((error as NSError).code)")
                }
                onTrouble?("ears \(failures)")
                try await Task.sleep(for: .milliseconds(200 * failures * failures))
            }
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        active = false
        microphone.stop()
        pump?.cancel(); pump = nil
        work?.cancel(); work = nil
        ears?.close(); ears = nil
        capture = nil
        shown = nil
        summarize()
    }
    /// For the page about TokenQiao, so its owner sees how a try went.
    private func summarize() {
        func middle(_ values: [Double]) -> String { values.isEmpty ? "–" : String(format: "%.1f s", values.sorted()[values.count / 2]) }
        guard !firsts.isEmpty || !trouble.isEmpty else { return }
        TokenQiao.last = String(localized: "Requests: \(firsts.count). Steps: \(steps). First step after \(middle(firsts)), then every \(middle(paces)).") + (trouble.isEmpty ? "" : " " + trouble)
    }
    func resume(after previous: any PhoneCall) {
        guard let previous = previous as? TokenQiaoCall else { return }
        history = previous.history
        guard previous.work != nil else { return }
        if let doing = previous.doing { history.add(doing.text, doing.done) }
        history.stopped()
    }
    func arm() { if alive { microphone.enabled = true } }
    func changeView(_ revision: UInt64, after time: Double) { view = revision }
    func fence() { fences += 1; shown = nil }
    func say(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard active, !words.isEmpty, words.utf8.count <= 4000 else { return false }
        begin(words)
        return true
    }
    func answer(_ id: UUID, _ yes: Bool) {
        guard asked?.id == id, asked?.yes == nil else { return }
        asked?.yes = yes
    }

    // MARK: Listening

    private func listen(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        // Only a tap answers an open question, and the phone may be reading it out.
        if asked != nil { return }
        if echoes(words) { counters["echo", default: 0] += 1; return }
        counters["heard", default: 0] += 1
        begin(words)
    }
    private var echo = TokenQiaoEcho(), talkedAt = -Double.infinity
    /// What was heard arrives up to two seconds after it was said.
    private func echoes(_ words: String) -> Bool {
        if talking?() == true { talkedAt = now }
        return now - talkedAt < 2.5 && echo.matches(words)
    }

    /// A new request replaces the one before.
    private func begin(_ words: String) {
        line.moved()
        let before = work, heard = now
        before?.cancel()
        work = Task { [weak self] in
            await before?.value
            guard let self else { return }
            // Something else was said already. The model still gets to read this.
            guard !Task.isCancelled else { history.owner(words); return }
            let left = unfinished
            ignored = false
            await serve(words, heard: heard)
            // That was a video or someone else, so what was going on goes on.
            if ignored, let left, going { ignored = false; await serve(left, heard: now) }
            guard !Task.isCancelled else { return }
            if !ignored { workedAt = now }
            work = nil
        }
    }

    // MARK: Working

    private struct Round {
        var moved = 0.0, jumped = false, patience = 0.0, over = false, first = 0.0, text = ""
        var done = [(step: TokenQiaoStep, ok: Bool, note: String)]()
    }
    private var going: Bool { active && !Task.isCancelled }

    private func serve(_ words: String, heard: Double) async {
        history.owner(words)
        var finished = false
        strikes = 0
        // A request the owner talked over is closed, so it isn't taken up again by itself.
        defer {
            unfinished = finished ? nil : words
            if !finished { history.stopped() }
        }
        var actedAt: Double?, before = 0.0, restarts = 0, acted = false
        for turn in 0..<50 {
            guard going else { return }
            // After one start-over the screen has to rest, or a long animation costs a request for every frame.
            if turn > 0 || now - changedAt < 0.13 { await settle(since: changedAt - 0.001, least: 0, most: restarts > 0 ? 1.5 : 0.5, rest: restarts > 0 ? 0.22 : 0.12) }
            guard let picture = await waitForPicture(after: actedAt) else {
                guard going else { return }
                finished = true
                tell(String(localized: "I can’t see the screen right now. Open the app you need and ask again."))
                return
            }
            guard going else { return }
            var round = Round()
            do {
                try await ask(picture, watch: restarts == 0, words: words, &round)
                if round.done.isEmpty, round.text.isEmpty {
                    guard acted else { throw TokenQiaoProblem.empty }
                    // Nothing more to do or to say.
                    finished = true
                    return
                }
            } catch is Moved {
                restarts += 1
                actedAt = nil
                counters["restarted", default: 0] += 1
                continue
            } catch {
                guard going else { record(round); return }
                guard failed(error as? TokenQiaoProblem ?? .unreachable) else { record(round); finished = true; return }
                try? await Task.sleep(for: .milliseconds(400 * strikes))
                if round.done.isEmpty { continue }
            }
            guard going else { record(round); return }
            restarts = 0
            if !round.done.isEmpty || !round.text.isEmpty { strikes = 0 }
            let first = round.first == 0 ? now : round.first
            if before == 0 { firsts.append(first - heard) } else { paces.append(first - before) }
            before = first
            record(round)
            if round.done.contains(where: \.ok) { acted = true }
            if round.done.isEmpty { tell(round.text); finished = true; return }
            // An answer ends the request. A word on the way, sent with other steps, doesn't.
            if round.over, round.moved == 0 { finished = true; return }
            if round.moved > 0 {
                onStep?(round.done.allSatisfy(\.ok) ? .success : .failed)
                await settle(since: round.moved, least: round.jumped ? 0.3 : 0.12, most: round.jumped ? 2.2 : 1.2)
            }
            if round.patience > 0 { await change(within: round.patience) }
            actedAt = round.moved > 0 ? round.moved : nil
        }
        finished = true
        tell(String(localized: "That took too many steps, so I stopped."))
    }
    /// False when asking again won't help, and the call is over.
    private func failed(_ problem: TokenQiaoProblem) -> Bool {
        errors += 1
        strikes += 1
        trouble = problem.message
        TokenQiao.said = problem.said
        counters["model-failed", default: 0] += 1
        onTrouble?("tokenqiao \(problem.status)")
        guard problem.lasting || strikes > 4 else { return true }
        mayRejoin = false
        onError?(Self.fault(problem.message))
        return false
    }
    private func record(_ round: Round) {
        doing = nil
        history.add(round.text, round.done)
    }

    /// The screen changed after the picture, before the first step was chosen.
    private struct Moved: Error {}
    /// One answer. Steps are done as soon as each is complete. With `watch`, a
    /// screen that moves on ends this, so a new picture can go out at once.
    private func ask(_ picture: [String: Any], watch: Bool, words: String, _ round: inout Round) async throws {
        let folds = capture?.pose?.folds == true
        let system: [String: Any] = ["role": "system", "content": PhoneMove.manual(pixels: access.pixels, folds: folds)]
        let answer = try TokenQiaoLine.ask(access, messages: [system] + history.entries + [picture], tools: PhoneMove.tools(pixels: access.pixels, chains: access.chains))
        let looked = seen, started = now
        let pieces = AsyncThrowingStream<TokenQiaoLine.Piece, Error> { feed in
            var chosen = false
            let reader = Task { @MainActor in
                do {
                    for try await piece in answer {
                        if !piece.steps.isEmpty || piece.text?.isEmpty == false { chosen = true }
                        feed.yield(piece)
                    }
                    feed.finish()
                } catch { feed.finish(throwing: error) }
            }
            let guardian = Task { @MainActor [weak self] in
                while watch, !chosen, !Task.isCancelled, let self {
                    if changedAt > started - 0.05, now - changedAt >= 0.09, ScreenPatch.differs(looked, seen) { feed.finish(throwing: Moved()); return }
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            feed.onTermination = { _ in reader.cancel(); guardian.cancel() }
        }
        var steps = TokenQiaoSteps()
        for try await piece in pieces {
            round.text += piece.text ?? ""
            for step in steps.add(piece.steps) { try await act(step, words: words, &round) }
        }
        try Task.checkCancellation()
        for step in steps.finish() { try await act(step, words: words, &round) }
        round.text = round.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func act(_ step: TokenQiaoStep, words: String, _ round: inout Round) async throws {
        guard going else { throw CancellationError() }
        if round.first == 0 { round.first = now }
        steps += 1
        if round.jumped || round.done.contains(where: { !$0.ok }) {
            round.done.append((step, false, "Not done yet. Look at the new screen first."))
            return
        }
        let (ok, note) = await carryOut(step, words: words, &round)
        round.done.append((step, ok, note))
        doing = round
    }

    private func carryOut(_ step: TokenQiaoStep, words: String, _ round: inout Round) async -> (Bool, String) {
        let arrived = "It didn't arrive."
        let known = ["tap", "press_and_hold", "scroll", "type_text", "open_app", "press", "drag", "wait", "reply", "confirm", "hang_up", "ignore"]
        counters[known.contains(step.name) ? step.name : "other", default: 0] += 1
        let size = access.pixels ? shown?.size ?? (1000, 1000) : (1000, 1000)
        switch PhoneMove.read(step.name, step.arguments.isEmpty ? "{}" : step.arguments, size: size) {
        case .refused(let why): return (false, why)
        case .ignore: round.over = true; ignored = true; return (true, "")
        case .reply(let text): tell(text); round.over = true; return (true, "The owner got it.")
        case .confirm(let question):
            // What follows in the same answer was planned before the owner decided.
            guard await consent(question) else { return (false, "The owner says no. Don't do it.") }
            round.jumped = true
            return (true, "The owner allows it. Go on.")
        case .hangUp(let quoted):
            guard PhoneMove.farewell(quoted, heard: words), line.mayHangUp() else { return (false, "The owner didn't ask to end the call.") }
            round.over = true
            onHangup?()
            return (true, "")
        case .look(let seconds): round.patience = seconds; return (true, "")
        case .tap(let x, let y): return await touch([(x, y, .tap(x, y))], &round)
        case .hold(let x, let y, let seconds): return await touch([(x, y, .hold(x, y, seconds))], &round)
        case .taps(let points): return await touch(points.map { ($0.x, $0.y, .tap($0.x, $0.y)) }, &round)
        case .gestures(let gestures):
            if gestures.contains(where: \.navigation) { round.jumped = true }
            round.moved = now
            for gesture in gestures {
                if !gesture.navigation, stale { return (false, Self.elsewhere) }
                guard await deliver(gesture) else { return (false, step.name == "open_app" ? "No app opened under that name. Try search." : arrived) }
                round.moved = now
            }
            return (true, "")
        }
    }
    private func touch(_ touches: [(x: Double, y: Double, gesture: Gesture)], _ round: inout Round) async -> (Bool, String) {
        for (index, touch) in touches.enumerated() {
            let sofar = index == 0 ? "" : "Only the first \(index) taps were done. "
            if let why = outdated(touch.x, touch.y, first: round.done.isEmpty && index == 0) {
                counters["moved", default: 0] += 1
                return (false, sofar + why)
            }
            round.moved = now
            guard await deliver(touch.gesture) else { return (false, sofar + "It didn't arrive.") }
        }
        return (true, "")
    }
    private func deliver(_ gesture: Gesture) async -> Bool {
        // Nothing was sent yet, so waiting for a repair of the controls is safe.
        if !gesture.navigation {
            let limit = now + 6
            while alive, clear?() == false, now < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(60)) }
        }
        guard gesture.valid, alive, !Task.isCancelled, let perform, (try? await perform(gesture)) == true else {
            counters["undelivered", default: 0] += 1
            return false
        }
        return true
    }
    /// Another app or page is in front than on the picture the steps were chosen from.
    private var stale: Bool { shown?.view != view }
    private static let elsewhere = "Another app or page came to the front. Look at the new screen."
    /// A tap was chosen on one picture. If that part of the screen looks
    /// different now, the tap would land on something else.
    private func outdated(_ x: Double, _ y: Double, first: Bool) -> String? {
        guard let shown, let current = capture?.latestFrame else { return "There is no picture of the screen yet." }
        if stale { return Self.elsewhere }
        guard !excused, let change = ScreenPatch.change(shown.image, current, x: x, y: y) else { excused = false; return nil }
        // A pressed key lights up for a moment, so later taps allow for more.
        guard change > (first ? 34 : 70) else { return nil }
        // Something that keeps moving can't block the same tap twice.
        excused = true
        return "The screen changed there before the tap. Look at the new screen."
    }
    private func consent(_ question: String) async -> Bool {
        let request = OwnerAsk(["text": question])
        asked = (request.id, nil)
        echo.speaking(String(localized: "Please confirm") + ". " + question)
        echo.speaking("请确认。" + question)
        defer { asked = nil; onAsked?(request) }
        guard await onAsk?(request) == true else { return false }
        let end = now + 90
        while asked?.yes == nil, now < end, going { try? await Task.sleep(for: .milliseconds(40)) }
        return asked?.yes == true && going
    }
    private func tell(_ words: String) {
        guard !words.isEmpty else { return }
        line.said(words, question: words.hasSuffix("?") || words.hasSuffix("？"))
        echo.speaking(words)
        onAnswer?(String(words.prefix(2048)))
    }

    // MARK: Screen

    private func follow() async {
        if talking?() == true { talkedAt = now }
        guard let capture, capture.lastFrameAt != seenAt, let image = capture.latestFrame else { return }
        let at = capture.lastFrameAt, before = seen
        seenAt = at
        let next = await Task.detached(priority: .userInitiated) { ScreenPatch.outline(image) }.value
        guard !next.isEmpty else { return }
        onFrame?()
        // iOS draws a pulsing dot while the screen is shared, so a new frame alone says nothing.
        if ScreenPatch.differs(before, next) { changedAt = at; seen = next }
    }
    private func settle(since: Double, least: Double, most: Double, rest: Double = 0.12) async {
        while going {
            let spent = now - since
            if spent >= most { return }
            // A frame from before the step says nothing about after it.
            let still = now - changedAt >= rest && seenAt > since
            // Nothing moved at all: it may only be slow to start.
            if spent >= least, still, changedAt >= since || spent >= least + 0.25 { return }
            try? await Task.sleep(for: .milliseconds(12))
        }
    }
    /// Waits for a loading page to show something new.
    private func change(within seconds: Double) async {
        let start = now
        while going, now - start < seconds {
            if changedAt > start { await settle(since: changedAt, least: 0.15, most: 1); return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
    /// None goes out while NiuDive itself is in front or the controls are repaired:
    /// nothing could be done about it yet.
    private func waitForPicture(after step: Double?) async -> [String: Any]? {
        let end = now + 20
        while going, now < end {
            if clear?() != false, let picture = await picture(after: step) { return picture }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
    /// `step` is when the last step was sent, if the picture is to show its result.
    private func picture(after step: Double?) async -> [String: Any]? {
        guard let image = capture?.latestFrame, ScreenFrame.hasContrast(image) else { return nil }
        let view = view, fences = fences
        guard let photo = await Task.detached(priority: .userInitiated, operation: { ScreenPatch.photo(image) }).value, fences == self.fences else { return nil }
        shown = (image, view, (Double(photo.width), Double(photo.height)))
        let still = step.map { changedAt < $0 } == true
        return TokenQiaoProbe.picture(photo, pixels: access.pixels, more: still ? ". Nothing on it changed since your last step, so it may still be loading:" : ":")
    }
}
