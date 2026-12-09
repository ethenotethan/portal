import Foundation
import Testing
@testable import Portal

@Suite("Session timeline models")
internal struct SessionTimelineEventTests {
    @Test("event presentation metadata is stable for every wire type")
    internal func eventPresentationMetadata() {
        let expected: [(EventType, String, String)] = [
            (.userMessage, "person.fill", "#888888"),
            (.assistantMessage, "sparkles", "#7c7cff"),
            (.toolStart, "gearshape.fill", "#f0a040"),
            (.toolEnd, "checkmark.circle.fill", "#40c040"),
            (.reasoningBlock, "brain.head.profile", "#ff8c00"),
            (.turnBoundary, "line.diagonal", "#444444"),
        ]

        #expect(EventType.allCases.count == expected.count)
        for (eventType, iconName, colorHex) in expected {
            #expect(eventType.iconName == iconName)
            #expect(eventType.colorHex == colorHex)
        }
    }

    @Test("timeline events preserve optional diagnostics through Codable")
    internal func eventCodableRoundTrip() throws {
        let event = SessionTimelineEvent(
            id: "tool-7",
            type: .toolEnd,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            content: "completed",
            toolName: "read_file",
            toolID: "call-7",
            durationMs: 42.5,
            tokenCount: 19,
            summary: "Read the session ledger"
        )

        let data = try JSONEncoder().encode(event)
        let decoded = try JSONDecoder().decode(SessionTimelineEvent.self, from: data)

        #expect(decoded.id == event.id)
        #expect(decoded.type == event.type)
        #expect(decoded.timestamp == event.timestamp)
        #expect(decoded.content == event.content)
        #expect(decoded.toolName == event.toolName)
        #expect(decoded.toolID == event.toolID)
        #expect(decoded.durationMs == event.durationMs)
        #expect(decoded.tokenCount == event.tokenCount)
        #expect(decoded.summary == event.summary)
    }

    @Test("timeline token accounting requires both input and output counts")
    internal func tokenAccounting() {
        func timeline(input: Int?, output: Int?) -> SessionTimeline {
            SessionTimeline(
                sessionID: "session-1",
                events: [],
                totalDurationSeconds: 12.5,
                toolCalls: 3,
                inputTokens: input,
                outputTokens: output,
                costUSD: nil
            )
        }

        #expect(timeline(input: 8, output: 5).totalTokens == 13)
        #expect(timeline(input: nil, output: 5).totalTokens == nil)
        #expect(timeline(input: 8, output: nil).totalTokens == nil)
        #expect(timeline(input: 8, output: 5).toolCallsCount == 3)
    }
}
