import Foundation
import Testing
@testable import Portal

internal struct PrivateChatThreadTests {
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
        #expect(chat.privateThreadActivity(expectedKey: a)?.live == true)
        #expect(chat.privateThreadActivity(expectedKey: a)?.tools.map(\.id) == ["a-tool"])
        chat.receiveGatewayEventForTesting(.messageComplete(payload: .from(["text": AnyCodable("Second answer")])), sessionID: b)
        chat.receiveGatewayEventForTesting(.messageComplete(payload: .from(["text": AnyCodable("First answer")])), sessionID: a)
        #expect(chat.messages.map(\.content) == ["First question", "First answer"])
        #expect(chat.privateThreadReplies[a] == 1)
        #expect(chat.privateThreadReplies[b] == 1)
        #expect(chat.privateThreadActivity(expectedKey: a)?.messages.map(\.content) == ["First question", "First answer"])
        #expect(chat.privateThreadActivity(expectedKey: a)?.messages.last?.toolCalls.map(\.id) == ["a-tool"])
        #expect(chat.privateThreadActivity(expectedKey: b) == nil)
        chat.inputText = "Go on"
        await chat.submitPrivateReply(expectedKey: a)
        #expect(backend.submittedPrompts.map(\.sessionID) == [a, b, a])
        #expect(backend.submittedPrompts.map(\.text) == ["First question", "Second question", "Go on"])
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
        #expect(PrivateChatThreads.replies(in: chat.messages).map(\.content) ==
                ["Answer", "Follow-up", "Second answer", "Follow-up"])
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
