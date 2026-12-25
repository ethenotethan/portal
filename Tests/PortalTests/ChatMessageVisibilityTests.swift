import Testing
@testable import Portal

@Suite("Chat message visibility")
internal struct ChatMessageVisibilityTests {
    @Test("only gateway cron context messages are hidden from transcripts")
    internal func cronInjectionClassificationIsNarrow() {
        let injection = "[IMPORTANT: You are running as a scheduled cron job.]"

        #expect(ChatMessage(role: .user, content: injection).isCronInjection)
        #expect(!ChatMessage(role: .assistant, content: injection).isCronInjection)
        #expect(!ChatMessage(role: .user, content: " \(injection)").isCronInjection)
        #expect(!ChatMessage(role: .user, content: "[IMPORTANT: Background task]").isCronInjection)
        #expect(!ChatMessage(role: .user, content: "Help me debug this cron job").isCronInjection)
    }
}
