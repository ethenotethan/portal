import Testing
@testable import Portal

@Suite("Five-session pending attachment isolation")
internal struct FiveSessionAttachmentIsolationTests {
    @Test("five sessions restore only their own pending attachment")
    @MainActor
    internal func pendingAttachmentsRemainSessionScoped() {
        let viewModel = ChatViewModel()
        let sessionIDs = (1...5).map { "attachment-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.pendingAttachments.isEmpty)
            viewModel.pendingAttachments = [MediaAttachment(path: "/tmp/private-\(index + 1).txt")]
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.pendingAttachments.map(\.fileName) == ["private-\(index + 1).txt"])
            for otherIndex in sessionIDs.indices where otherIndex != index {
                #expect(viewModel.pendingAttachments.allSatisfy {
                    $0.fileName != "private-\(otherIndex + 1).txt"
                })
            }
        }
    }

    @Test("gateway resume preserves each session's pending attachment")
    @MainActor
    internal func resumePreservesSessionAttachments() async {
        let backend = LiveSwitchBackendSpy()
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        let sessionIDs = (1...5).map { "resumed-attachment-session-\($0)" }

        for (index, sessionID) in sessionIDs.enumerated() {
            backend.historyBySession[sessionID] = [
                ["role": AnyCodable("assistant"), "text": AnyCodable("history-\(index + 1)")]
            ]
            let generation = viewModel.beginSwitchToSession(key: sessionID)
            viewModel.pendingAttachments = [MediaAttachment(path: "/tmp/resumed-private-\(index + 1).txt")]

            #expect(await viewModel.resumeSession(key: sessionID, generation: generation))
            #expect(viewModel.pendingAttachments.map(\.fileName) == ["resumed-private-\(index + 1).txt"])
        }

        for (index, sessionID) in sessionIDs.enumerated() {
            _ = viewModel.beginSwitchToSession(key: sessionID)
            #expect(viewModel.pendingAttachments.map(\.fileName) == ["resumed-private-\(index + 1).txt"])
        }
    }
}
