import Testing
@testable import Portal

@Suite("Five-session loaded-skill isolation")
internal struct FiveSessionSkillIsolationTests {
    @Test("five interleaved sessions restore only their own loaded skill")
    @MainActor
    internal func fiveInterleavedSessionSkillsRemainIsolated() {
        let viewModel = ChatViewModel()
        let sessionIDs = (1...5).map { "skill-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            viewModel.receiveGatewayEventForTesting(.messageStart, sessionID: sessionID)
            viewModel.receiveGatewayEventForTesting(
                .toolStart(payload: ToolStartPayload(
                    toolID: "skill-tool-\(index + 1)",
                    name: "skill_view",
                    context: "skill-\(index + 1)"
                )),
                sessionID: sessionID
            )
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.loadedSkills.map(\.name) == ["skill-\(index + 1)"])
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(!viewModel.loadedSkills.map(\.name).contains("skill-\(otherIndex + 1)"))
            }
        }
    }
}
