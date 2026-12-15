import XCTest

internal final class PrivateDesktopChatUITests: XCTestCase {
    @MainActor
    internal func testCommitmentInspectionIsReadOnly() throws {
        let env = ProcessInfo.processInfo.environment
        let endpoint = try XCTUnwrap(env["PORTAL_DESKTOP_CHAT_FIXTURE_URL"])
        XCTAssertEqual(URL(string: endpoint)?.host, "127.0.0.1")
        let run = URL(fileURLWithPath: try XCTUnwrap(env["PORTAL_ACCEPTANCE_RUN"]))
        let home = run.appendingPathComponent("home").path
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment = ["PORTAL_GATEWAY_URL": endpoint, "PORTAL_API_KEY": "synthetic-portal-key",
                                 "SWIFT_TESTING_ENABLED": "1", "HOME": home, "CFFIXED_USER_HOME": home]
        app.launch()
        if !app.windows.firstMatch.exists { app.typeKey("n", modifierFlags: .command) }
        let composer = app.textViews["portalFirstMessage"]
        XCTAssertTrue(composer.waitForExistence(timeout: 20))
        composer.click()
        composer.typeText("Review Clock Out Cash In hardening and verify CI")
        composer.typeKey(.return, modifierFlags: [])
        try commitmentCheckpoint("setup", app: app, run: run)
        try commitmentCheckpoint("start", app: app, run: run)
        // Finalize the recorder before XCTest tears down the exact app/window, even on failure.
        defer { try? commitmentCheckpoint("stop", app: app, run: run) }

        let autopilot = app.buttons["portalAutopilotButton"]
        XCTAssertTrue(autopilot.waitForExistence(timeout: 10))
        autopilot.click()
        let cid = try String(contentsOf: run.appendingPathComponent("cid"), encoding: .utf8)
        let row = app.buttons["commitmentRow-\(cid)"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.click()
        let resume = app.buttons["commitmentResume"]
        // The old row resumes immediately; its editor was a separate ellipsis.
        // Open that editor on RED so the assertion detects the actual editable surface.
        if !resume.waitForExistence(timeout: 3) {
            let legacyEdit = app.buttons["Edit commitment"]
            if !legacyEdit.exists, app.buttons["portalAutopilotButton"].isHittable { app.buttons["portalAutopilotButton"].click() }
            if legacyEdit.waitForExistence(timeout: 3) { legacyEdit.click() }
        }
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        let sheet = app.sheets.containing(.button, identifier: "commitmentResume").firstMatch
        _ = try XCTUnwrap(sheet.exists ? sheet : nil)
        XCTAssertFalse(sheet.buttons["commitmentSave"].exists, "Inspection must not expose Save")
        XCTAssertEqual(sheet.textFields.count, 0)
        XCTAssertEqual(sheet.datePickers.count, 0)
        XCTAssertFalse(sheet.buttons["commitmentReconcile"].exists)
        XCTAssertFalse(sheet.buttons["commitmentAssociate"].exists)
        try assertCommitmentText(sheet, "commitmentStatus", contains: "Needs you")
        try assertCommitmentText(sheet, "commitmentBlocker", contains: "GitHub checks failed")
        try assertCommitmentText(sheet, "commitmentNextAction", contains: "/pull/97")
        try commitmentCheckpoint("summary", app: app, run: run)
        let details = sheet.buttons["commitmentShowDetails"]
        _ = try XCTUnwrap(details.exists ? details : nil)
        details.click()
        try assertCommitmentText(sheet, "commitmentCompletionEvidence", contains: "Synthetic CI report")
        let pr = sheet.links.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "clock-ci/pull/97", "clock-ci/pull/97")).firstMatch
        XCTAssertTrue(pr.waitForExistence(timeout: 5), sheet.debugDescription)
        try commitmentCheckpoint("evidence", app: app, run: run)
        resume.click()
        XCTAssertTrue(app.textViews["portalThreadReply"].waitForExistence(timeout: 15))
        let linked = app.buttons["portalLinkedCommitment"]
        XCTAssertTrue(linked.waitForExistence(timeout: 10))
        try commitmentCheckpoint("chat", app: app, run: run)
        linked.click()
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["commitmentSave"].exists)
        try commitmentCheckpoint("linked", app: app, run: run)
        resume.click()
        XCTAssertTrue(app.textViews["portalThreadReply"].waitForExistence(timeout: 15))
        try commitmentCheckpoint("returned", app: app, run: run)
    }

    @MainActor
    private func assertCommitmentText(_ sheet: XCUIElement, _ id: String, contains text: String) throws {
        let element = sheet.descendants(matching: .any)[id].firstMatch
        _ = try XCTUnwrap(element.waitForExistence(timeout: 5) ? element : nil, sheet.debugDescription)
        XCTAssertTrue(element.label.contains(text) || (element.value as? String)?.contains(text) == true,
                      element.debugDescription)
    }

    @MainActor
    private func commitmentCheckpoint(_ phase: String, app: XCUIApplication, run: URL) throws {
        let window = app.windows.containing(.textView, identifier: "portalFirstMessage").firstMatch
        let frame = (window.exists ? window : app.windows.firstMatch).frame
        let bounds = [frame.minX, frame.minY, frame.width, frame.height].map { String(Int($0)) }.joined(separator: " ")
        FileHandle.standardError.write(Data("PORTAL_CAPTURE_READY \(phase) \(bounds)\n".utf8))
        let path = run.appendingPathComponent(phase + ".go").path
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline && !FileManager.default.fileExists(atPath: path) {
            Thread.sleep(forTimeInterval: 0.08)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Missing supervisor checkpoint: \(phase)")
    }

    @MainActor
    internal func testSentBlockOpensThreadAndLayoutKeepsBothDrafts() throws {
        let endpoint = try XCTUnwrap(ProcessInfo.processInfo.environment["PORTAL_DESKTOP_CHAT_FIXTURE_URL"],
                                    "Run scripts/verify-chat-home-ui.py --macos on an unlocked Mac")
        XCTAssertEqual(URL(string: endpoint)?.host, "127.0.0.1")
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment = ["PORTAL_GATEWAY_URL": endpoint, "PORTAL_API_KEY": ""]
        app.launch()
        continueAfterFailure = false

        let home = app.textViews["portalFirstMessage"]
        XCTAssertTrue(home.waitForExistence(timeout: 20))
        let emptyHeight = home.frame.height
        home.click()
        home.typeText("Plan a quiet weekend.")
        home.typeKey(.return, modifierFlags: .shift)
        home.typeText("Include a walk and a picnic.")
        XCTAssertEqual(home.value as? String, "Plan a quiet weekend.\nInclude a walk and a picnic.")
        XCTAssertGreaterThan(home.frame.height, emptyHeight)
        XCTAssertFalse(app.buttons["portalOpenThread"].exists)
        home.typeKey(.return, modifierFlags: [])

        let block = app.staticTexts["portalSentMessage"].firstMatch
        XCTAssertTrue(block.waitForExistence(timeout: 8))
        home.click()
        home.typeText("Unsent home draft")
        block.click()

        let reply = app.textViews["portalThreadReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Start with the park."].waitForExistence(timeout: 15))
        reply.click()
        reply.typeText("Bring a blanket.")
        reply.typeKey(.return, modifierFlags: .shift)
        reply.typeText("And some fruit.")
        let replyDraft = "Bring a blanket.\nAnd some fruit."
        XCTAssertEqual(reply.value as? String, replyDraft)

        let divider = app.descendants(matching: .any)["portalThreadDivider"].firstMatch
        XCTAssertTrue(divider.waitForExistence(timeout: 5))
        let sideWidth = reply.frame.width
        let handle = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: -48, dy: 0)))
        let resizedWidth = reply.frame.width
        XCTAssertGreaterThan(resizedWidth, sideWidth)

        let expand = app.buttons["portalExpandThread"]
        expand.click()
        XCTAssertGreaterThan(reply.frame.width, resizedWidth)
        XCTAssertEqual(reply.value as? String, replyDraft)
        expand.click()
        XCTAssertEqual(reply.frame.width, resizedWidth, accuracy: 2)
        XCTAssertEqual(reply.value as? String, replyDraft)
        XCTAssertEqual(home.value as? String, "Unsent home draft")
        reply.click()
        reply.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["The picnic is packed."].waitForExistence(timeout: 15))
        app.buttons["portalCloseThread"].click()
        XCTAssertEqual(home.value as? String, "Unsent home draft")
        XCTAssertEqual(app.buttons.matching(identifier: "portalOpenThread").count, 1)

        app.terminate()
        app.launch()
        XCTAssertTrue(block.waitForExistence(timeout: 15))
        block.click()
        XCTAssertTrue(app.staticTexts["The picnic is packed."].waitForExistence(timeout: 15))
    }
}
