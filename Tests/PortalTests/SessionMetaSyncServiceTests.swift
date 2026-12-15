import Foundation
import Testing
@testable import Portal

@MainActor
@Suite("Session metadata merge")
internal struct SessionMetaSyncServiceTests {
    private func entry(
        title: String,
        updatedAt: Date
    ) -> SessionMetaSyncService.Entry {
        SessionMetaSyncService.Entry(
            customTitle: title,
            pinned: false,
            archived: false,
            tags: [],
            updatedAt: updatedAt
        )
    }

    @Test("newer remote entries replace local values without requiring a push")
    internal func remoteNewerWins() {
        let older = Date(timeIntervalSince1970: 100)
        let newer = Date(timeIntervalSince1970: 200)
        let local = SessionMetaSyncService.Document(
            entries: ["shared": entry(title: "Local", updatedAt: older)],
            deviceID: "local-device"
        )
        let remote = SessionMetaSyncService.Document(
            entries: [
                "shared": entry(title: "Remote", updatedAt: newer),
                "remote-only": entry(title: "Added", updatedAt: newer),
            ],
            deviceID: "remote-device"
        )

        let result = SessionMetaSyncService.merge(local: local, remote: remote)

        #expect(result.merged.entries["shared"] == remote.entries["shared"])
        #expect(result.merged.entries["remote-only"] == remote.entries["remote-only"])
        #expect(result.merged.deviceID == "local-device")
        #expect(!result.localHadNewer)
    }

    @Test("newer and local-only entries request a push back to the gateway")
    internal func localValuesRequestPush() {
        let older = Date(timeIntervalSince1970: 100)
        let newer = Date(timeIntervalSince1970: 200)
        let local = SessionMetaSyncService.Document(
            entries: [
                "shared": entry(title: "Local", updatedAt: newer),
                "local-only": entry(title: "Unsynced", updatedAt: newer),
            ],
            deviceID: "local-device"
        )
        let remote = SessionMetaSyncService.Document(
            entries: ["shared": entry(title: "Remote", updatedAt: older)],
            deviceID: "remote-device"
        )

        let result = SessionMetaSyncService.merge(local: local, remote: remote)

        #expect(result.merged.entries == local.entries)
        #expect(result.localHadNewer)
    }

    @Test("equal timestamps keep divergent local metadata and request reconciliation")
    internal func equalTimestampConflictKeepsLocalValue() {
        let timestamp = Date(timeIntervalSince1970: 100)
        let local = SessionMetaSyncService.Document(
            entries: ["shared": entry(title: "Local", updatedAt: timestamp)],
            deviceID: "local-device"
        )
        let remote = SessionMetaSyncService.Document(
            entries: ["shared": entry(title: "Remote", updatedAt: timestamp)],
            deviceID: "remote-device"
        )

        let result = SessionMetaSyncService.merge(local: local, remote: remote)

        #expect(result.merged.entries == local.entries)
        #expect(result.localHadNewer)
    }

    @Test("identical entries do not request a redundant push")
    internal func identicalEntriesStaySettled() {
        let shared = entry(title: "Same", updatedAt: Date(timeIntervalSince1970: 100))
        let local = SessionMetaSyncService.Document(entries: ["shared": shared], deviceID: "local-device")
        let remote = SessionMetaSyncService.Document(entries: ["shared": shared], deviceID: "remote-device")

        let result = SessionMetaSyncService.merge(local: local, remote: remote)

        #expect(result.merged.entries == local.entries)
        #expect(!result.localHadNewer)
    }
}
