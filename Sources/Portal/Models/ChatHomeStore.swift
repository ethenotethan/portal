import Foundation

/// Local preference, not a new gateway session type. A gateway edit cannot make
/// a remembered session ID applicable to the new server.
internal struct ChatHomeScope: Equatable {
    internal let gatewayID: UUID?
    internal let address: String

    fileprivate var key: String { "portal.chatHome.\(gatewayID?.uuidString ?? "legacy").\(address)" }
    internal var threadStorageKey: String { "portal.privateThreads.\(gatewayID?.uuidString ?? "legacy").\(address)" }
}

internal struct ChatHomeStore {
    internal var defaults: UserDefaults = .standard

    internal func sessionID(for scope: ChatHomeScope) -> String? {
        defaults.string(forKey: scope.key)
    }

    internal func remember(_ sessionID: String, for scope: ChatHomeScope) {
        defaults.set(sessionID, forKey: scope.key)
    }


    /// For an upgrade without a pointer, only adopt a gateway-listed, known
    /// Portal conversation, never a cron job, an external chat, or local-only history.
    internal static func existingConversation(in sessions: [Session]) -> Session? {
        sessions.filter {
            $0.isOwned && !$0.isArchived && ($0.source == "tui" || $0.source == "portal")
                && $0.id != $0.gatewayID
        }.max {
            let lhs = $0.lastActive ?? $0.startedAt ?? .distantPast
            let rhs = $1.lastActive ?? $1.startedAt ?? .distantPast
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
    }
}
