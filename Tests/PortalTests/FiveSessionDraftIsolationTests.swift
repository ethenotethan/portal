import Testing
@testable import Portal

@Suite("Five-session draft isolation")
internal struct FiveSessionDraftIsolationTests {
    @Test("five sessions restore only their own unsent draft")
    @MainActor
    internal func draftsRemainSessionScoped() {
        let viewModel = ChatViewModel()
        let sessionIDs = (1...5).map { "draft-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.inputText.isEmpty)
            viewModel.inputText = "private-draft-\(index + 1)"
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.inputText == "private-draft-\(index + 1)")
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(viewModel.inputText != "private-draft-\(otherIndex + 1)")
            }
        }
    }

    @Test("gateway resume preserves each session's unsent draft")
    @MainActor
    internal func resumePreservesSessionDrafts() async {
        let backend = LiveSwitchBackendSpy()
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        let sessionIDs = (1...5).map { "resumed-draft-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            backend.historyBySession[sessionID] = [
                ["role": AnyCodable("assistant"), "text": AnyCodable("history-\(index + 1)")]
            ]
            let generation = viewModel.beginSwitchToSession(key: sessionID)
            viewModel.inputText = "private-draft-\(index + 1)"

            #expect(await viewModel.resumeSession(key: sessionID, generation: generation))
            #expect(viewModel.inputText == "private-draft-\(index + 1)")
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.inputText == "private-draft-\(index + 1)")
        }
    }

    @Test("stable identity binding preserves five runtime-scoped drafts")
    @MainActor
    internal func stableIdentityBindingPreservesRuntimeDrafts() {
        let viewModel = ChatViewModel()
        let sessions = (1...5).map { index in
            (runtimeID: "runtime-draft-\(index)", stableID: "stable-draft-\(index)")
        }

        for (index, session) in sessions.enumerated() {
            _ = viewModel.beginSwitchToSession(key: session.runtimeID)
            viewModel.inputText = "bound-private-draft-\(index + 1)"
            viewModel.bindCurrentGatewaySession(toStableSessionID: session.stableID)
        }

        for (index, session) in sessions.enumerated() {
            _ = viewModel.beginSwitchToSession(key: session.stableID)
            #expect(viewModel.currentSessionID == session.runtimeID)
            #expect(viewModel.inputText == "bound-private-draft-\(index + 1)")
        }
    }
}
