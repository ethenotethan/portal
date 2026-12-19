import Testing
@testable import Portal

@Suite("Five-session avatar state isolation")
internal struct FiveSessionAvatarStateIsolationTests {
    @Test("five sessions restore only their own avatar state")
    @MainActor
    internal func fiveSessionAvatarStatesRemainIsolated() {
        let viewModel = ChatViewModel()
        let sessions = zip(
            (1...5).map { "avatar-session-\($0)" },
            AvatarState.allCases
        )

        for (sessionID, avatarState) in sessions {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            viewModel.avatarState = avatarState
        }

        for (sessionID, avatarState) in sessions {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.avatarState == avatarState)
        }
    }
}
