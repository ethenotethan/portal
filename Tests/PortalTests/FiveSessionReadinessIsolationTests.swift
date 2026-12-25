import Testing
@testable import Portal

@Suite("Five-session readiness isolation")
internal struct FiveSessionReadinessIsolationTests {
    @Test("ready and preparing sessions restore only their own readiness")
    @MainActor
    internal func fiveSessionReadinessRemainsIsolated() {
        let viewModel = ChatViewModel()
        let sessionIDs = (1...5).map { "readiness-session-\($0)" }
        let readySessionIDs = Set(sessionIDs.enumerated().compactMap { index, sessionID in
            index.isMultiple(of: 2) ? sessionID : nil
        })

        for sessionID in sessionIDs {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            viewModel.isSessionReady = readySessionIDs.contains(sessionID)
        }

        for sessionID in sessionIDs {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(
                viewModel.isSessionReady == readySessionIDs.contains(sessionID),
                "readiness from another session must not change \(sessionID)"
            )
        }
    }
}
