import Testing
@testable import Portal

@Suite("Five-session approval isolation")
internal struct FiveSessionApprovalIsolationTests {
    @Test("five sessions restore only their own pending approval")
    @MainActor
    internal func fiveSessionApprovalsRemainIsolated() {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "approval-session-\($0)" }

        _ = vm.beginSwitchToSession(key: sessionIDs[4])
        for (index, sessionID) in sessionIDs.enumerated() {
            vm.receiveGatewayEventForTesting(
                .approvalRequest(payload: ApprovalPayload(
                    command: "command-\(index + 1)",
                    sessionKey: sessionID,
                    requestID: "request-\(index + 1)"
                )),
                sessionID: sessionID
            )
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            #expect(vm.approvalQueue.count == 1)
            #expect(vm.pendingApproval?.command == "command-\(index + 1)")
            #expect(vm.pendingApproval?.requestID == "request-\(index + 1)")
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(vm.approvalQueue.entries.allSatisfy {
                    $0.requestID != "request-\(otherIndex + 1)"
                })
            }
        }
    }
}
