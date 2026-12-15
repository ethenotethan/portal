import XCTest

internal final class PortalOfflineSmokeUITests: XCTestCase {
    @MainActor
    internal func testConfiguredLaunchOpensChatWithOptionalNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        // This is a configured UI shell test, not a connection test.
        app.launchEnvironment = ["PORTAL_GATEWAY_URL": "http://127.0.0.1:9", "PORTAL_API_KEY": ""]
        app.launch()
        dismissNotificationPromptIfNeeded()

        let profile = app.buttons["portalProfileButton"]
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["portalFirstMessage"].firstMatch.exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        app.buttons["portalChatSearchButton"].tap()
        let searchField = app.textFields["portalChatSearchField"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("no-such-thread")
        XCTAssertTrue(app.staticTexts["No matching threads"].exists)
        app.buttons["portalChatSearchClear"].tap()
        XCTAssertTrue(searchField.waitForNonExistence(timeout: 5))
        app.buttons["portalChatSearchButton"].tap()
        XCTAssertTrue(app.staticTexts["Enter a keyword to find a thread."].waitForExistence(timeout: 5))
        app.buttons["portalChatSearchDone"].tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        profile.tap()
        XCTAssertTrue(app.staticTexts["Your assistant in Portal"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        app.buttons["portalHistoryButton"].tap()
        XCTAssertTrue(app.buttons["Current Chat"].waitForExistence(timeout: 5))
        app.buttons["Current Chat"].tap()

        app.buttons["portalAutopilotButton"].tap()
        XCTAssertTrue(app.staticTexts["Autopilot"].waitForExistence(timeout: 5))
        app.buttons["portalSurfaceBack"].tap()

        tapCenter(of: app.buttons["portalMoreButton"])
        for name in ["Settings", "Sessions", "Crons", "Activity", "Skills", "Feed", "Learning", "Graphs", "Files", "Artifacts"] {
            XCTAssertTrue(app.buttons[name].exists, "Missing clickout: \(name)")
        }
        XCTAssertFalse(app.buttons["Forum"].exists)
        app.buttons["Activity"].tap()
        XCTAssertTrue(app.staticTexts["Activity"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["portalSurfaceBack"].tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
    }

    @MainActor
    internal func testOnboardingRendersWithoutGatewaySecrets() throws {
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment = [
            // Keep this test hermetic: do not auto-configure gateway settings.
            "PORTAL_GATEWAY_URL": "",
            "PORTAL_API_KEY": "",
            "API_SERVER_KEY": ""
        ]
        app.launch()

        dismissNotificationPromptIfNeeded()

        XCTAssertTrue(
            app.staticTexts["Connect to your harness"].waitForExistence(timeout: 15),
            "Onboarding should render when no CI gateway secrets are provided"
        )
        XCTAssertTrue(app.buttons["connectButton"].waitForExistence(timeout: 5), "Connect button should be visible")

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "offline-onboarding"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    internal func testConnectedHomeComposerSendsAndResumes() throws {
        continueAfterFailure = false
        guard let endpoint = ProcessInfo.processInfo.environment["PORTAL_CHAT_FIXTURE_URL"],
              URL(string: endpoint)?.host == "127.0.0.1" else {
            XCTFail("Run with the dedicated loopback chat fixture")
            return
        }
        let application = XCUIApplication()
        application.launchArguments = ["--uitest"]
        application.launchEnvironment = ["PORTAL_GATEWAY_URL": endpoint, "PORTAL_API_KEY": ""]
        application.launch()
        dismissNotificationPromptIfNeeded()

        let firstComposer = application.descendants(matching: .any)["portalFirstMessage"].firstMatch
        XCTAssertTrue(firstComposer.waitForExistence(timeout: 15), application.debugDescription)
        firstComposer.tap()
        firstComposer.typeText("Portal first message fixture")
        application.buttons["portalFirstMessageSend"].tap()
        let thread = application.buttons["portalOpenThread"].firstMatch
        XCTAssertTrue(thread.waitForExistence(timeout: 5))
        XCTAssertTrue(application.staticTexts["portalRootTimestamp"].exists)
        let ownProfile = application.buttons["portalOwnProfile"].firstMatch
        XCTAssertTrue(ownProfile.exists)
        ownProfile.tap()
        XCTAssertTrue(application.staticTexts["Your profile in Portal"].waitForExistence(timeout: 5))
        application.buttons["Done"].tap()
        XCTAssertFalse(application.staticTexts["Fixture received your message"].exists)
        thread.tap()
        XCTAssertTrue(application.staticTexts["Fixture received your message"].waitForExistence(timeout: 30))
        XCTAssertTrue(
            application.descendants(matching: .any)["portalReplyTimestamp"].firstMatch
                .waitForExistence(timeout: 10)
        )
        let activity = application.buttons["portalThreadSessionActivity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 5))
        XCTAssertEqual(activity.label, "Session activity")
        XCTAssertEqual(activity.value as? String, "Collapsed")
        XCTAssertFalse(application.staticTexts["Activity"].exists)
        let flamechart = application.descendants(matching: .any)["portalThreadActivityFlamechart"].firstMatch
        XCTAssertFalse(flamechart.exists)
        activity.tap()
        XCTAssertTrue(flamechart.waitForExistence(timeout: 5))
        XCTAssertTrue(application.staticTexts["Activity"].exists)
        XCTAssertFalse(application.staticTexts["Agent Thought Graph"].exists)
        XCTAssertEqual(activity.value as? String, "Expanded")
        XCTAssertTrue(application.staticTexts["1 tools"].exists)
        XCTAssertTrue(application.descendants(matching: .any)["portalThreadReply"].firstMatch.exists)

        let activityPane = application.descendants(matching: .any)["portalThreadSessionActivityPane"].firstMatch
        let activityScroll = application.scrollViews["portalThreadActivityScroll"].firstMatch
        let activityViewport = activityScroll.exists ? activityScroll : activityPane
        let unlinkedRun = attachedRun(id: "unlinked-worker", in: activityPane)
        XCTAssertTrue(scroll(activityViewport, to: unlinkedRun), "Unlinked delegated work should be reachable in activity")
        unlinkedRun.tap()
        XCTAssertTrue(application.staticTexts["Unlinked fixture result"].waitForExistence(timeout: 5))
        application.buttons["Done"].tap()

        let linkedRun = attachedRun(id: "linked-worker", in: activityPane)
        XCTAssertTrue(scroll(activityViewport, to: linkedRun), "Linked delegated work should be reachable in activity")
        linkedRun.tap()
        let child = application.staticTexts["Transcript from the real child"]
        XCTAssertTrue(child.waitForExistence(timeout: 10), "A linked run should open the child conversation")
        XCTAssertFalse(application.staticTexts["Fixture received your message"].exists)
        application.buttons["portalReturnToChat"].tap()
        XCTAssertTrue(application.staticTexts["Fixture received your message"].waitForExistence(timeout: 10))
        XCTAssertFalse(child.exists)
        let reply = application.descendants(matching: .any)["portalThreadReply"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap()
        reply.typeText("Portal follow-up fixture")
        application.buttons["portalThreadReplySend"].tap()
        XCTAssertTrue(application.staticTexts["Fixture received your follow-up"].waitForExistence(timeout: 15))
        application.terminate()

        application.launch()
        XCTAssertTrue(thread.waitForExistence(timeout: 15))
        XCTAssertFalse(application.staticTexts["Fixture received your message"].exists)
        thread.tap()
        XCTAssertTrue(application.staticTexts["Fixture received your follow-up"].waitForExistence(timeout: 30))
        let relaunchedActivity = application.buttons["portalThreadSessionActivity"]
        let relaunchedFlamechart = application.descendants(matching: .any)["portalThreadActivityFlamechart"].firstMatch
        XCTAssertTrue(relaunchedActivity.waitForExistence(timeout: 5))
        relaunchedActivity.tap()
        XCTAssertTrue(relaunchedFlamechart.waitForExistence(timeout: 5), "Activity should replay gateway tool history")
        XCTAssertTrue(application.staticTexts["1 tools"].exists)
        relaunchedActivity.tap()
        XCTAssertEqual(application.staticTexts.matching(identifier: "Portal follow-up fixture").count, 1)
        XCTAssertEqual(application.staticTexts.matching(identifier: "Portal first message fixture").count, 1)

        application.buttons["portalCloseThread"].tap()
        firstComposer.tap()
        firstComposer.typeText("Unsent draft stays here")
        application.buttons["portalChatSearchButton"].tap()
        let searchField = application.textFields["portalChatSearchField"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("received your FOLLOW-UP")
        let match = application.buttons["portalChatSearchResult"].firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        match.tap()
        XCTAssertTrue(application.staticTexts["Fixture received your follow-up"].waitForExistence(timeout: 15))
        XCTAssertFalse(flamechart.exists)
        application.buttons["portalCloseThread"].tap()
        XCTAssertEqual(firstComposer.value as? String, "Unsent draft stays here")
    }

    @MainActor
    internal func testCommitmentReminderMountsOnlyOnItsSourceAcrossRelaunch() throws {
        continueAfterFailure = false
        let endpoint = try XCTUnwrap(ProcessInfo.processInfo.environment["PORTAL_REMINDER_FIXTURE_URL"])
        XCTAssertEqual(URL(string: endpoint)?.host, "127.0.0.1")
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment = ["PORTAL_GATEWAY_URL": endpoint, "PORTAL_API_KEY": "synthetic-portal-key",
                                 "PORTAL_REMINDER_FIXTURE_ROOTS": "1"]
        app.launch()
        dismissNotificationPromptIfNeeded()

        let roots = app.buttons.matching(identifier: "portalOpenThread")
        let source = roots.element(boundBy: 0)
        let sibling = roots.element(boundBy: 1)
        let attention = app.staticTexts.matching(identifier: "portalRootReminderStatus")
        let reminders = app.staticTexts.matching(identifier: "portalThreadReminder")
        let progress = app.staticTexts.matching(identifier: "portalThreadProgress")
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        XCTAssertTrue(sibling.exists)
        XCTAssertTrue(attention.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(attention.count, 1)
        XCTAssertFalse(reminders.firstMatch.exists, "The home view should not render private thread rows")
        XCTAssertEqual(attention.firstMatch.label, "Needs attention · 1 reminder")
        XCTAssertFalse(progress.firstMatch.exists)
        source.tap()
        XCTAssertTrue(reminders.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(reminders.count, 1)
        XCTAssertEqual(reminders.firstMatch.label, "Commitment reminder: Build a verified synthetic timer")
        XCTAssertEqual(app.staticTexts["portalThreadAttentionLabel"].label, "Needs Attention")
        XCTAssertTrue(progress.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(progress.count, 1)
        XCTAssertEqual(progress.firstMatch.label, "The synthetic timer tests passed.")
        XCTAssertEqual(app.staticTexts["portalThreadProgressLabel"].label, "Progress Update")
        let linked = app.buttons["portalLinkedCommitment"]
        XCTAssertTrue(linked.waitForExistence(timeout: 10))
        linked.tap()
        let resume = app.buttons["commitmentResume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        let desiredResult = app.staticTexts["commitmentDesiredResult"]
        XCTAssertEqual(desiredResult.label, "Build a verified synthetic timer")
        resume.tap()
        XCTAssertTrue(app.staticTexts["portalThreadCommitment"].waitForExistence(timeout: 10))
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "source-thread-progress-and-attention"
        evidence.lifetime = .keepAlways
        add(evidence)
        app.buttons["portalCloseThread"].tap()
        sibling.tap()
        XCTAssertTrue(app.buttons["portalThreadSessionActivity"].waitForExistence(timeout: 20))
        XCTAssertFalse(reminders.firstMatch.exists)
        XCTAssertFalse(progress.firstMatch.exists)
        let siblingCommitment = app.staticTexts["portalThreadCommitment"]
        XCTAssertTrue(siblingCommitment.waitForExistence(timeout: 10))
        XCTAssertEqual(siblingCommitment.label, "Review a separate synthetic task")
        app.terminate()

        app.launch()
        XCTAssertTrue(attention.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(attention.count, 1)
        source.tap()
        XCTAssertTrue(reminders.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(reminders.count, 1)
        XCTAssertTrue(progress.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(progress.count, 1)
    }

    @MainActor
    internal func testCommitmentFollowPersistsInItsPrivateThread() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let endpoint = try XCTUnwrap(env["PORTAL_FOLLOW_FIXTURE_URL"])
        let phase = try XCTUnwrap(env["PORTAL_FOLLOW_PHASE"])
        XCTAssertEqual(URL(string: endpoint)?.host, "127.0.0.1")
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment = ["PORTAL_GATEWAY_URL": endpoint, "PORTAL_API_KEY": "synthetic-portal-key",
                                 "PORTAL_REMINDER_FIXTURE_ROOTS": "1"]
        app.launch()
        dismissNotificationPromptIfNeeded()

        let follow = app.buttons["portalCommitmentFollow"]
        let mute = app.buttons["portalCommitmentMute"]
        let home = app.buttons["portalAutopilotButton"]
        let close = app.buttons["portalCloseThread"]
        let sibling = app.buttons.matching(identifier: "portalOpenThread").element(boundBy: 1)
        XCTAssertTrue(sibling.waitForExistence(timeout: 15))
        sibling.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        XCTAssertFalse(follow.exists)
        XCTAssertFalse(mute.exists)
        close.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        home.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                    "commitmentRow-", "Build a verified synthetic timer")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 25))
        row.tap()
        let resume = app.buttons["commitmentResume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        resume.tap()
        XCTAssertTrue(app.staticTexts["portalThreadCommitment"].waitForExistence(timeout: 15))
        XCTAssertTrue(follow.waitForExistence(timeout: 20), app.debugDescription)
        func expectButton(_ button: XCUIElement, _ label: String) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", label),
                                                        object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 20), .completed, button.debugDescription)
        }
        switch phase {
        case "opt-in":
            expectButton(follow, "Follow this Commitment")
            XCTAssertFalse(mute.exists)
            follow.tap()
            expectButton(follow, "Unfollow")
        case "mute":
            expectButton(mute, "Mute alerts")
            mute.tap()
            expectButton(mute, "Unmute alerts")
            expectButton(follow, "Unfollow")
        case "unmute":
            expectButton(mute, "Unmute alerts")
            let reminder = app.staticTexts["portalThreadReminder"]
            XCTAssertTrue(reminder.waitForExistence(timeout: 15))
            XCTAssertEqual(reminder.label, "Commitment reminder: Build a verified synthetic timer")
            XCTAssertEqual(app.staticTexts.matching(identifier: "portalThreadReminder").count, 1)
            mute.tap()
            expectButton(mute, "Mute alerts")
            expectButton(follow, "Unfollow")
        case "revoke":
            expectButton(follow, "Unfollow")
            expectButton(mute, "Mute alerts")
            follow.tap()
            expectButton(follow, "Follow this Commitment")
            XCTAssertFalse(mute.exists)
        case "read-back":
            expectButton(follow, "Follow this Commitment")
            XCTAssertFalse(mute.exists)
        default:
            XCTFail("Unknown follow phase: \(phase)")
        }
    }

    @MainActor
    internal func testRunningThreadSteersAndQueuesThroughItsComposer() throws {
        continueAfterFailure = false
        guard let endpoint = ProcessInfo.processInfo.environment["PORTAL_BUSY_THREAD_FIXTURE_URL"],
              URL(string: endpoint)?.host == "127.0.0.1" else {
            XCTFail("Run with the dedicated loopback busy-thread fixture")
            return
        }
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment = ["PORTAL_GATEWAY_URL": endpoint, "PORTAL_API_KEY": ""]
        app.launch()
        dismissNotificationPromptIfNeeded()

        let root = app.descendants(matching: .any)["portalFirstMessage"].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 15))
        root.tap()
        root.typeText("Plan a weekend trip")
        app.buttons["portalFirstMessageSend"].tap()
        let open = app.buttons["portalOpenThread"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Working"].waitForExistence(timeout: 10))
        open.tap()

        let steer = app.buttons["portalThreadSteer"]
        let queue = app.buttons["portalThreadReplySend"]
        XCTAssertTrue(steer.waitForExistence(timeout: 15))
        XCTAssertEqual(queue.label, "Queue")
        XCTAssertFalse(steer.isEnabled)
        let draft = app.descendants(matching: .any)["portalThreadReply"].firstMatch
        draft.tap()
        draft.typeText("Keep the trip car-free")
        steer.tap()
        XCTAssertTrue(app.staticTexts["Steering request accepted."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["The trip is car-free."].exists)

        draft.tap()
        draft.typeText("Make a packing list next")
        queue.tap()
        XCTAssertTrue(app.staticTexts["Follow-up queued."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["The trip is car-free."].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Packing list ready."].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts.matching(identifier: "Make a packing list next").count, 1)
        XCTAssertFalse(steer.exists)
        XCTAssertEqual(queue.label, "Send")
    }

    @MainActor
    private func attachedRun(id: String, in activityPane: XCUIElement) -> XCUIElement {
        activityPane.buttons["portalAttachedRun-\(id)"]
    }

    @MainActor
    private func scroll(_ scrollView: XCUIElement, to element: XCUIElement) -> Bool {
        guard scrollView.waitForExistence(timeout: 5) else { return false }
        for _ in 0..<12 {
            if element.exists && element.isHittable { return true }
            scrollView.swipeDown()
        }
        for _ in 0..<12 {
            if element.exists && element.isHittable { return true }
            scrollView.swipeUp()
        }
        return element.exists && element.isHittable
    }

    @MainActor
    private func tapCenter(of element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    @MainActor
    private func dismissNotificationPromptIfNeeded() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let dontAllowButton = springboard.buttons["Don’t Allow"]
        if dontAllowButton.waitForExistence(timeout: 3) {
            dontAllowButton.tap()
        } else {
            let allowButton = springboard.buttons["Allow"]
            if allowButton.waitForExistence(timeout: 1) {
                allowButton.tap()
            }
        }
    }
}
