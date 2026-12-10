import Foundation
import Testing
@testable import Portal

@MainActor
@Suite("Chat history store")
internal struct ChatHistoryStoreTests {
    @Test("background title lookup returns the first user message")
    internal func firstUserMessageBackgroundSkipsEarlierAssistantMessages() async throws {
        let sessionID = "history-title-\(UUID().uuidString)"
        let file = ChatHistoryStore.shared.sessionsDirectoryForTesting
            .appendingPathComponent("\(sessionID).json")
        defer { try? FileManager.default.removeItem(at: file) }

        let messages = [
            ChatMessage(role: .assistant, content: "startup notice"),
            ChatMessage(role: .user, content: "first user prompt"),
            ChatMessage(role: .user, content: "later user prompt"),
        ]
        try JSONEncoder().encode(messages).write(to: file, options: .atomic)

        let title = await ChatHistoryStore.shared.firstUserMessageBackground(forSession: sessionID)

        #expect(title == "first user prompt")
    }

    @Test("background title lookup returns nil when no transcript exists")
    internal func firstUserMessageBackgroundRejectsMissingTranscript() async {
        let sessionID = "history-missing-\(UUID().uuidString)"

        let title = await ChatHistoryStore.shared.firstUserMessageBackground(forSession: sessionID)

        #expect(title == nil)
    }

    @Test("background title lookup rejects malformed or assistant-only transcripts")
    internal func firstUserMessageBackgroundRejectsUnusableTranscripts() async throws {
        let directory = ChatHistoryStore.shared.sessionsDirectoryForTesting
        let malformedID = "history-malformed-\(UUID().uuidString)"
        let assistantOnlyID = "history-assistant-only-\(UUID().uuidString)"
        let malformedFile = directory.appendingPathComponent("\(malformedID).json")
        let assistantOnlyFile = directory.appendingPathComponent("\(assistantOnlyID).json")
        defer {
            try? FileManager.default.removeItem(at: malformedFile)
            try? FileManager.default.removeItem(at: assistantOnlyFile)
        }

        try Data("not-json".utf8).write(to: malformedFile, options: .atomic)
        try JSONEncoder().encode([
            ChatMessage(role: .assistant, content: "no user prompt"),
        ]).write(to: assistantOnlyFile, options: .atomic)

        let malformed = await ChatHistoryStore.shared.firstUserMessageBackground(forSession: malformedID)
        let assistantOnly = await ChatHistoryStore.shared.firstUserMessageBackground(forSession: assistantOnlyID)

        #expect(malformed == nil)
        #expect(assistantOnly == nil)
    }
}
