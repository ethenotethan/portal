import Testing
@testable import Portal

@Suite("Five-session response style isolation")
internal struct FiveSessionResponseStyleIsolationTests {
    @Test("five sessions restore only their own response style")
    @MainActor
    internal func fiveSessionResponseStylesRemainIsolated() {
        let vm = ChatViewModel()
        let defaultStyle = ResponseStyle.storedDefault
        let firstStyle: ResponseStyle = defaultStyle == .direct ? .deepMap : .direct
        let sessions = [
            (id: "style-session-1", style: firstStyle),
            (id: "style-session-2", style: ResponseStyle.balanced),
            (id: "style-session-3", style: ResponseStyle.deepMap),
            (id: "style-session-4", style: ResponseStyle.direct),
            (id: "style-session-5", style: ResponseStyle.balanced),
        ]

        for session in sessions {
            _ = vm.beginSwitchToSession(key: session.id)
            #expect(vm.responseStyle == defaultStyle)
            vm.responseStyle = session.style
        }

        for session in sessions {
            _ = vm.beginSwitchToSession(key: session.id)
            #expect(vm.responseStyle == session.style)
        }
    }
}
