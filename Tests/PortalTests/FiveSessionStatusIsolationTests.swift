import Testing
@testable import Portal

@Suite("Five-session transient status isolation")
internal struct FiveSessionStatusIsolationTests {
    @Test("five sessions never inherit another session's transient status")
    @MainActor
    internal func fiveSessionTransientStatusesRemainIsolated() {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "status-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            #expect(vm.transientStatus == nil)

            vm.receiveGatewayEventForTesting(
                .statusUpdate(kind: "browser", text: "status-\(index + 1)"),
                sessionID: sessionID
            )
            #expect(vm.transientStatus == "status-\(index + 1)")
        }

        _ = vm.beginSwitchToSession(key: sessionIDs[0])
        #expect(vm.transientStatus == nil)
    }
}
