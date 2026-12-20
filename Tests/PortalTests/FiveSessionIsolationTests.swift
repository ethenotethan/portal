import Testing
@testable import Portal

@Suite("Five-session transcript isolation")
internal struct FiveSessionIsolationTests {
    @Test("five interleaved sessions retain only their own streamed tokens")
    @MainActor
    internal func fiveInterleavedSessionsRemainIsolated() async {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            vm.receiveGatewayEventForTesting(.messageStart, sessionID: sessionID)
            vm.receiveGatewayEventForTesting(
                .messageDelta(text: "token-\(index + 1)", rendered: nil),
                sessionID: sessionID
            )
        }
        vm.flushDeltaBuffersForTesting()

        for (index, sessionID) in sessionIDs.enumerated() {
            let transcript = vm.testCachedMessages(displayID: sessionID).map(\.content).joined()
            #expect(transcript.contains("token-\(index + 1)"))
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(!transcript.contains("token-\(otherIndex + 1)"))
            }

            _ = vm.beginSwitchToSession(key: sessionID)
            let visibleTranscript = vm.messages.map(\.content).joined()
            #expect(visibleTranscript == transcript)
        }
        #expect(vm.currentSessionID == sessionIDs.last)
    }

    @Test("five interleaved sessions complete only their own streaming reply")
    @MainActor
    internal func fiveInterleavedSessionCompletionsRemainIsolated() {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "completion-session-\($0)" }

        for sessionID in sessionIDs {
            vm.createLocalTestSession(id: sessionID)
        }
        vm.createLocalTestSession(id: "completion-sentinel")

        for (index, sessionID) in sessionIDs.enumerated() {
            vm.receiveGatewayEventForTesting(.messageStart, sessionID: sessionID)
            vm.receiveGatewayEventForTesting(
                .messageDelta(text: "partial-\(index + 1)", rendered: nil),
                sessionID: sessionID
            )
        }
        vm.flushDeltaBuffersForTesting()

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            vm.receiveGatewayEventForTesting(
                .messageComplete(payload: MessageCompletePayload(
                    text: "final-\(index + 1)",
                    status: "complete",
                    usage: nil,
                    reasoning: nil,
                    rendered: nil,
                    warning: nil
                )),
                sessionID: sessionID
            )
            #expect(vm.messages.last?.content == "final-\(index + 1)")
            #expect(vm.messages.last?.isStreaming == false)
            #expect(
                vm.streamingSessionIDsForTesting == Set(sessionIDs.dropFirst(index + 1)),
                "completing one session must leave every other in-flight session streaming"
            )
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(vm.messages.allSatisfy { $0.content != "final-\(otherIndex + 1)" })
            }
        }

        #expect(vm.streamingSessionIDsForTesting.isEmpty)
    }

    @Test("five interleaved sessions restore only their own active tool")
    @MainActor
    internal func fiveInterleavedSessionToolsRemainIsolated() async {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "tool-session-\($0)" }

        for sessionID in sessionIDs {
            _ = vm.beginSwitchToSession(key: sessionID)
            vm.receiveGatewayEventForTesting(.messageStart, sessionID: sessionID)
        }

        // Keep the fifth session visible while tool events arrive for all five;
        // the first four therefore exercise the background-session persistence path.
        for (index, sessionID) in sessionIDs.enumerated() {
            vm.receiveGatewayEventForTesting(
                .toolStart(payload: ToolStartPayload(
                    toolID: "tool-\(index + 1)",
                    name: "tool-name-\(index + 1)",
                    context: "session-context-\(index + 1)"
                )),
                sessionID: sessionID
            )
        }
        for (index, sessionID) in sessionIDs.enumerated() {
            vm.receiveGatewayEventForTesting(
                .toolComplete(payload: ToolCompletePayload(
                    toolID: "tool-\(index + 1)",
                    name: "tool-name-\(index + 1)",
                    summary: "result-\(index + 1)",
                    durationSeconds: Double(index + 1),
                    inlineDiff: nil,
                    todos: nil
                )),
                sessionID: sessionID
            )
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            #expect(vm.activeToolCalls.count == 1)
            let tool = vm.activeToolCalls["tool-\(index + 1)"]
            #expect(tool?.name == "tool-name-\(index + 1)")
            #expect(tool?.summary == "result-\(index + 1)")
            #expect(tool?.durationSeconds == Double(index + 1))
            #expect(tool?.isComplete == true)
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(vm.activeToolCalls["tool-\(otherIndex + 1)"] == nil)
            }
        }
        #expect(vm.streamingSessionIDsForTesting == Set(sessionIDs))
    }

    @Test("five failed sessions restore only their own error state")
    @MainActor
    internal func fiveSessionErrorsRemainIsolated() {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "error-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            vm.receiveGatewayEventForTesting(
                .error(message: "failure-\(index + 1)"),
                sessionID: sessionID
            )
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            #expect(vm.error == "failure-\(index + 1)")
            #expect(vm.avatarState == .error)
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(vm.error != "failure-\(otherIndex + 1)")
            }
        }
    }
}
