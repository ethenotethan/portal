import Testing
@testable import Portal

@Suite("Five-session model isolation")
internal struct FiveSessionModelIsolationTests {
    private func sessionInfo(model: String) -> GatewayEvent {
        .sessionInfo(SessionInfo(
            model: model,
            reasoningEffort: "",
            fast: false,
            tools: [:],
            skills: [:],
            cwd: "",
            version: "",
            usage: nil,
            mcpServers: nil
        ))
    }

    @Test("five sessions restore only their own model")
    @MainActor
    internal func fiveSessionModelsRemainIsolated() {
        let viewModel = ChatViewModel()
        let sessions = (1...5).map { index in
            (id: "model-session-\(index)", model: "provider/model-\(index)")
        }

        for session in sessions {
            _ = viewModel.beginSwitchToSession(key: session.id)
            viewModel.receiveGatewayEventForTesting(sessionInfo(model: session.model), sessionID: session.id)
        }

        for session in sessions {
            _ = viewModel.beginSwitchToSession(key: session.id)
            #expect(viewModel.currentModel == session.model)
        }
    }
}
