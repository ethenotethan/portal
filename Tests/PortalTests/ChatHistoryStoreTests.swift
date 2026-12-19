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

    @Test("background resume load preserves the transcript and rejects corrupt history")
    internal func backgroundResumeLoadCoversSuccessAndFailure() async throws {
        let directory = ChatHistoryStore.shared.sessionsDirectoryForTesting
        let validID = "history-resume-valid-\(UUID().uuidString)"
        let corruptID = "history-resume-corrupt-\(UUID().uuidString)"
        let validFile = directory.appendingPathComponent("\(validID).json")
        let corruptFile = directory.appendingPathComponent("\(corruptID).json")
        defer {
            try? FileManager.default.removeItem(at: validFile)
            try? FileManager.default.removeItem(at: corruptFile)
        }
        let messages = [
            ChatMessage(role: .user, content: "resume this session"),
            ChatMessage(role: .assistant, content: "restored reply"),
        ]
        try JSONEncoder().encode(messages).write(to: validFile, options: .atomic)
        try Data("not json".utf8).write(to: corruptFile, options: .atomic)

        let restored = await ChatHistoryStore.shared.loadMessagesBackground(forSession: validID)
        let corrupt = await ChatHistoryStore.shared.loadMessagesBackground(forSession: corruptID)
        let missing = await ChatHistoryStore.shared.loadMessagesBackground(
            forSession: "history-resume-missing-\(UUID().uuidString)"
        )

        #expect(restored?.map(\.role) == [.user, .assistant])
        #expect(restored?.map(\.content) == ["resume this session", "restored reply"])
        #expect(corrupt == nil)
        #expect(missing == nil)
    }

    @Test("synchronous resume rejects corrupt history without affecting another session")
    internal func synchronousResumeIsolatesCorruptTranscript() throws {
        let store = ChatHistoryStore.shared
        let directory = store.sessionsDirectoryForTesting
        let validID = "history-sync-valid-\(UUID().uuidString)"
        let corruptID = "history-sync-corrupt-\(UUID().uuidString)"
        let validFile = directory.appendingPathComponent("\(validID).json")
        let corruptFile = directory.appendingPathComponent("\(corruptID).json")
        defer {
            try? FileManager.default.removeItem(at: validFile)
            try? FileManager.default.removeItem(at: corruptFile)
        }
        let messages = [
            ChatMessage(role: .user, content: "healthy session"),
            ChatMessage(role: .assistant, content: "healthy reply"),
        ]
        try JSONEncoder().encode(messages).write(to: validFile, options: .atomic)
        try Data("not json".utf8).write(to: corruptFile, options: .atomic)

        let corrupt = store.loadMessages(forSession: corruptID)
        let valid = store.loadMessages(forSession: validID)

        #expect(corrupt == nil)
        #expect(valid?.map(\.content) == ["healthy session", "healthy reply"])
    }

    @Test("local session discovery includes only JSON transcripts and returns stable IDs")
    internal func localSessionDiscoveryFiltersSidecars() throws {
        let store = ChatHistoryStore.shared
        let directory = store.sessionsDirectoryForTesting
        let sessionID = "history-discovery-\(UUID().uuidString)"
        let transcript = directory.appendingPathComponent("\(sessionID).json")
        let sidecar = directory.appendingPathComponent("\(sessionID).json.tmp")
        defer {
            try? FileManager.default.removeItem(at: transcript)
            try? FileManager.default.removeItem(at: sidecar)
        }
        try Data("[]".utf8).write(to: transcript, options: .atomic)
        try Data("incomplete".utf8).write(to: sidecar, options: .atomic)

        let discovered = store.localSessionIDs()

        #expect(discovered.contains(sessionID))
        #expect(!discovered.contains("\(sessionID).json"))
        #expect(!discovered.contains("\(sessionID).json.tmp"))
        #expect(store.hasLocalMessages(forSession: sessionID))
    }
}
