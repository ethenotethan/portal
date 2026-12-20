import Testing
@testable import Portal

@Suite("Five-session remote-turn identity isolation")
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

    @Test("five cached sessions restore only their own remote-turn identity")
    @MainActor
    internal func cachedSessionsRestoreTheirOwnRemoteTurnIdentity() {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "cached-identity-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            if index.isMultiple(of: 2) {
                vm.receiveGatewayEventForTesting(.messageStart, sessionID: sessionID)
                #expect(vm.isRemoteTurn)
            } else {
                #expect(!vm.isRemoteTurn)
            }
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = vm.beginSwitchToSession(key: sessionID)
            #expect(vm.isRemoteTurn == index.isMultiple(of: 2))
        }
    }
}
