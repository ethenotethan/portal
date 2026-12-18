import Testing
@testable import Portal

@Suite("Session error isolation")
@MainActor
internal struct SessionErrorIsolationTests {
    @Test("a background failure stays with its own session")
    internal func backgroundErrorDoesNotBleedIntoVisibleSession() {
        let vm = ChatViewModel()

        _ = vm.beginSwitchToSession(key: "error-background")
        vm.receiveGatewayEventForTesting(.messageStart, sessionID: "error-background")
        _ = vm.beginSwitchToSession(key: "error-visible")

        vm.receiveGatewayEventForTesting(.error(message: "background failed"), sessionID: "error-background")

        #expect(vm.currentSessionID == "error-visible")
        #expect(vm.error == nil)
        #expect(vm.avatarState == .idle)
        #expect(!vm.streamingSessionIDs.contains("error-background"))

        _ = vm.beginSwitchToSession(key: "error-background")
        #expect(vm.error == "background failed")
        #expect(vm.avatarState == .error)
    }
}
