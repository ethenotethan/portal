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
}
