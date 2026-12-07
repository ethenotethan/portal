import Foundation

private let clientStateLog = PortalLogger(category: "ClientStateSnapshot")

/// A deliberately small, allowlisted report. Unlike DiagnosticBundleWriter it
/// never copies logs, error strings, message content, credentials, or URLs.
internal struct ClientStateSnapshot: Codable, Sendable {
    internal struct SessionState: Codable, Sendable {
        internal let displayID: String
        internal let gatewayID: String?
        internal let rpcID: String
        internal let isOwned: Bool
        internal let runState: String?
        internal let messageCount: Int
        internal let isRunning: Bool
    }

    internal struct CachedSession: Codable, Sendable {
        internal let displayID: String
        internal let isStreaming: Bool
        internal let isReady: Bool
        internal let isRemoteTurn: Bool
        internal let approvalCount: Int
        internal let hasClarify: Bool
        internal let activeToolCount: Int
        internal let messageCount: Int
        internal let hasBackgroundBuffer: Bool
    }

    internal struct SessionMapping: Codable, Sendable {
        internal let gatewayID: String
        internal let displayID: String
    }

    internal struct Chat: Codable, Sendable {
        internal let currentRuntimeID: String?
        internal let switchGeneration: Int
        internal let isCreatingSession: Bool
        internal let hasPendingResume: Bool
        internal let isStreaming: Bool
        internal let isSessionReady: Bool
        internal let activeApprovalCount: Int
        internal let hasPendingClarify: Bool
        internal let streamingDisplayIDs: [String]
        internal let stoppingDisplayIDs: [String]
        internal let mappings: [SessionMapping]
        internal let cachedSessions: [CachedSession]
    }

    internal struct TransportEvent: Codable, Sendable {
        internal let timestamp: Date
        internal let direction: String
        internal let name: String
        internal let sessionID: String?
    }

    internal struct Gateway: Codable, Sendable {
        internal let connectionState: String
        internal let isAuthenticated: Bool
        internal let hasCFAuthCookie: Bool
        internal let activeSessionID: String?
        internal let lastSessionKey: String?
        internal let pendingRequestCount: Int
        internal let pendingMethods: [String]
        internal let reconnectAttempt: Int
        internal let lastOpenAt: Date?
        internal let lastCloseAt: Date?
        internal let lastErrorAt: Date?
        internal let recentEvents: [TransportEvent]
        internal let droppedEventCount: Int

        internal init(_ raw: GatewayDebugSnapshot) {
            switch raw.connectionState {
            case "connected", "connecting", "disconnected": connectionState = raw.connectionState
            default:
                if raw.connectionState.hasPrefix("reconnecting") { connectionState = "reconnecting" }
                else if raw.connectionState.hasPrefix("error") { connectionState = "error" }
                else { connectionState = "unknown" }
            }
            isAuthenticated = raw.isAuthenticated
            hasCFAuthCookie = raw.hasCFAuthCookie
            activeSessionID = raw.activeSessionID
            lastSessionKey = raw.lastSessionKey
            pendingRequestCount = raw.pendingRequestIDs.count
            pendingMethods = raw.pendingRequestIDs.map { id in
                let method = raw.pendingRequestMethods[id] ?? ""
                return Self.safeMethods.contains(method) ? method : "redacted"
            }
            reconnectAttempt = raw.reconnectAttempt
            lastOpenAt = raw.lastOpenAt
            lastCloseAt = raw.lastCloseAt
            lastErrorAt = raw.lastErrorAt
            recentEvents = raw.recentEvents.suffix(80).map { event in
                TransportEvent(
                    timestamp: event.timestamp,
                    direction: event.direction.rawValue,
                    name: Self.safeEvents.contains(event.name) ? event.name : "other",
                    sessionID: event.sessionID
                )
            }
            droppedEventCount = raw.droppedEventReasons.reduce(0) { $0 + $1.count }
        }

        private static let safeMethods: Set<String> = [
            "session.create", "session.list", "session.resume", "session.history", "session.info",
            "session.title", "session.close", "prompt.submit", "prompt.interrupt", "approval.respond",
            "clarify.respond", "model.options", "config.set"
        ]
        private static let safeEvents: Set<String> = [
            "connect", "disconnect", "retry", "liveness", "websocket.open", "websocket.close",
            "websocket.failed", "websocket.http", "gateway.ready", "gateway.restart", "session.info",
            "session.title", "message.start", "message.delta", "message.complete", "tool.start",
            "tool.complete", "background.complete", "approval.request", "clarify.request",
            "request.cancel", "request.result", "request.error", "error"
        ]
    }

    internal let schemaVersion: Int
    internal let reportID: UUID
    internal let capturedAt: Date
    internal let selectedSessionID: String?
    internal let isSessionListLoading: Bool
    internal let sessions: [SessionState]
    internal let chat: Chat
    internal let gateway: Gateway

    @MainActor
    internal static func capture(
        sessions list: SessionListViewModel,
        chat: ChatViewModel,
        gateway: GatewayDebugSnapshot,
        now: Date = Date()
    ) -> Self {
        Self(
            schemaVersion: 1,
            reportID: UUID(),
            capturedAt: now,
            selectedSessionID: list.activeSessionID,
            isSessionListLoading: list.isLoading,
            sessions: list.sessions.map { session in
                SessionState(
                    displayID: session.id, gatewayID: session.gatewayID, rpcID: session.rpcID,
                    isOwned: session.isOwned, runState: session.runState?.rawValue,
                    messageCount: session.messageCount, isRunning: session.isRunning
                )
            },
            chat: chat.clientDiagnosticState(),
            gateway: Gateway(gateway)
        )
    }

    /// Keep the serialization allowlist visible to static analysis. Synthesized
    /// `Encodable` reads are opaque to Periphery, while these explicit reads
    /// also make additions to the shareable report reviewable in one place.
    private func auditAllowlistedFields() {
        _ = (schemaVersion, reportID, capturedAt, selectedSessionID, isSessionListLoading)
        sessions.forEach {
            _ = ($0.displayID, $0.gatewayID, $0.rpcID, $0.isOwned, $0.runState, $0.messageCount, $0.isRunning)
        }
        _ = (
            chat.currentRuntimeID, chat.switchGeneration, chat.isCreatingSession, chat.hasPendingResume,
            chat.isStreaming, chat.isSessionReady, chat.activeApprovalCount, chat.hasPendingClarify,
            chat.streamingDisplayIDs, chat.stoppingDisplayIDs
        )
        chat.mappings.forEach { _ = ($0.gatewayID, $0.displayID) }
        chat.cachedSessions.forEach {
            _ = (
                $0.displayID, $0.isStreaming, $0.isReady, $0.isRemoteTurn, $0.approvalCount,
                $0.hasClarify, $0.activeToolCount, $0.messageCount, $0.hasBackgroundBuffer
            )
        }
        _ = (
            gateway.connectionState, gateway.isAuthenticated, gateway.hasCFAuthCookie, gateway.activeSessionID,
            gateway.lastSessionKey, gateway.pendingRequestCount, gateway.pendingMethods, gateway.reconnectAttempt,
            gateway.lastOpenAt, gateway.lastCloseAt, gateway.lastErrorAt, gateway.droppedEventCount
        )
        gateway.recentEvents.forEach { _ = ($0.timestamp, $0.direction, $0.name, $0.sessionID) }
    }

    internal func jsonData() throws -> Data {
        auditAllowlistedFields()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Saves privately on this device first; sharing is a separate, user-driven action.
internal struct ClientStateSnapshotWriter: Sendable {
    internal let rootDirectory: URL

    internal init(rootDirectory: URL = Self.defaultRootDirectory()) {
        self.rootDirectory = rootDirectory
    }

    internal static func defaultRootDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Portal/diagnostics/shareable", isDirectory: true)
    }

    internal func write(_ report: ClientStateSnapshot) throws -> URL {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try report.jsonData()
        let name = "portal-state-\(report.reportID.uuidString)"
        let staging = rootDirectory.appendingPathComponent(".\(name).tmp")
        let final = rootDirectory.appendingPathComponent("\(name).json")
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUnlessOpen
        #endif
        guard FileManager.default.createFile(atPath: staging.path, contents: nil, attributes: attributes) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let handle = try FileHandle(forWritingTo: staging)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
            } catch {
                do {
                    try handle.close()
                } catch {
                    clientStateLog.warning("failed to close staging file: \(String(describing: error))")
                }
                throw error
            }
            try FileManager.default.moveItem(at: staging, to: final)
        } catch {
            do {
                try FileManager.default.removeItem(at: staging)
            } catch {
                clientStateLog.warning("failed to clean staging file: \(String(describing: error))")
            }
            throw error
        }
        return final
    }
}
