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

    @Test("config documents preserve per-session metadata across the wire boundary")
    internal func documentCodableRoundTrip() throws {
        let updatedAt = Date(timeIntervalSince1970: 100)
        var document = SessionMetaSyncService.Document()
        #expect(document.entries.isEmpty)
        #expect(document.deviceID.isEmpty)

        document.deviceID = "local-device"
        document.entries["session-1"] = SessionMetaSyncService.Entry(
            customTitle: "Pinned work",
            pinned: true,
            archived: false,
            tags: ["active", "personal"],
            updatedAt: updatedAt
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let decoded = try decoder.decode(
            SessionMetaSyncService.Document.self,
            from: encoder.encode(document)
        )

        #expect(decoded.deviceID == document.deviceID)
        #expect(decoded.entries == document.entries)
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
