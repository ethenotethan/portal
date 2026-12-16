import Foundation
import SwiftUI
import Testing
@testable import Portal

@Suite("Shareable client state diagnostics")
@MainActor
internal struct ClientStateSnapshotTests {
    @Test("preserves distinct selection, gateway, and RPC identities across concurrent sessions")
    internal func capturesSessionRouting() throws {
        let sessions = SessionListViewModel()
        var first = Session(id: "20261206_010101_aaaaaa", messageCount: 3)
        first.gatewayID = "abcdef12"
        first.runState = .streaming
        var second = Session(id: "short999", messageCount: 1)
        second.gatewayID = "short999"
        second.runState = .waitingForUser
        sessions.sessions = [first, second]
        sessions.activeSessionID = first.id
        let chat = ChatViewModel()
        chat.forceStreamingStateForTesting(true, sessionID: first.id)
        chat.forceStreamingStateForTesting(true, sessionID: second.id)
        var gateway = GatewayDebugSnapshot()
        gateway.connectionState = "reconnecting #2"
        gateway.activeSessionID = second.gatewayID
        gateway.pendingRequestIDs = [12]
        gateway.pendingRequestMethods = [12: "session.resume"]

        let report = ClientStateSnapshot.capture(sessions: sessions, chat: chat, gateway: gateway)
        #expect(report.selectedSessionID == first.id)
        #expect(report.gateway.activeSessionID == second.gatewayID)
        #expect(report.gateway.pendingMethods == ["session.resume"])
        #expect(report.sessions.map(\.rpcID) == ["abcdef12", "short999"])
        #expect(report.sessions.first?.displayID == first.id)
        #expect(report.sessions.first?.gatewayID == first.gatewayID)
        #expect(report.sessions.first?.runState == "streaming")
        #expect(report.chat.currentRuntimeID == nil)
        #expect(report.chat.streamingDisplayIDs == [first.id, second.id].sorted())
        #expect(report.chat.cachedSessions.map(\.displayID) == [first.id, second.id].sorted())
        #expect(report.chat.cachedSessions.map(\.isStreaming) == [true, true])

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ClientStateSnapshot.self, from: report.jsonData())
        #expect(decoded.selectedSessionID == first.id)
        #expect(decoded.sessions.map(\.rpcID) == ["abcdef12", "short999"])
        #expect(decoded.chat.streamingDisplayIDs == [first.id, second.id].sorted())
        #expect(decoded.chat.cachedSessions.map(\.displayID) == [first.id, second.id].sorted())
    }

    @Test("exports only allowlisted state, never URL credentials, event details, titles, or messages")
    internal func omitsUntrustedText() throws {
        let sessions = SessionListViewModel()
        var session = Session(id: "safe-id", messageCount: 1)
        session.title = "PRIVATE TITLE MARKER"
        session.preview = "PRIVATE MESSAGE MARKER"
        sessions.sessions = [session]
        let chat = ChatViewModel()
        chat.inputText = "PRIVATE DRAFT MARKER"
        var gateway = GatewayDebugSnapshot()
        gateway.socketURL = "wss://PRIVATE-HOST-MARKER/?token=PRIVATE-TOKEN-MARKER"
        gateway.connectionState = "error: PRIVATE-ERROR-MARKER"
        gateway.lastError = "PRIVATE-LAST-ERROR-MARKER"
        gateway.pendingRequestMethods = [7: "prompt.submit", 8: "PRIVATE-METHOD-MARKER"]
        gateway.pendingRequestIDs = [7, 8]
        gateway.recentEvents = [GatewayDebugSnapshot.EventRecord(
            timestamp: Date(), direction: .error, name: "PRIVATE-EVENT-MARKER", sessionID: session.id,
            detail: "PRIVATE-EVENT-DETAIL-MARKER"
        )]
        gateway.droppedEventReasons = [GatewayDebugSnapshot.DroppedEventReason(
            reason: "PRIVATE-DROP-REASON-MARKER", count: 2, lastAt: Date()
        )]

        let report = ClientStateSnapshot.capture(sessions: sessions, chat: chat, gateway: gateway)
        let text = try #require(String(bytes: report.jsonData(), encoding: .utf8))
        for secret in ["PRIVATE TITLE MARKER", "PRIVATE MESSAGE MARKER", "PRIVATE DRAFT MARKER",
                       "PRIVATE-HOST-MARKER", "PRIVATE-TOKEN-MARKER", "PRIVATE-ERROR-MARKER",
                       "PRIVATE-LAST-ERROR-MARKER", "PRIVATE-METHOD-MARKER", "PRIVATE-EVENT-MARKER",
                       "PRIVATE-EVENT-DETAIL-MARKER", "PRIVATE-DROP-REASON-MARKER"] {
            #expect(!text.contains(secret))
        }
        #expect(report.gateway.connectionState == "error")
        #expect(report.gateway.pendingMethods == ["prompt.submit", "redacted"])
        #expect(report.gateway.droppedEventCount == 2)
    }

    @Test("unknown connection states are redacted from shareable diagnostics")
    internal func redactsUnknownConnectionState() {
        let sessions = SessionListViewModel()
        let chat = ChatViewModel()
        var gateway = GatewayDebugSnapshot()
        gateway.connectionState = "PRIVATE TRANSIENT STATE"

        let report = ClientStateSnapshot.capture(sessions: sessions, chat: chat, gateway: gateway)

        #expect(report.gateway.connectionState == "unknown")
    }

    @Test("transport history keeps only the newest bounded allowlisted events")
    internal func boundsTransportHistory() {
        let sessions = SessionListViewModel()
        let chat = ChatViewModel()
        var gateway = GatewayDebugSnapshot()
        gateway.recentEvents = (0..<82).map { index in
            GatewayDebugSnapshot.EventRecord(
                timestamp: Date(timeIntervalSince1970: TimeInterval(index)),
                direction: .inbound,
                name: index == 81 ? "message.complete" : "private.event.\(index)",
                sessionID: "session-\(index)",
                detail: "not exported"
            )
        }

        let report = ClientStateSnapshot.capture(sessions: sessions, chat: chat, gateway: gateway)

        #expect(report.gateway.recentEvents.count == 80)
        #expect(report.gateway.recentEvents.first?.sessionID == "session-2")
        #expect(report.gateway.recentEvents.first?.name == "other")
        #expect(report.gateway.recentEvents.last?.sessionID == "session-81")
        #expect(report.gateway.recentEvents.last?.name == "message.complete")
    }

    @Test("writes a local JSON file without contacting the gateway")
    internal func writesOfflineReport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = ClientStateSnapshot.capture(
            sessions: SessionListViewModel(), chat: ChatViewModel(), gateway: GatewayDebugSnapshot()
        )
        let url = try ClientStateSnapshotWriter(rootDirectory: root).write(report)
        #expect(url.pathExtension == "json")
        let data = try Data(contentsOf: url)
        #expect(data == (try report.jsonData()))
        #expect(try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test("a duplicate report cannot replace the first private file")
    internal func preservesExistingReport() throws {
        _ = ClientStateSnapshotWriter.defaultRootDirectory()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = ClientStateSnapshot.capture(
            sessions: SessionListViewModel(), chat: ChatViewModel(), gateway: GatewayDebugSnapshot()
        )
        let writer = ClientStateSnapshotWriter(rootDirectory: root)
        let original = try writer.write(report)
        let originalData = try Data(contentsOf: original)

        #expect(throws: (any Error).self) {
            _ = try writer.write(report)
        }
        #expect(try Data(contentsOf: original) == originalData)
        let staging = root.appendingPathComponent(".portal-state-\(report.reportID.uuidString).tmp")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test("diagnostic capture card renders at desktop and compact widths")
    internal func rendersCaptureCard() throws {
        let sessions = SessionListViewModel()
        let chat = ChatViewModel()
        let previousTheme = ThemeManager.shared.buttonTheme
        ThemeManager.shared.buttonTheme = .pill
        defer { ThemeManager.shared.buttonTheme = previousTheme }
        let panel = GatewayDebugPanelView(client: GatewayClient(), sessions: sessions, chat: chat)
        for (name, width, height) in [("desktop", 620.0, 240.0), ("compact", 375.0, 290.0)] {
            let view = panel.clientStateSection(sessions: sessions, chat: chat)
                .padding(16)
                .frame(width: width, height: height, alignment: .topLeading)
                .background(Theme.background)
            let png = try #require(ViewSnapshot.png(view, size: CGSize(width: width, height: height)))
            if let path = ProcessInfo.processInfo.environment["CLIENT_DIAG_CAPTURE_DIR"] {
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("client-state-\(name).png"))
            }
        }
    }
}
