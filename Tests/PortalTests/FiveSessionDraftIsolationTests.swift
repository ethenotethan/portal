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
}
