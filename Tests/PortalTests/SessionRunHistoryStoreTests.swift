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

    @Test("run history keeps the newest 200 events per session without trimming neighbors")
    @MainActor
    internal func runHistoryIsBoundedPerSession() throws {
        let targetSessionID = "bounded-target-\(UUID().uuidString)"
        let neighborSessionID = "bounded-neighbor-\(UUID().uuidString)"
        let store = SessionRunHistoryStore.shared

        store.recordRunStart(sessionID: targetSessionID)
        let oldestID = try #require(store.events(for: targetSessionID).first?.id)
        store.recordRunStart(sessionID: neighborSessionID)
        for _ in 1..<200 {
            store.recordRunStart(sessionID: targetSessionID)
        }
        let beforeOverflow = Set(store.events(for: targetSessionID).map(\.id))

        store.recordRunStart(sessionID: targetSessionID)

        let retained = store.events(for: targetSessionID)
        let retainedIDs = Set(retained.map(\.id))
        #expect(retained.count == 200)
        #expect(!retainedIDs.contains(oldestID))
        #expect(retainedIDs.subtracting(beforeOverflow).count == 1)
        #expect(store.events(for: neighborSessionID).count == 1)
    }

    @Test("run completion remains isolated to its session")
    @MainActor
    internal func runEndIsSessionScoped() throws {
        let firstSessionID = "isolation-first-\(UUID().uuidString)"
        let secondSessionID = "isolation-second-\(UUID().uuidString)"
        let store = SessionRunHistoryStore.shared
        store.recordRunStart(sessionID: firstSessionID)
        store.recordRunStart(sessionID: secondSessionID)

        store.recordRunEnd(
            sessionID: secondSessionID,
            totalTokens: 42,
            status: .completed
        )

        let firstSessionRun = try #require(store.events(for: firstSessionID).first)
        let secondSessionRun = try #require(store.events(for: secondSessionID).first)
        #expect(firstSessionRun.status == .running)
        #expect(firstSessionRun.endedAt == nil)
        #expect(firstSessionRun.totalTokens == nil)
        #expect(secondSessionRun.status == .completed)
        #expect(secondSessionRun.endedAt != nil)
        #expect(secondSessionRun.totalTokens == 42)
    }

    @Test("run completion selects the newest running event within its session")
    @MainActor
    internal func runEndSelectsNewestMatchingRun() throws {
        let targetSessionID = "newest-target-\(UUID().uuidString)"
        let otherSessionID = "newest-other-\(UUID().uuidString)"
        let store = SessionRunHistoryStore.shared
        store.recordRunStart(sessionID: targetSessionID)
        let olderTargetID = try #require(store.events(for: targetSessionID).first?.id)
        store.recordRunStart(sessionID: otherSessionID)
        store.recordRunStart(sessionID: targetSessionID)
        let newerTargetID = try #require(
            store.events(for: targetSessionID).first { $0.id != olderTargetID }?.id
        )

        store.recordRunEnd(sessionID: targetSessionID, totalTokens: 42, status: .failed)

        let targetRuns = store.events(for: targetSessionID)
        let olderTarget = try #require(targetRuns.first { $0.id == olderTargetID })
        let newerTarget = try #require(targetRuns.first { $0.id == newerTargetID })
        let other = try #require(store.events(for: otherSessionID).first)
        #expect(olderTarget.status == .running)
        #expect(other.status == .running)
        #expect(newerTarget.status == .failed)
        #expect(newerTarget.totalTokens == 42)
    }
}
