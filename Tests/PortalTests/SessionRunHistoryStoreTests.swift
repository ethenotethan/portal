import Foundation
import Testing
@testable import Portal

@Suite("Session run history")
internal struct SessionRunHistoryStoreTests {
    @Test("a duplicate run end cannot rewrite terminal accounting")
    @MainActor
    internal func duplicateRunEndIsIgnored() throws {
        let sessionID = "duplicate-end-\(UUID().uuidString)"
        let store = SessionRunHistoryStore.shared
        store.recordRunStart(sessionID: sessionID)
        store.recordRunEnd(
            sessionID: sessionID,
            inputTokens: 100,
            outputTokens: 25,
            totalTokens: 125,
            apiCalls: 2,
            costUSD: 0.01,
            status: .completed
        )
        let completed = try #require(store.events(for: sessionID).first)

        store.recordRunEnd(
            sessionID: sessionID,
            inputTokens: 999,
            outputTokens: 999,
            totalTokens: 1_998,
            apiCalls: 99,
            costUSD: 99,
            status: .failed
        )

        let afterDuplicate = try #require(store.events(for: sessionID).first)
        #expect(afterDuplicate.id == completed.id)
        #expect(afterDuplicate.endedAt == completed.endedAt)
        #expect(afterDuplicate.inputTokens == 100)
        #expect(afterDuplicate.outputTokens == 25)
        #expect(afterDuplicate.totalTokens == 125)
        #expect(afterDuplicate.apiCalls == 2)
        #expect(afterDuplicate.costUSD == 0.01)
        #expect(afterDuplicate.status == .completed)
    }
}
