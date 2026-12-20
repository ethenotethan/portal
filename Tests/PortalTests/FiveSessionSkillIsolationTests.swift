import Testing
@testable import Portal

@Suite("Five-session loaded-skill isolation")
internal struct FiveSessionSkillIsolationTests {
    private func skill(_ name: String) -> SkillInfo {
        SkillInfo(
            name: name,
            description: "",
            category: "knowledge",
            source: "local",
            identifier: nil,
            tags: [],
            skillMdPath: nil,
            skillDir: nil,
            skillMdPreview: nil,
            skillMdFullContent: nil,
            slashCommand: name
        )
    }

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

    @Test("five sessions restore only their own attached skill")
    @MainActor
    internal func fiveSessionAttachedSkillsRemainIsolated() {
        let viewModel = ChatViewModel()
        let sessionIDs = (1...5).map { "attached-skill-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            viewModel.attachSkill(skill("attached-skill-\(index + 1)"))
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.activeSkills.map(\.name) == ["attached-skill-\(index + 1)"])
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(!viewModel.activeSkills.map(\.name).contains("attached-skill-\(otherIndex + 1)"))
            }
        }
    }
}
