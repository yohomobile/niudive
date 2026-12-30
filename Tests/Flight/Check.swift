import XCTest

@MainActor final class UI: XCTestCase {
    func open(_ args: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        // The checks look for the English words, whatever the Simulator speaks.
        app.launchArguments = args.contains("-AppleLanguages") ? args : args + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        // Active states intentionally hide Settings. Wait for the relevant
        // view rather than requiring a hidden control in their AX tree.
        if !args.contains("--test-preview") {
            XCTAssertTrue(app.buttons["flight.settings"].firstMatch.waitForExistence(timeout: 12))
        }
        return app
    }
    @discardableResult
    func button(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let element = app.buttons[name].firstMatch
        find(app, element)
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 6), name)
        reach(app, element)
        XCTAssertTrue(element.isHittable && element.isEnabled, name)
        return element
    }
    /// Lists only make the rows near the screen, so a row further down doesn't
    /// exist yet. Look down the page, then back up.
    func find(_ app: XCUIApplication, _ element: XCUIElement) {
        if element.waitForExistence(timeout: 4) { return }
        guard app.collectionViews.firstMatch.exists else { return }
        for _ in 0..<5 where !element.exists { app.swipeUp() }
        for _ in 0..<6 where !element.exists { app.swipeDown() }
    }
    /// Scroll until the element can be tapped. On a short screen one swipe can
    /// go past it, so come back when it has left through the top.
    func reach(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<4 where !element.isHittable {
            if element.exists && element.frame.minY < 120 {
                app.swipeDown(velocity: .slow)
            } else {
                app.swipeUp()
            }
        }
    }
    /// The system's back button. iPhone Duo puts it beside the page, outside
    /// the navigation bar.
    func back(_ app: XCUIApplication, from title: String) {
        let inBar = app.navigationBars[title].buttons.firstMatch
        let beside = app.buttons["BackButton"].firstMatch
        let shown = inBar.waitForExistence(timeout: 3) ? inBar : beside
        XCTAssertTrue(shown.waitForExistence(timeout: 3) && shown.isHittable, "Back from \(title)\n\(shown.exists ? "" : app.debugDescription)")
        shown.tap()
    }
    /// A row on the page behind Settings → Connection.
    func connection(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        button(app, "flight.settings").tap()
        button(app, "settings.connection").tap()
        return button(app, name)
    }
    func visible(_ app: XCUIApplication, _ text: String, _ why: String = "") {
        let words = app.staticTexts[text].firstMatch
        find(app, words)
        XCTAssertTrue(words.exists || words.waitForExistence(timeout: 8), why.isEmpty ? text : why)
    }
    /// On a busy Mac the Simulator drops a quick drag now and then, even on a
    /// bare system slider. So drag again, but only pass once the words change.
    func slide(_ app: XCUIApplication, _ name: String, to place: CGFloat, until text: String) {
        for _ in 0..<3 {
            app.sliders[name].adjust(toNormalizedSliderPosition: place)
            if app.staticTexts[text].firstMatch.waitForExistence(timeout: 4) { return }
        }
        XCTFail("\(name) never reached \(text)")
    }
    func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = "flight-" + name
        image.lifetime = .keepAlways
        add(image)
    }
    /// Coming back during a call is for answering. Only Stop ends it.
    func testAnsweringDuringCall() {
        let app = open("--test-paired", "--test-signed-in", "--test-preview", "asking")
        visible(app, "Allow this step?")
        XCTAssertTrue(app.staticTexts["flight.ask"].label.contains("Send “Running ten minutes late” to Sam"))
        button(app, "flight.deny")
        button(app, "flight.stop")
        capture(app, "asking")
        button(app, "flight.allow").tap()
        visible(app, "You said yes.")
        button(app, "flight.stop")
        app.terminate()

        let talk = open("--test-paired", "--test-signed-in", "--test-preview", "question")
        defer { talk.terminate() }
        visible(talk, "flight.said")
        XCTAssertTrue(talk.staticTexts["flight.said"].label.hasSuffix("Which one should I book?"))
        let field = talk.descendants(matching: .any)["flight.reply"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertFalse(talk.buttons["flight.send"].isEnabled)
        capture(talk, "question")
        field.tap()
        field.typeText("The later one")
        button(talk, "flight.send").tap()
        visible(talk, "You wrote: The later one")
        button(talk, "flight.stop").tap()
        button(talk, "flight.start")
    }

    func testPairingRecovery() {
        let app=open("--test-paired","--test-signed-in","--test-repair","--test-missing")
        defer {app.terminate()}
        // The check runs by itself when setup isn't finished.
        visible(app,"Pair this iPhone again")
        button(app,"flight.repair")
        capture(app,"reconnect")
        button(app,"flight.repair").tap()
        // Nothing downloads before its owner says so.
        visible(app,"One small download")
        XCTAssertFalse(app.staticTexts["You’re all set"].exists)
        button(app,"flight.prepare").tap()
        visible(app,"You’re all set")
        button(app,"flight.finish")
        XCTAssertFalse(app.buttons["flight.start"].exists)
    }
    /// A failure names itself, says what to do and offers a private report.
    func testFaultExplainsItself() {
        let app=open("--test-paired","--test-signed-in","--test-not-found")
        defer {app.terminate()}
        connection(app,"flight.guide").tap()
        button(app,"flight.verify").tap()
        visible(app,"Restart to bring back controls")
        XCTAssertTrue(app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@","Step 1. Restart your iPhone")).firstMatch.waitForExistence(timeout:6))
        let details=button(app,"flight.fault.details")
        XCTAssertTrue(details.label.contains("ND-31"))
        XCTAssertGreaterThanOrEqual(details.frame.height,44)
        capture(app,"fault")
        details.tap()
        let report=app.staticTexts["flight.fault.report"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout:6))
        XCTAssertTrue(report.label.contains("greeting no-answer port 49152"))
        XCTAssertTrue(app.buttons["flight.fault.guide"].exists || app.links["flight.fault.guide"].exists)
        button(app,"flight.fault.share")
        button(app,"flight.fault.copy").tap()
        XCTAssertTrue(app.buttons["Copied"].firstMatch.waitForExistence(timeout:4))
        capture(app,"report")
        button(app,"flight.fault.done").tap()
        button(app,"flight.verify").tap()
        visible(app,"You’re all set")
        XCTAssertFalse(app.buttons["flight.fault.details"].exists)
    }
    func testGuestPairingAndAccountEntry() {
        let app = open()
        defer { app.terminate() }
        visible(app,"Your iPhone,\nby voice")
        XCTAssertFalse(app.buttons["flight.start"].exists)
        button(app,"flight.pair")
        capture(app,"guest")
        button(app,"flight.help").tap()
        button(app,"flight.done")
        capture(app,"help")
        button(app,"flight.done").tap()
        button(app,"flight.pair").tap()
        button(app,"flight.connect")
        visible(app,"Connect ChatGPT")
        visible(app,"Independent app. Sign-in may say Codex.")
        XCTAssertFalse(app.buttons["test.closeLogin"].exists)
        capture(app,"connect")
        XCTAssertFalse(app.staticTexts["OpenRouter"].exists,"The other ways are only for whoever asks")
        // The other two explain themselves before anything starts.
        button(app,"flight.options").tap()
        visible(app,"How they compare")
        capture(app,"options")
        button(app,"options.router").tap()
        button(app,"router.connect")
        capture(app,"openrouter")
        back(app, from: "OpenRouter")
        button(app,"options.local").tap()
        button(app,"local.start")
        capture(app,"local")
        button(app,"local.start").tap()
        visible(app,"Fitting it to your iPhone")
        capture(app,"local-setup")
        button(app,"flight.connect.other").tap()
        visible(app,"Connect ChatGPT")
        button(app,"flight.connect").tap()
        button(app,"test.closeLogin").tap()
        button(app,"flight.connect")
        XCTAssertFalse(app.buttons["flight.start"].exists)
    }
    func testKeyboardChoice() {
        let app = open("--test-paired", "--test-signed-in")
        button(app, "flight.settings").tap()
        button(app, "flight.keyboard").tap()
        let search = app.searchFields.firstMatch
        // iPhone Duo keeps the search field behind a button beside the page.
        if !search.waitForExistence(timeout: 3) { button(app, "Search").tap() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Turkish")
        button(app, "Turkish Q (PC)")
        capture(app, "keyboard-search")
        button(app, "Turkish Q (PC)").tap()
        XCTAssertTrue(button(app, "flight.keyboard").label.contains("Turkish Q (PC)"))
        button(app, "flight.keyboard").tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Tap the keys you see")).firstMatch.tap()
        XCTAssertTrue(button(app, "flight.keyboard").label.contains("On-screen keyboard"))
    }

    func testNiuMemoReadAndWorkspace() {
        let app = open("--test-paired", "--test-signed-in")
        button(app, "flight.memo").tap()
        XCTAssertFalse(app.textFields["memo.query"].exists)
        button(app, "memo.connect").tap()
        let workspace = button(app, "memo.workspace")
        XCTAssertFalse(app.textFields["memo.query"].exists, "A workspace must be chosen even when OAuth supplies a default.")
        workspace.tap()
        button(app, "Lab (lab)").tap()
        visible(app, "Recent approved memories")
        searchMemo(app, for: "trip")
        button(app, "memo.result").tap()
        XCTAssertTrue(app.staticTexts["memo.content"].waitForExistence(timeout: 5))
        visible(app, "A synthetic itinerary for UI checks.")
        button(app, "memo.search.back").tap()
        button(app, "memo.result")
        button(app, "memo.workspace").tap()
        button(app, "Sandbox (sandbox)").tap()
        visible(app, "No approved memories yet")
        XCTAssertFalse(app.buttons["memo.result"].exists)
        XCTAssertFalse(app.staticTexts["memo.content"].exists)
        searchMemo(app, for: "trip")
        visible(app, "No matches")
        button(app, "memo.done").tap()
        button(app, "flight.memo").tap()
        // Remember the last authorized choice rather than preferring the default on return.
        visible(app, "No approved memories yet")
        XCTAssertTrue(button(app, "memo.workspace").label.contains("Sandbox"))
    }

    func testNiuMemoCellularStart() {
        let app = open("--test-paired", "--test-signed-in", "--test-memo-single", "--test-preview", "cellular-start")
        visible(app, "Connect iPhone controls")
        XCTAssertFalse(app.buttons["flight.memo.instead"].exists)
    }

    func testNiuMemoHomeLibrary() {
        let app = open("--test-memo-single")
        XCTAssertTrue(app.buttons["flight.pair"].exists)
        XCTAssertFalse(app.buttons["flight.memo.voice"].exists)
        button(app, "flight.memo").tap()
        button(app, "memo.connect").tap()
        visible(app, "Recent approved memories")
        XCTAssertFalse(app.buttons["memo.voice"].exists)
        button(app, "memo.test.playback")
        button(app, "memo.done").tap()
        button(app, "flight.memo").tap()
        visible(app, "Recent approved memories")
        XCTAssertFalse(app.staticTexts["Search results"].exists)
    }

    func testNiuMemoInCallStatusOnly() {
        let app = open("--test-preview", "listening")
        XCTAssertTrue(app.staticTexts["flight.memo.status"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["flight.memo.ask"].exists)
        XCTAssertFalse(app.buttons["flight.memo"].exists)
    }

    func testNiuMemoSoloSave() {
        let app = open("--test-memo-single", "--test-memo-solo")
        button(app, "flight.memo").tap()
        button(app, "memo.connect").tap()
        button(app, "memo.enable.write").tap()
        button(app, "memo.new").tap()
        let title = app.textFields["memo.draft.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Trip")
        let editor = app.textViews["memo.draft.content"]
        editor.tap()
        editor.typeText("Meet at noon")
        XCTAssertFalse(app.buttons["memo.draft.review"].exists)
        // The keyboard can cover the save button until the page moves.
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -1.5)))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        button(app, "memo.draft.submit").tap()
        visible(app, "Memory saved in NiuMemo.")
        XCTAssertFalse(app.buttons["memo.review.web"].exists)
    }

    func testNiuMemoSubmitCallDraft() {
        let app = open("--test-memo-single", "--test-memo-call-draft")
        button(app, "flight.memo").tap()
        button(app, "memo.connect").tap()
        visible(app, "Recent approved memories")
        let write = button(app, "memo.enable.write")
        XCTAssertFalse(app.buttons["memo.new"].exists, "Reading is the default permission.")
        write.tap()
        button(app, "memo.new")
        turn(app, "memo.call.enabled", on: true)
        button(app, "memo.call.draft.review").tap()
        let editor = app.textViews["memo.draft.content"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "The synthetic call draft mentions a window seat.")
        XCTAssertFalse(app.buttons["memo.draft.submit"].exists)
        button(app, "memo.draft.review").tap()
        visible(app, "The synthetic call draft mentions a window seat.")
        XCTAssertFalse(app.staticTexts["memo.notice"].exists)
        button(app, "memo.draft.submit").tap()
        visible(app, "Proposal submitted. Your memory will appear after approval.")
        XCTAssertTrue(app.links["memo.review.web"].exists || app.buttons["memo.review.web"].exists)
    }

    func testNiuMemoCallMemoryConsent() {
        let app = open("--test-paired", "--test-signed-in", "-brain", "mix")
        button(app, "flight.memo").tap()
        button(app, "memo.connect").tap()
        XCTAssertFalse(app.switches["memo.call.enabled"].exists)
        button(app, "memo.workspace").tap()
        button(app, "Lab (lab)").tap()
        XCTAssertEqual(memoSwitch(app, "memo.call.enabled").value as? String, "0", "Sharing notes is the owner's choice.")
        turn(app, "memo.call.enabled", on: true)

        button(app, "memo.done").tap()
        button(app, "flight.memo").tap()
        XCTAssertEqual(memoSwitch(app, "memo.call.enabled").value as? String, "1")

        button(app, "memo.done").tap()
        button(app, "flight.memo").tap()
        button(app, "memo.workspace").tap()
        button(app, "Sandbox (sandbox)").tap()
        XCTAssertEqual(memoSwitch(app, "memo.call.enabled").value as? String, "0")
    }

    func testNiuMemoSkydiveNeedsOnlyCallMemoryConsent() {
        let app = open("--test-memo-single", "-brain", "skydive")
        button(app, "flight.memo").tap()
        button(app, "memo.connect").tap()
        turn(app, "memo.call.enabled", on: true)
        visible(app, "When this is on, OpenAI may receive some notes from this workspace during Skydive calls.")
    }

    func testNiuMemoCallDraftReview() {
        let app = open("--test-memo-single", "--test-memo-call-draft")
        button(app, "flight.memo").tap()
        button(app, "memo.connect").tap()
        button(app, "memo.enable.write").tap()
        turn(app, "memo.call.enabled", on: true)

        button(app, "memo.done").tap()
        button(app, "flight.memo").tap()
        button(app, "memo.call.draft.review").tap()
        let editor = app.textViews["memo.draft.content"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "The synthetic call draft mentions a window seat.")
        XCTAssertFalse(app.buttons["memo.draft.submit"].exists)
        button(app, "Discard draft").tap()
        XCTAssertFalse(app.buttons["memo.call.draft.review"].exists)

        turn(app, "memo.call.enabled", on: false)
        turn(app, "memo.call.enabled", on: true)
        button(app, "memo.done").tap()
        button(app, "flight.memo").tap()
        button(app, "memo.call.draft.discard").tap()
        XCTAssertFalse(app.buttons["memo.call.draft.review"].exists)
        XCTAssertFalse(app.textViews["memo.draft.content"].exists)
    }

    func testNiuMemoSensitiveVoiceDraftIsBlocked() {
        let app = open("--test-memo-single", "--test-memo-sensitive")
        button(app, "flight.memo").tap()
        button(app, "memo.connect").tap()
        button(app, "memo.enable.write").tap()
        turn(app, "memo.call.enabled", on: true)
        button(app, "memo.call.draft.review").tap()
        visible(app, "Keep passwords, credentials and other sensitive information out of NiuMemo.")
        XCTAssertFalse(app.textViews["memo.draft.content"].exists)
    }

    private func memoSwitch(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let control = app.switches[id].firstMatch
        find(app, control)
        reach(app, control)
        XCTAssertTrue(control.waitForExistence(timeout: 5) && control.isHittable && control.isEnabled, id)
        return control
    }

    /// Tap a switch and check that it turned. Like a drag in `slide`, a tap can
    /// get lost on a busy Mac. Tap again only while the old value still shows.
    private func turn(_ app: XCUIApplication, _ id: String, on: Bool) {
        let control = memoSwitch(app, id), wanted = on ? "1" : "0"
        XCTAssertEqual(control.value as? String, on ? "0" : "1", id)
        for _ in 0..<3 where control.value as? String != wanted {
            // The row's words belong to the switch but don't turn it.
            let knob = memoSwitch(app, id).switches.firstMatch
            (knob.exists ? knob : control).tap()
            let turned = expectation(for: NSPredicate(format: "value == %@", wanted), evaluatedWith: control)
            if XCTWaiter().wait(for: [turned], timeout: 4) == .completed { return }
            print("Lost tap on \(id)")
        }
        XCTAssertEqual(control.value as? String, wanted, id)
    }

    func testNiuMemoRevoke() {
        let app = open("--test-paired", "--test-signed-in")
        button(app, "flight.settings").tap()
        button(app, "settings.memo").tap()
        button(app, "memo.connect").tap()
        button(app, "memo.disconnect").tap()
        XCTAssertTrue(app.buttons["Disconnect"].waitForExistence(timeout: 5))
        // A wide screen shows the question as a bubble: no Cancel, tap beside it.
        if app.buttons["Cancel"].exists { button(app, "Cancel").tap() } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.95)).tap()
        }
        XCTAssertTrue(app.buttons["Disconnect"].waitForNonExistence(timeout: 5))
        button(app, "memo.workspace").tap()
        button(app, "Lab (lab)").tap()
        searchMemo(app, for: "revoked")
        visible(app, "NiuMemo access was revoked. Connect again to continue.")
        XCTAssertFalse(app.textFields["memo.query"].exists)
        button(app, "memo.connect").tap()
        button(app, "memo.disconnect").tap()
        button(app, "Disconnect").tap()
        button(app, "memo.connect")
        XCTAssertFalse(app.buttons["memo.workspace"].exists)
    }

    private func searchMemo(_ app: XCUIApplication, for query: String) {
        let field = app.textFields["memo.query"].firstMatch
        find(app, field)
        reach(app, field)
        XCTAssertTrue(field.exists)
        field.tap()
        field.typeText(query + "\n")
    }

    /// The choice, what it means and the model behind it have to agree.
    func testChoosingYourAI() {
        let app = open("--test-paired", "--test-signed-in")
        button(app, "flight.settings").tap()
        button(app, "settings.brain").tap()
        visible(app, "OpenAI hears you and sees your screen. Changes apply from the next call.")
        capture(app, "ai-skydive")
        button(app, "ai.mix").tap()
        visible(app, "Balanced")
        capture(app, "ai-mix")
        slide(app, "ai.tradeoff", to: 0, until: "Fastest")
        slide(app, "ai.tradeoff", to: 1, until: "Most careful")
        app.swipeUp()
        capture(app, "ai-mix-lower")
        button(app, "ai.hands").tap()
        visible(app, "Tested on an iPhone screen")
        capture(app, "ai-models")
        back(app, from: "Sees and taps")
        button(app, "ai.advanced").tap()
        button(app, "ai.model.test").tap()
        let elapsed = 1.2.formatted(.number.precision(.fractionLength(1)))
        visible(app, "Hit the target in \(elapsed) s.")
        capture(app, "ai-advanced")
        // Half a sentence of JSON is left out rather than sent.
        let json = app.descendants(matching: .any)["ai.json"].firstMatch
        for _ in 0..<3 where !json.isHittable { app.swipeUp() }
        json.tap()
        json.typeText("{\"top_p\":")
        visible(app, "Not valid JSON yet, so it’s left out.")
        json.typeText("0.9}")
        XCTAssertTrue(app.staticTexts["Not valid JSON yet, so it’s left out."].waitForNonExistence(timeout: 4))
        app.swipeDown()
        app.swipeUp()
        capture(app, "ai-advanced-lower")
        back(app, from: "Advanced")
        visible(app, "1 changed")
        back(app, from: "Your AI")
        XCTAssertTrue(button(app, "settings.brain").label.contains("OpenRouter"))
        capture(app, "ai-settings")
    }
    func testForegroundTouch() {
        let app = open("--test-paired")
        defer { app.terminate() }
        button(app,"flight.settings").tap()
        capture(app,"settings")
        button(app,"settings.connection").tap()
        button(app,"flight.test").tap()
        button(app,"Test one tap")
        capture(app,"tap")
        button(app,"Test one tap").tap()
        visible(app,"No verified tap","A positive transport response is not an actual tap")
        button(app,"Test one tap").tap()
        visible(app,"Testing")
        button(app,"Cancel").tap()
        visible(app,"Test stopped")
        button(app,"Test one tap").tap()
        visible(app,"Testing")
        app.images["Local touch target"].firstMatch.tap()
        visible(app,"Touch verified","Only the actual event can confirm")
        capture(app,"target")
        back(app, from: "Test one tap")
        // Setup checked the controls by itself when the app opened.
        button(app,"flight.connect")
    }
    func testCheckCannotStartSharing() {
        let app = open("--test-paired","--test-signed-in")
        defer { app.terminate() }
        if app.buttons["flight.skip"].exists { button(app,"flight.skip").tap() }
        connection(app,"flight.check").tap()
        visible(app,"iPhone connected")
        button(app,"flight.start")
        XCTAssertFalse(app.buttons["flight.stop"].exists)
        XCTAssertFalse(app.staticTexts["Share your screen"].exists)
    }
    func testErrorRecoveryAndSharingCancel() {
        let app = open("--test-paired","--test-signed-in","--test-error")
        defer { app.terminate() }
        if app.buttons["flight.skip"].exists { button(app,"flight.skip").tap() }
        if app.buttons["flight.dismiss"].exists {button(app,"flight.dismiss").tap()}
        visible(app,"Say it.\nIt taps.")
        button(app,"flight.start")
        capture(app,"ready")
        // The first call asks who may hear and see it. No starts nothing.
        button(app,"flight.start").tap()
        visible(app,"Before your first call")
        capture(app,"agree")
        button(app,"agree.no").tap()
        button(app,"flight.start").tap()
        XCTAssertFalse(app.staticTexts["Share your screen"].exists)
        button(app,"agree.yes").tap()
        visible(app,"Share your screen")
        capture(app,"sharing")
        let settings = app.buttons["flight.settings"].firstMatch
        XCTAssertTrue(!settings.exists || !settings.isHittable)
        button(app,"flight.stop").tap()
        // Once is enough.
        button(app,"flight.start").tap()
        visible(app,"Share your screen")
        XCTAssertFalse(app.buttons["agree.yes"].exists)
        button(app,"flight.stop").tap()
        button(app,"flight.start")
    }
}
