import Foundation
import Testing
@testable import Portal

internal struct PrivateChatThreadTests {
    @Test internal func keywordSearchFindsRootsAndCachedRepliesInNewestThreadOrder() throws {
        var threads = PrivateChatThreads()
        let firstRoot = threads.addRoot("Café opening hours")
        let secondRoot = threads.addRoot("Weekend plans")
        let first = try #require(firstRoot)
        let second = try #require(secondRoot)
        _ = threads.addRoot("Nothing to match")
        let replies = [ChatMessage(role: .assistant, content: String(repeating: "A ", count: 100) + "The café closes at six.")]
        let results = threads.search("  CAFE\n") { root in root.id == second.id ? replies : [] }
        #expect(results.map(\.id) == [second.id, first.id])
        let snippet = try #require(results.first?.snippet)
        #expect(snippet.hasPrefix("…"))
        #expect(snippet.contains("The café closes at six."))
        #expect(results.last?.snippet == nil)
    }

    @Test internal func keywordSearchIgnoresBlankQueriesAndNonConversationalContent() throws {
        var threads = PrivateChatThreads()
        let ordinaryRoot = threads.addRoot("Ordinary prompt")
        let unsentRoot = threads.addRoot("Unsent orchard note")
        let root = try #require(ordinaryRoot)
        let other = try #require(unsentRoot)
        #expect(threads.search(" \n ") { _ in
            Issue.record("A blank query must not search replies")
            return []
        }.isEmpty)
        let messages = [
            ChatMessage(role: .user, content: root.text),
            ChatMessage(role: .assistant, content: "Normal reply", reasoning: "orchard"),
            ChatMessage(role: .user, content: "[ASYNC DELEGATION BATCH COMPLETE — deleg_fixture]\nA background fan-out unit you dispatched earlier found an orchard"),
        ]
        #expect(threads.search("orchard") { $0.id == root.id ? messages : [] }.map(\.id) == [other.id])
        #expect(threads.search("no hit") { _ in messages }.isEmpty)
    }

    @MainActor
    @Test internal func replySearchFindsPreviouslyOpenedThreadAfterSwitchingToAnotherRoot() async throws {
        var threads = PrivateChatThreads()
        let orchard = threads.addRoot("Orchard inventory")
        let lighthouse = threads.addRoot("Lighthouse inventory")
        let orchardID = try #require(orchard?.id)
        let lighthouseID = try #require(lighthouse?.id)
        let orchardKey = "orchard-\(UUID())"
        let lighthouseKey = "lighthouse-\(UUID())"
        threads.bindRuntime("orchard-original", to: orchardID)
        threads.bindRuntime("lighthouse-original", to: lighthouseID)
        threads.resolveStableID(orchardKey, forRuntime: "orchard-original")
        threads.resolveStableID(lighthouseKey, forRuntime: "lighthouse-original")

        let backend = LiveSwitchBackendSpy()
        backend.runtimeIDBySession[orchardKey] = "orchard-current"
        backend.runtimeIDBySession[lighthouseKey] = "lighthouse-current"
        backend.historyBySession[lighthouseKey] = [
            ["role": AnyCodable("user"), "text": AnyCodable("Lighthouse inventory")],
            ["role": AnyCodable("assistant"), "text": AnyCodable("Copper lantern is ready")]
        ]
        let chat = ChatViewModel()
        chat.setGatewayClient(backend)
        func search(_ text: String) -> [PrivateChatThreads.SearchResult] {
            threads.search(text) { root in
                guard let key = root.sessionKey else { return [] }
                return chat.cachedPrivateThreadMessages(for: key)
            }
        }

        let lighthouseOpened = await chat.selectPrivateThread(key: lighthouseKey, freshRuntime: nil)
        try #require(lighthouseOpened)
        try #require(search("copper lantern").map(\.id) == [lighthouseID])
        let orchardMatch = try #require(search("Orchard inventory").first?.root.sessionKey)
        let orchardOpened = await chat.selectPrivateThread(key: orchardMatch, freshRuntime: nil)
        try #require(orchardOpened)

        let results = search("copper lantern")
        #expect(results.map(\.id) == [lighthouseID])
        #expect(results.first?.snippet == "Copper lantern is ready")
        #expect(chat.currentSessionID == "orchard-current")
        #expect(backend.resumedKeys == [lighthouseKey, orchardKey])
    }

    #if os(macOS)
    @MainActor @Test internal func desktopComposerGrowsForWrappedAndPastedTextAndCapsItsHeight() {
        let measure = DesktopPrivateChatComposer.editorHeight
        let empty = measure("", 260)
        #expect(measure("A short draft", 260) == empty)
        #expect(measure("A short draft\n", 260) > empty)
        let wrapped = String(repeating: "a short sentence ", count: 6)
        #expect(measure(wrapped, 160) > measure(wrapped, 550))
        let six = Array(repeating: "A line", count: 6).joined(separator: "\n")
        #expect(measure(six, 260) > empty)
        #expect(measure(six + "\n" + six, 260) == measure(six, 260))
    }
    #endif
    @Test @MainActor internal func privateRegistrationSendsOnlyScopedFieldsAndRequiresScopedAck() async throws {
        let installation = try #require(UUID(uuidString: "FEED0000-0000-4000-8000-000000000001"))
        let scope = notificationScope()
        let token = String(repeating: "a", count: 64)
        var calls = [PrivatePushRegistrationRPC.Operation]()
        let result = try await PrivatePushRegistrationRPC.register(
            token: token, platform: "ios", bundleID: "com.test.portal", installationID: installation,
            scope: scope, isCurrent: { true }, nextGeneration: { 1 },
            call: { method, params in
                calls.append(method)
                if method == .capabilities {
                    #expect(params == nil)
                    return try self.rpcResponse(#"{"capability_names":["push.private_commitments.v2"]}"#)
                }
                let fields = try #require(params)
                #expect(fields["registration_generation"]?.intValue == 1)
                #expect(fields.filter { $0.key != "registration_generation" }.mapValues(\.stringValue) == [
                    "token": token, "platform": "ios", "bundle_id": "com.test.portal",
                    "installation_id": "feed0000-0000-4000-8000-000000000001", "gateway_scope": scope,
                ])
                return try self.rpcResponse(#"{"registered":true,"private_commitments":true,"apns_configured":false,"registration_generation":1}"#)
            }
        )
        #expect(calls == [.capabilities, .register])
        #expect(result == .registered(apnsConfigured: false))

        await #expect(throws: GatewayError.self) {
            _ = try await PrivatePushRegistrationRPC.register(
                token: token, platform: "ios", bundleID: "com.test.portal", installationID: installation,
                scope: scope, isCurrent: { true }, nextGeneration: { 1 },
                call: { method, _ in
                    if method == .capabilities {
                        return try self.rpcResponse(#"{"capability_names":["push.private_commitments.v2"]}"#)
                    }
                    return try self.rpcResponse(#"{"registered":true,"apns_configured":true}"#)
                }
            )
        }
    }

    @Test @MainActor internal func privateRegistrationSkipsLegacyAndSupersededConnections() async throws {
        for superseded in [false, true] {
            var current = true
            var calls = [PrivatePushRegistrationRPC.Operation]()
            let result = try await PrivatePushRegistrationRPC.register(
                token: String(repeating: "a", count: 64), platform: "ios", bundleID: "com.test.portal",
                installationID: UUID(), scope: notificationScope(), isCurrent: { current }, nextGeneration: { 1 },
                call: { method, _ in
                    calls.append(method)
                    current = !superseded
                    return try self.rpcResponse(superseded
                        ? #"{"capability_names":["push.private_commitments.v2"]}"#
                        : #"{"capability_names":["push.register"]}"#)
                }
            )
            #expect(result == .notRegistered)
            #expect(calls == [.capabilities])
        }
    }

    @Test @MainActor internal func privateRevocationRequiresMatchingScopedReceipt() async throws {
        for receipt in [
            #"{"removed":false}"#,
            #"{"removed":false,"private_commitments":true,"registration_generation":7}"#,
            #"{"removed":true,"private_commitments":true,"registration_generation":6}"#,
        ] {
            let confirmed = try await PrivatePushRegistrationRPC.revoke(
                installationID: UUID(), scope: notificationScope(), generation: 7, isCurrent: { true },
                call: { method, params in
                    if method == .capabilities {
                        return try self.rpcResponse(#"{"capability_names":["push.private_commitments.v2"]}"#)
                    }
                    #expect(method == .unregister)
                    #expect(params?["token"] == nil)
                    #expect(params?["registration_generation"]?.intValue == 7)
                    return try self.rpcResponse(receipt)
                }
            )
            #expect(confirmed == receipt.contains(#""registration_generation":7"#))
        }
    }

    @Test @MainActor internal func unconfirmedRemovalRetainsFenceAcrossRelaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let installation = UUID()
        let gateway = UUID()
        let scope = notificationScope(gateway)
        let target = PushRegistrationService.Target(gatewayID: gateway, connectionID: UUID(), token: "00", scope: scope)
        let service = PushRegistrationService(installationID: installation, lifecycleURL: file)
        #expect(try service.nextRegistration(for: target) == 1)
        let offline = await service.confirmRemoval(gatewayID: gateway, scope: scope, client: nil, isCurrent: { false })
        #expect(!offline)

        let relaunched = PushRegistrationService(installationID: installation, lifecycleURL: file)
        #expect(throws: CocoaError.self) { try relaunched.nextRegistration(for: target) }
        let wrongScope = await relaunched.confirmRemoval(gatewayID: gateway, scope: notificationScope()) { _ in
            Issue.record("Revoked using a different address")
            return true
        }
        #expect(!wrongScope)
        let confirmed = await relaunched.confirmRemoval(gatewayID: gateway, scope: scope) { generation in
            #expect(generation == 3)
            return true
        }
        #expect(confirmed)
    }

    private func rpcResponse(_ result: String) throws -> JSONRPCResponse {
        try JSONDecoder().decode(JSONRPCResponse.self,
                                 from: Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\(result)}".utf8))
    }

    @Test internal func notificationRouteWaitsForColdLaunchAndIsConsumedOnce() throws {
        let gateway = notificationScope()
        let route = try #require(PrivateThreadNotificationRoute(payload: notificationPayload(gateway: gateway)))
        var inbox = PrivateThreadNotificationInbox()
        let now = ContinuousClock.now
        inbox.stage(route, now: now)
        #expect(inbox.take(gateway: gateway, ready: false, now: now) == nil)
        #expect(inbox.take(gateway: gateway, ready: true, now: now) == route)
        #expect(inbox.take(gateway: gateway, ready: true, now: now) == nil)
    }

    @Test internal func notificationRouteDropsOtherGatewaysAndExpiredTaps() throws {
        let id = UUID()
        let gateway = notificationScope(id)
        let route = try #require(PrivateThreadNotificationRoute(payload: notificationPayload(gateway: gateway)))
        var inbox = PrivateThreadNotificationInbox()
        let now = ContinuousClock.now
        inbox.stage(route, now: now)
        #expect(inbox.take(gateway: notificationScope(), ready: false, now: now) == nil)
        #expect(inbox.take(gateway: gateway, ready: true, now: now) == nil)
        inbox.stage(route, now: now)
        let edited = PrivateThreadNotificationRoute.scopeToken(gatewayID: id, address: "https://another.example")
        #expect(inbox.take(gateway: edited, ready: true, now: now) == nil)
        inbox.stage(route, now: now)
        #expect(inbox.take(gateway: gateway, ready: true, now: now + .seconds(31)) == nil)
    }

    @Test internal func notificationRouteKeepsOnlyLatestTapAndRejectsInvalidPayloads() throws {
        let gateway = notificationScope()
        let older = try #require(PrivateThreadNotificationRoute(payload: notificationPayload(gateway: gateway)))
        var payload = notificationPayload(gateway: gateway)
        payload["source_session_id"] = "another-source"
        let latest = try #require(PrivateThreadNotificationRoute(payload: payload))
        var inbox = PrivateThreadNotificationInbox()
        let now = ContinuousClock.now
        inbox.stage(older, now: now)
        inbox.stage(latest, now: now)
        #expect(inbox.take(gateway: gateway, ready: true, now: now) == latest)
        for source in ["", " source", "a/b", String(repeating: "a", count: 257)] {
            payload["source_session_id"] = source
            #expect(PrivateThreadNotificationRoute(payload: payload) == nil)
        }
        payload = notificationPayload(gateway: gateway)
        payload["portal_route"] = "future_v2"
        #expect(PrivateThreadNotificationRoute(payload: payload) == nil)
        payload = notificationPayload(gateway: gateway)
        payload["gateway_scope"] = "not-a-scope-token"
        #expect(PrivateThreadNotificationRoute(payload: payload) == nil)
    }

    private func notificationScope(_ gateway: UUID = UUID()) -> String {
        PrivateThreadNotificationRoute.scopeToken(gatewayID: gateway, address: "https://gateway.example")
    }

    private func notificationPayload(gateway: String) -> [AnyHashable: Any] {
        ["portal_route": "private_thread_v1", "gateway_scope": gateway,
         "source_session_id": "commitment-source-a"]
    }

    @Test internal func modelConfirmationPrefersGatewayCopyAndFallsBackToTheModelName() {
        let choice = PrivateChatModelChoice(id: "openrouter/deepseek/deepseek-v4-pro", provider: "fixture")
        let custom = ModelSwitchOutcome(
            value: "",
            warning: "",
            confirmRequired: true,
            confirmMessage: "This provider has a surcharge. Continue?"
        )
        let missing = ModelSwitchOutcome(value: "", warning: "", confirmRequired: true, confirmMessage: "")

        #expect(choice.confirmationText(custom) == "This provider has a surcharge. Continue?")
        #expect(choice.confirmationText(missing) == "Switching to DeepSeek v4 Pro may be expensive. Continue?")
    }

    @Test internal func rootsKeepTheirTimestampAndModelAcrossReloadWithoutDatingLegacyRows() throws {
        let legacy = Data(#"{"roots":[{"id":"68A45B15-960F-4CE7-AB7B-179967015BC0","text":"Legacy","replyCount":0}]}"#.utf8)
        var threads = try JSONDecoder().decode(PrivateChatThreads.self, from: legacy)
        #expect(threads.roots.first?.sentAt == nil)
        let date = Date(timeIntervalSince1970: 1_775_000_000)
        let choice = PrivateChatModelChoice(id: "fixture-model", provider: "fixture-provider")
        let added = threads.addRoot("First line\nSecond line", model: choice, now: date)
        let root = try #require(added)
        let restored = try JSONDecoder().decode(PrivateChatThreads.self, from: JSONEncoder().encode(threads))
        #expect(restored.roots.last?.sentAt == date)
        #expect(restored.roots.last?.model == choice)
        #expect(restored.roots.last?.text == "First line\nSecond line")
        #expect(root.status(pending: false, running: false, failed: false) == .notSent)
        #expect(root.status(pending: true, running: false, failed: false) == .sending)
        #expect(root.status(pending: true, running: true, failed: false) == .working)
        #expect(root.status(pending: false, running: false, failed: true) == .needsAttention)
        threads.bindRuntime("runtime", to: root.id)
        threads.recordReplyCount(1, forSession: "runtime")
        #expect(threads.roots.last?.status(pending: false, running: false, failed: false) == .replied)
    }

    @Test internal func resumedMessagesKeepWireDatesAndDoNotInventMissingDates() throws {
        let date = Date(timeIntervalSince1970: 1_775_000_000.25)
        let history = ChatViewModel.parseHistoryMessages([
            ["role": AnyCodable("user"), "text": AnyCodable("Question")],
            ["role": AnyCodable("assistant"), "text": AnyCodable("Answer"), "timestamp": AnyCodable(date.timeIntervalSince1970)]
        ])
        #expect(history.count == 2)
        #expect(history.first?.sentAt == nil)
        #expect(history.last?.sentAt == date)
        let restored = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(history))
        #expect(restored.last?.sentAt == date)
    }

    @MainActor
    @Test internal func busyActionsUseOnlyTheSelectedRunningThreadAndDoNotStartAnotherTurn() async throws {
        let backend = VoiceBackendSpy()
        let chat = ChatViewModel()
        chat.setGatewayClient(backend)
        let a = "busy-a-\(UUID())"
        let b = "busy-b-\(UUID())"
        defer {
            ChatHistoryStore.shared.deleteMessages(forSession: a)
            ChatHistoryStore.shared.deleteMessages(forSession: b)
        }
        try await chat.submitPrivateRoot("Root A", runtimeID: a, using: backend)
        try await chat.submitPrivateRoot("Root B", runtimeID: b, using: backend)
        _ = chat.beginSwitchToSession(key: a)
        let original = chat.messages.map(\.id)
        await #expect(throws: GatewayError.self) {
            try await chat.submitPrivateBusyReply("Wrong thread", expectedKey: b, action: .steer)
        }
        let steer = try await chat.submitPrivateBusyReply("  Change direction  ", expectedKey: a, action: .steer)
        let queue = try await chat.submitPrivateBusyReply("Do this next", expectedKey: a, action: .queue)
        #expect(steer == .steerAccepted)
        #expect(queue == .queued)
        #expect(backend.busyReplies.map(\.0) == [a, a])
        #expect(backend.busyReplies.map(\.1) == ["Change direction", "Do this next"])
        #expect(backend.busyReplies.map(\.2) == [.steer, .queue])
        #expect(backend.submittedPrompts.map(\.sessionID) == [a, b])
        #expect(chat.messages.map(\.id) == original)
        #expect(chat.isStreaming)
    }

    @Test internal func commitmentSourceRoutesByExactDurableIdentity() throws {
        var threads = PrivateChatThreads()
        let firstRoot = threads.addRoot("Same question")
        let secondRoot = threads.addRoot("Same question")
        let first = try #require(firstRoot)
        let second = try #require(secondRoot)
        threads.bindRuntime("live-a", to: first.id)
        threads.bindRuntime("live-b", to: second.id)
        threads.resolveStableID("durable-a", forRuntime: "live-a")
        threads.resolveStableID("durable-b", forRuntime: "live-b")
        #expect(threads.rootID(forCommitmentSource: "durable-b") == second.id)
        #expect(threads.rootID(forCommitmentSource: "live-b") == nil)
        #expect(threads.rootID(forCommitmentSource: "Same question") == nil)
        #expect(threads.rootID(forCommitmentSource: "") == nil)

        let addedDuplicate = threads.addRoot("Duplicate durable identity")
        let duplicateRoot = try #require(addedDuplicate)
        threads.bindRuntime("live-c", to: duplicateRoot.id)
        threads.resolveStableID("durable-b", forRuntime: "live-c")
        #expect(threads.rootID(forCommitmentSource: "durable-b") == nil)
    }

    @MainActor
    @Test internal func interleavedNoToolRepliesAndFollowUpStayInTheirOwnThreads() async throws {
        let backend = VoiceBackendSpy()
        let chat = ChatViewModel()
        chat.setGatewayClient(backend)
        let a = "thread-a-\(UUID())"
        let b = "thread-b-\(UUID())"
        defer {
            ChatHistoryStore.shared.deleteMessages(forSession: a)
            ChatHistoryStore.shared.deleteMessages(forSession: b)
        }
        let firstCounts = chat.privateThreadReplies
        #expect(firstCounts.isEmpty)
        try await chat.submitPrivateRoot("First question", runtimeID: a, using: backend)
        try await chat.submitPrivateRoot("Second question", runtimeID: b, using: backend)
        _ = chat.beginSwitchToSession(key: a)
        chat.receiveGatewayEventForTesting(.toolStart(payload: ToolStartPayload(toolID: "a-tool", name: "Read", context: "")), sessionID: a)
        chat.receiveGatewayEventForTesting(.toolStart(payload: ToolStartPayload(toolID: "b-tool", name: "Read", context: "")), sessionID: b)
        chat.receiveGatewayEventForTesting(.toolStart(payload: ToolStartPayload(toolID: "unscoped", name: "Read", context: "")), sessionID: nil)
        #expect(chat.privateThreadActivity(expectedKey: a)?.live == true)
        #expect(chat.privateThreadActivity(expectedKey: a)?.tools.map(\.id) == ["a-tool"])
        let live = try #require(chat.privateThreadActivity(expectedKey: a)?.graph.turns.last)
        #expect(live.nodes.map(\.id) == ["a-tool"])
        #expect(chat.privateThreadActivity(expectedKey: a)?.graph.liveTurnID == live.id)
        chat.receiveGatewayEventForTesting(.messageComplete(payload: .from(["text": AnyCodable("Second answer")])), sessionID: b)
        chat.receiveGatewayEventForTesting(.messageComplete(payload: .from(["text": AnyCodable("First answer")])), sessionID: a)
        #expect(chat.messages.map(\.content) == ["First question", "First answer"])
        #expect(chat.privateThreadReplies[a] == 1)
        #expect(chat.privateThreadReplies[b] == 1)
        #expect(chat.privateThreadActivity(expectedKey: a)?.messages.map(\.content) == ["First question", "First answer"])
        #expect(chat.privateThreadActivity(expectedKey: a)?.messages.last?.toolCalls.map(\.id) == ["a-tool"])
        #expect(chat.privateThreadActivity(expectedKey: b) == nil)
        let recorded = try #require(chat.privateThreadActivity(expectedKey: a)?.graph)
        #expect(recorded.turns.map(\.id) == [live.id])
        #expect(recorded.turns.flatMap(\.nodes).map(\.id) == ["a-tool"])
        #expect(recorded.liveTurnID == nil)
        chat.inputText = "Go on"
        await chat.submitPrivateReply(expectedKey: a)
        #expect(backend.submittedPrompts.map(\.sessionID) == [a, b, a])
        #expect(backend.submittedPrompts.map(\.text) == ["First question", "Second question", "Go on"])

        // A fresh offscreen completion can be opened before its detached disk
        // save lands. Its in-memory transcript must still carry the timestamp.
        _ = chat.beginSwitchToSession(key: b)
        #expect(chat.messages.map(\.content) == ["Second question", "Second answer"])
        #expect(chat.messages.last?.sentAt != nil)
    }

    @MainActor
    @Test internal func lateWorkerSettlesOnOriginalTurnWhileSiblingIsSelected() async throws {
        let backend = VoiceBackendSpy()
        let chat = ChatViewModel()
        chat.setGatewayClient(backend)
        let parent = "parent-\(UUID())"
        let sibling = "sibling-\(UUID())"
        try await chat.submitPrivateRoot("Dispatch", runtimeID: parent, using: backend)
        _ = chat.beginSwitchToSession(key: parent)
        func send(_ type: String, _ fields: [String: String], session: String?) {
            let payload = AnyCodable(any: fields)
            chat.receiveGatewayEventForTesting(.from(type: type, payload: payload), sessionID: session)
        }
        let worker = ["subagent_id": "worker", "child_session_id": "durable-child"]
        chat.receiveGatewayEventForTesting(.toolStart(payload: .init(toolID: "dispatch", name: "delegate_task", context: "")), sessionID: parent)
        send("subagent.start", worker, session: parent)
        let original = try #require(chat.privateThreadActivity(expectedKey: parent)?.graph.turns.last)
        #expect(original.nodes.first { $0.agentID == "worker" }?.parentIDs == ["dispatch"])

        try await chat.submitPrivateRoot("Unrelated", runtimeID: sibling, using: backend)
        _ = chat.beginSwitchToSession(key: sibling)
        chat.receiveGatewayEventForTesting(.messageComplete(payload: .from(["text": AnyCodable("Dispatched")])), sessionID: parent)
        send("subagent.complete", ["subagent_id": "worker", "status": "failed"], session: sibling)
        send("subagent.complete", ["subagent_id": "worker", "status": "failed"], session: nil)
        send("subagent.tool", ["subagent_id": "worker", "tool_name": "read_file"], session: parent)
        send("subagent.complete", ["subagent_id": "worker", "status": "completed"], session: parent)
        #expect(chat.privateThreadActivity(expectedKey: sibling)?.messages.flatMap(\.attachedRuns).isEmpty == true)
        #expect(chat.privateThreadActivity(expectedKey: sibling)?.graph.turns.isEmpty == true)

        _ = chat.beginSwitchToSession(key: parent)
        let activity = try #require(chat.privateThreadActivity(expectedKey: parent))
        #expect(!activity.live)
        let settled = try #require(activity.graph.turns.first { $0.id == original.id })
        #expect(settled.toolCount == 2)
        #expect(settled.nodes.first { $0.agentID == "worker" }?.isComplete == true)
        #expect(settled.nodes.first { $0.ownerAgentID == "worker" }?.name == "read_file")
        let run = try #require(activity.messages.first { $0.id == original.id }?.attachedRuns.first)
        #expect(run.status == .completed)
        #expect(run.childSessionID == "durable-child")
        #expect(run.ownerSessionID == parent)
    }

    @MainActor
    @Test internal func reopenByStableKeyRendersEachAuthoredMessageOnce() async {
        let backend = LiveSwitchBackendSpy()
        let key = "durable-\(UUID())"
        let oldRuntime = "old-\(UUID())"
        let newRuntime = "new-\(UUID())"
        backend.runtimeIDBySession[key] = newRuntime
        backend.historyBySession[key] = [
            ["role": AnyCodable("user"), "text": AnyCodable("Root"), "row_id": AnyCodable(1)],
            ["role": AnyCodable("tool"), "name": AnyCodable("read_file")],
            ["role": AnyCodable("assistant"), "text": AnyCodable("Answer"), "row_id": AnyCodable(2)],
            ["role": AnyCodable("user"), "text": AnyCodable("Follow-up"), "row_id": AnyCodable(3)],
            ["role": AnyCodable("assistant"), "text": AnyCodable("Second answer"), "row_id": AnyCodable(4)],
            ["role": AnyCodable("user"), "text": AnyCodable("Follow-up"), "row_id": AnyCodable(5)]
        ]
        let chat = ChatViewModel()
        chat.setGatewayClient(backend)
        let opened = await chat.selectPrivateThread(key: key, freshRuntime: oldRuntime)
        #expect(opened)
        #expect(backend.resumedKeys == [key])
        #expect(chat.currentSessionID == newRuntime)
        #expect(chat.privateThreadActivity(expectedKey: key)?.messages.contains { $0.content == "Answer" } == true)
        #expect(chat.privateThreadActivity(expectedKey: oldRuntime) == nil)
        let activity = chat.privateThreadActivity(expectedKey: key)?.graph
        #expect(activity?.turns.map(\.prompt) == ["Root"])
        #expect(activity?.turns.flatMap(\.nodes).map(\.name) == ["read_file"])
        #expect(activity?.liveTurnID == nil)
        #expect(PrivateChatThreads.replies(in: chat.messages).map(\.content) ==
                ["Answer", "Follow-up", "Second answer", "Follow-up"])
    }

    @Test internal func remoteTurnHistoryKeepsTheOriginalDelegatedTurn() {
        let prompt = ChatMessage(role: .user, content: "Same prompt")
        let earlier = ChatMessage(role: .assistant, content: "Same reply")
        var owner = ChatMessage(role: .assistant, content: "Same reply")
        owner.attachedRuns = [AttachedRun(id: "worker", ownerSessionID: "runtime", status: .running)]
        let streaming = ChatMessage(role: .assistant, content: "", isStreaming: true)
        let remotePrompt = ChatMessage(role: .user, content: "Remote prompt")
        let local = [prompt, earlier, prompt, owner, streaming]
        let persisted = [prompt, earlier, prompt, earlier, remotePrompt]
        let refreshed = ChatViewModel.remoteTurnHistory(gateway: persisted, local: local)
        #expect(refreshed.map(\.id) == [prompt.id, earlier.id, prompt.id, owner.id, remotePrompt.id, streaming.id])
        #expect(refreshed.flatMap(\.attachedRuns).map(\.id) == ["worker"])
        #expect(ChatViewModel.remoteTurnHistory(gateway: [prompt, earlier], local: local).map(\.id) == local.map(\.id))
    }

    @Test internal func remoteTurnHistoryStillAdoptsQueuedPromptAfterTurnSettles() {
        let root = ChatMessage(role: .user, content: "Plan a weekend trip")
        let first = ChatMessage(role: .assistant, content: "The trip is car-free.")
        let queued = ChatMessage(role: .user, content: "Make a packing list next")
        let second = ChatMessage(role: .assistant, content: "Packing list ready.")
        let local = [root, first, second]
        let gateway = [root, first, queued, second]

        let refreshed = ChatViewModel.remoteTurnHistory(
            gateway: gateway,
            local: local,
            turnIsStillStreaming: false
        )

        #expect(refreshed.map(\.content) == gateway.map(\.content))
    }

    @Test internal func privateThreadHidesDelegationEnvelopesButKeepsConversation() {
        let messages = [
            ChatMessage(role: .user, content: "Draft the notes"),
            ChatMessage(role: .user, content: "[ASYNC DELEGATION BATCH COMPLETE — deleg_123]\nA background fan-out unit you dispatched earlier has finished."),
            ChatMessage(role: .assistant, content: "Draft ready."),
            ChatMessage(role: .user, content: "Why did it say ASYNC DELEGATION BATCH COMPLETE?")
        ]
        #expect(PrivateChatThreads.replies(in: messages).map(\.content) ==
                ["Draft ready.", "Why did it say ASYNC DELEGATION BATCH COMPLETE?"])
    }

    @Test internal func activityReplacesCompletedToolsAndNeverSurfacesArguments() {
        let first = ToolCallRecord(id: "abc", name: "read_file", context: "private path",
                                   startedAt: Date(timeIntervalSince1970: 1))
        var next = ToolCallRecord(id: "xyz", name: "web_search", context: "private query",
                                  summary: "raw payload", startedAt: Date(timeIntervalSince1970: 2))
        #expect(PrivateChatThreads.activity(for: [first, next]) == "Web · Looking up information…")
        next.isComplete = true
        #expect(PrivateChatThreads.activity(for: [first, next]) == "Files · Reviewing relevant files…")
        #expect(PrivateChatThreads.activity(for: [next]) == "Working on a reply…")
    }

    @Test internal func identicalPromptsAreDistinctRootsAndRestoreByStableKey() throws {
        let suite = "PrivateChatThreadTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = ChatHomeScope(gatewayID: UUID(), address: "fixture")
        let unrelated = ChatHomeScope(gatewayID: scope.gatewayID, address: "edited")
        var threads = PrivateChatThreads()
        let firstRoot = threads.addRoot("  Same prompt  ")
        let first = try #require(firstRoot)
        let secondRoot = threads.addRoot("Same prompt")
        let second = try #require(secondRoot)
        #expect(first.id != second.id)
        let blankRoot = threads.addRoot(" \n")
        #expect(blankRoot == nil)
        threads.bindRuntime("live-a", to: first.id)
        threads.bindRuntime("live-b", to: second.id)
        threads.resolveStableID("stored-b", forRuntime: "live-b")
        threads.resolveStableID("stored-a", forRuntime: "live-a")
        threads.recordReplyCount(2, forSession: "stored-b")
        let store = PrivateChatThreadStore(defaults: defaults)
        store.save(threads, for: scope)

        let restored = store.load(for: scope)
        #expect(restored.roots.map(\.id) == [first.id, second.id])
        #expect(restored.roots.map(\.text) == ["Same prompt", "Same prompt"])
        #expect(restored.roots.map(\.stableID) == ["stored-a", "stored-b"])
        #expect(restored.roots.map(\.replyCount) == [0, 2])
        #expect(store.load(for: unrelated).roots.isEmpty)
    }
}
