import Testing
@testable import Portal

@Suite("Five-session uncached identity isolation")
internal struct FiveSessionRemoteIdentityTests {
    @Test("five uncached sessions do not inherit the prior session identity")
    @MainActor
    internal func uncachedSessionsStartWithTheirOwnIdentity() {
        let vm = ChatViewModel()
        let firstSessionID = "identity-session-1"

        _ = vm.beginSwitchToSession(key: firstSessionID)
        vm.receiveGatewayEventForTesting(.messageStart, sessionID: firstSessionID)
        #expect(vm.isRemoteTurn)

        for index in 2...5 {
            _ = vm.beginSwitchToSession(key: "identity-session-\(index)")
            #expect(!vm.isRemoteTurn)
        }
    }
}
