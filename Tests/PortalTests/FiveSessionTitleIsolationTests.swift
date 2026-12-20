import Foundation
import Testing
@testable import Portal

@Suite("Five-session title isolation")
@MainActor
internal struct FiveSessionTitleIsolationTests {
    @Test("five sessions restore only the title derived from their own first prompt")
    internal func fiveSessionTitlesRemainIsolated() async {
        let backend = LiveSwitchBackendSpy()
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        let sessions = (1...5).map { index in
            (id: "title-session-\(index)-\(UUID().uuidString)", prompt: "Prompt unique to session \(index)")
        }

        for session in sessions {
            let generation = viewModel.beginSwitchToSession(key: session.id)
            #expect(await viewModel.resumeSession(key: session.id, generation: generation))
            viewModel.inputText = session.prompt
            await viewModel.submitPrompt()
            #expect(viewModel.sessionTitle == session.prompt)
        }

        for session in sessions {
            _ = viewModel.beginSwitchToSession(key: session.id)
            #expect(viewModel.sessionTitle == session.prompt)
        }
    }
}
