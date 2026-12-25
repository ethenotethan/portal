import Testing
@testable import Portal

@Suite("Five-session model confirmation isolation")
@MainActor
internal struct ModelConfirmationIsolationTests {
    @Test("an expensive-model confirmation is actionable only in its own session")
    internal func confirmationRemainsSessionScoped() async {
        let backend = LiveSwitchBackendSpy()
        backend.modelSwitchOutcome = ModelSwitchOutcome(
            value: "",
            warning: "",
            confirmRequired: true,
            confirmMessage: "This model has a surcharge. Continue?"
        )
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        let sessions = (1...5).map { "model-confirmation-session-\($0)" }

        _ = viewModel.beginSwitchToSession(key: sessions[0])
        await viewModel.switchModel("provider/expensive-model")
        #expect(viewModel.pendingModelConfirmation?.model == "provider/expensive-model")

        for session in sessions.dropFirst() {
            _ = viewModel.beginSwitchToSession(key: session)
            #expect(viewModel.pendingModelConfirmation == nil)
        }

        _ = viewModel.beginSwitchToSession(key: sessions[0])
        #expect(viewModel.pendingModelConfirmation?.message == "This model has a surcharge. Continue?")

        viewModel.clearPendingModelConfirmation()
        _ = viewModel.beginSwitchToSession(key: sessions[1])
        _ = viewModel.beginSwitchToSession(key: sessions[0])
        #expect(viewModel.pendingModelConfirmation == nil)
    }
}
