import Testing
@testable import Portal

@Suite("Five-session slash autocomplete isolation")
internal struct FiveSessionSlashMenuIsolationTests {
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

    @Test("five sessions never inherit another session's slash menu")
    @MainActor
    internal func fiveSessionSlashMenusRemainIsolated() {
        let viewModel = ChatViewModel()
        let sessionIDs = (1...5).map { "slash-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            viewModel.inputText = "ordinary draft \(index + 1)"
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            viewModel.slashSuggestions = [skill("private-skill-\(index + 1)")]
            viewModel.slashMode = true
            viewModel.slashSelectedIndex = 4

            _ = viewModel.beginSwitchToSession(key: sessionID)

            #expect(viewModel.inputText == "ordinary draft \(index + 1)")
            #expect(viewModel.slashSuggestions.isEmpty)
            #expect(!viewModel.slashMode)
            #expect(viewModel.slashSelectedIndex == 0)
        }
    }
}
