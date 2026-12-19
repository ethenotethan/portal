import Testing
@testable import Portal

@Suite("Five-session clarify isolation")
internal struct FiveSessionClarifyIsolationTests {
    private func clarify(index: Int) -> ClarifyPayload {
        ClarifyPayload.from(serverRequest: ServerRequest(
            id: "clarify-request-\(index)",
            method: "clarify",
            params: [
                "questions": .array([
                    .dictionary([
                        "qid": .string("question-\(index)"),
                        "question": .string("prompt-\(index)"),
                    ]),
                ]),
            ]
        ))
    }

    @Test("five sessions restore only their own clarify request")
    @MainActor
    internal func fiveSessionClarifyRequestsRemainIsolated() {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "clarify-session-\($0)" }

        _ = vm.beginSwitchToSession(key: sessionIDs[4])
        for (index, sessionID) in sessionIDs.enumerated() {
            vm.receiveGatewayEventForTesting(
                .clarifyRequest(payload: clarify(index: index + 1)),
                sessionID: sessionID
            )
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            #expect(vm.pendingClarify?.requestID == "clarify-request-\(index + 1)")
            #expect(vm.pendingClarify?.questionID == "question-\(index + 1)")
            #expect(vm.pendingClarify?.question == "prompt-\(index + 1)")
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(vm.pendingClarify?.requestID != "clarify-request-\(otherIndex + 1)")
            }
        }
    }
}
