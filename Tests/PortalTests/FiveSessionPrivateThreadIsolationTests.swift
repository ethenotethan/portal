import Foundation
import Testing
@testable import Portal

@Suite("Five-session private thread terminal isolation")
internal struct FiveSessionPrivateThreadIsolationTests {
    @Test("mixed terminal outcomes stay with their own private threads")
    @MainActor
    internal func mixedTerminalOutcomesRemainIsolated() async throws {
        let backend = VoiceBackendSpy()
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        let sessionIDs = (1...5).map { "private-terminal-\($0)-\(UUID())" }

        defer {
            for sessionID in sessionIDs {
                ChatHistoryStore.shared.deleteMessages(forSession: sessionID)
            }
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            try await viewModel.submitPrivateRoot(
                "private-question-\(index + 1)",
                runtimeID: sessionID,
                using: backend
            )
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            if index.isMultiple(of: 2) {
                viewModel.receiveGatewayEventForTesting(
                    .error(message: "private-failure-\(index + 1)"),
                    sessionID: sessionID
                )
            } else {
                viewModel.receiveGatewayEventForTesting(
                    .messageComplete(payload: .from([
                        "text": AnyCodable("private-answer-\(index + 1)")
                    ])),
                    sessionID: sessionID
                )
            }
        }

        let failedSessions = Set(sessionIDs.enumerated().compactMap { index, sessionID in
            index.isMultiple(of: 2) ? sessionID : nil
        })
        #expect(viewModel.privateThreadFailures == failedSessions)

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.messages.first?.content == "private-question-\(index + 1)")
            if index.isMultiple(of: 2) {
                #expect(viewModel.error == "private-failure-\(index + 1)")
                #expect(viewModel.privateThreadReplies[sessionID, default: 0] == 0)
                #expect(viewModel.messages.allSatisfy { !$0.content.hasPrefix("private-answer-") })
            } else {
                #expect(viewModel.error == nil)
                #expect(viewModel.privateThreadReplies[sessionID] == 1)
                #expect(viewModel.messages.last?.content == "private-answer-\(index + 1)")
            }
        }
    }
}
