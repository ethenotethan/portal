import Testing
@testable import Portal

@Suite("Five-session request cancellation isolation")
internal struct FiveSessionCancellationIsolationTests {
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

    @Test("cancelling each session request leaves the other four pending")
    @MainActor
    internal func fiveSessionRequestCancellationsRemainIsolated() {
        let viewModel = ChatViewModel()
        let sessionIDs = (1...5).map { "cancel-session-\($0)" }

        _ = viewModel.beginSwitchToSession(key: sessionIDs[4])
        for (index, sessionID) in sessionIDs.enumerated() {
            let requestIndex = index + 1
            viewModel.receiveGatewayEventForTesting(
                .approvalRequest(payload: ApprovalPayload(
                    command: "command-\(requestIndex)",
                    sessionKey: sessionID,
                    requestID: "approval-request-\(requestIndex)"
                )),
                sessionID: sessionID
            )
            viewModel.receiveGatewayEventForTesting(
                .clarifyRequest(payload: clarify(index: requestIndex)),
                sessionID: sessionID
            )
        }

        for (cancelledIndex, cancelledSessionID) in sessionIDs.enumerated() {
            let requestIndex = cancelledIndex + 1
            viewModel.receiveGatewayEventForTesting(
                .requestCancelled(
                    id: "approval-request-\(requestIndex)",
                    method: "approval",
                    reason: "answered elsewhere"
                ),
                sessionID: cancelledSessionID
            )
            viewModel.receiveGatewayEventForTesting(
                .requestCancelled(
                    id: "clarify-request-\(requestIndex)",
                    method: "clarify",
                    reason: "answered elsewhere"
                ),
                sessionID: cancelledSessionID
            )

            for (sessionIndex, sessionID) in sessionIDs.enumerated() {
                _ = viewModel.beginSwitchToSession(key: sessionID)
                if sessionIndex <= cancelledIndex {
                    #expect(viewModel.pendingApproval == nil)
                    #expect(viewModel.pendingClarify == nil)
                } else {
                    let pendingIndex = sessionIndex + 1
                    #expect(viewModel.pendingApproval?.requestID == "approval-request-\(pendingIndex)")
                    #expect(viewModel.pendingClarify?.requestID == "clarify-request-\(pendingIndex)")
                }
            }
        }
    }
}
