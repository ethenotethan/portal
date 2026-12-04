import Combine
import Foundation
import SwiftUI

/// Someone in the forum on a gateway: its owner, a person the owner invited,
/// or the agent.
internal struct ForumPerson: Identifiable, Equatable, Sendable {
    internal enum Role: String, Sendable {
        case owner, admin, member, agent
    }

    internal let id: String
    internal let name: String
    internal let role: Role
    /// What the person signs in with. Nil for the harness key's holder and
    /// for someone who joined from an invitation token.
    internal var username: String?

    /// The owner and admins invite and revoke members and archive channels.
    internal var isManager: Bool { role == .owner || role == .admin }
    /// A member's connection reaches the forum and nothing else on the gateway.
    internal var isForumOnly: Bool { role == .member }

    internal static func from(_ d: [String: AnyCodable]?) -> ForumPerson? {
        guard let d, let id = d["id"]?.stringValue, !id.isEmpty else { return nil }
        return ForumPerson(
            id: id,
            name: d["name"]?.stringValue ?? id,
            role: Role(rawValue: d["role"]?.stringValue ?? "") ?? .member,
            username: d["username"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}

internal struct ForumChannel: Identifiable, Equatable, Sendable {
    internal let id: String
    internal let name: String
    internal let topic: String
    /// The brief every session the agent starts in this channel is given.
    internal let context: String
    /// The profile this channel's agent runs as. It decides what that agent
    /// can reach, and is the channel's rather than the asker's.
    internal let agentProfile: String
    /// `seq` of the channel's newest message; 0 when it has none.
    internal let lastSeq: Int
    internal let isArchived: Bool

    internal func with(lastSeq: Int) -> ForumChannel {
        ForumChannel(
            id: id, name: name, topic: topic, context: context, agentProfile: agentProfile,
            lastSeq: lastSeq, isArchived: isArchived)
    }

    internal static func from(_ d: [String: AnyCodable]?) -> ForumChannel? {
        guard let d, let id = d["id"]?.stringValue, !id.isEmpty else { return nil }
        return ForumChannel(
            id: id,
            name: d["name"]?.stringValue ?? id,
            topic: d["topic"]?.stringValue ?? "",
            context: d["context"]?.stringValue ?? "",
            agentProfile: d["agent_profile"]?.stringValue ?? "forum",
            lastSeq: d["last_seq"]?.intValue ?? 0,
            isArchived: !(d["archived_at"]?.stringValue ?? "").isEmpty
        )
    }
}

internal struct ForumMessage: Identifiable, Equatable, Sendable {
    /// How the agent's reply stands. A person's message is always `.posted`.
    internal enum Status: String, Sendable {
        case posted = ""
        case working
        case failed
    }

    internal let id: String
    /// Orders every message on the gateway and never repeats.
    internal let seq: Int
    internal let channelID: String
    /// The top-level message this replies to; nil for a top-level message.
    internal let threadID: String?
    internal let authorID: String
    internal let authorName: String
    internal let isAgent: Bool
    internal let body: String
    internal let status: Status
    /// The stored session that wrote an agent reply.
    internal let sessionID: String?
    internal let createdAt: Date

    internal static func from(_ d: [String: AnyCodable]?) -> ForumMessage? {
        guard let d, let id = d["id"]?.stringValue, !id.isEmpty else { return nil }
        let author = d["author"]?.dictionaryValue
        return ForumMessage(
            id: id,
            seq: d["seq"]?.intValue ?? 0,
            channelID: d["channel_id"]?.stringValue ?? "",
            threadID: d["thread_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            authorID: author?["id"]?.stringValue ?? "",
            authorName: author?["name"]?.stringValue ?? "Unknown",
            isAgent: author?["kind"]?.stringValue == "agent",
            body: d["body"]?.stringValue ?? "",
            status: Status(rawValue: d["status"]?.stringValue ?? "") ?? .posted,
            sessionID: d["session_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            createdAt: d["created_at"]?.stringValue.flatMap(LivingArtifact.parseISO) ?? Date()
        )
    }
}

/// One row of what the agent did to write a reply: something said to it,
/// something it said, or a tool it used (by name and a short preview, never
/// the tool's output).
internal struct ForumSessionRow: Identifiable, Equatable, Sendable {
    internal enum Kind: Equatable, Sendable {
        case said(byAgent: Bool, text: String)
        case tool(name: String, preview: String)
    }

    internal let id: Int
    internal let kind: Kind

    internal static func rows(from list: [AnyCodable]) -> [ForumSessionRow] {
        var rows: [ForumSessionRow] = []
        for item in list {
            guard let d = item.dictionaryValue else { continue }
            switch d["role"]?.stringValue {
            case "tool":
                rows.append(ForumSessionRow(id: rows.count, kind: .tool(
                    name: d["name"]?.stringValue ?? "tool", preview: d["context"]?.stringValue ?? "")))
            case "user", "assistant":
                guard let text = d["text"]?.stringValue, !text.isEmpty else { continue }
                rows.append(ForumSessionRow(id: rows.count, kind: .said(
                    byAgent: d["role"]?.stringValue == "assistant", text: text)))
            default:
                continue
            }
        }
        return rows
    }
}

/// A forum change the gateway pushed to every connected client.
internal enum ForumChange: Equatable, Sendable {
    /// A message was posted, or the agent's reply was written or failed. Both
    /// carry the whole message, so a client replaces by id.
    case message(ForumMessage)
    /// A channel was created or archived.
    case channels
    /// A member was invited, renamed or revoked.
    case members

    internal static func from(type: String, payload p: [String: AnyCodable]) -> ForumChange? {
        switch type {
        case "forum.message.posted", "forum.message.updated":
            return ForumMessage.from(p["message"]?.dictionaryValue).map(ForumChange.message)
        case "forum.channel.changed":
            return .channels
        case "forum.member.changed":
            return .members
        default:
            return nil
        }
    }
}

/// What a new account needs: who the person is and what they sign in with.
internal struct ForumNewAccount: Equatable, Sendable {
    internal var username = ""
    internal var name = ""
    internal var password = ""
    internal var role: ForumPerson.Role = .member

    /// Why this cannot be created yet, in words for the form; nil when it can.
    /// The gateway checks again: this only saves a round trip.
    internal var problem: String? {
        let user = username.trimmingCharacters(in: .whitespaces).lowercased()
        if user.range(of: "^[a-z0-9][a-z0-9._-]{1,31}$", options: .regularExpression) == nil {
            return "A username is 2 to 32 characters: letters, digits, dot, dash or underscore."
        }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "A name is required." }
        if password.count < ForumSignIn.minimumPasswordLength {
            return "A password is at least \(ForumSignIn.minimumPasswordLength) characters."
        }
        return nil
    }
}

/// Whether a profile may answer in the forum. `problem` is why not, in words
/// for the owner: the profile is missing, or its terminal is not sandboxed.
internal struct ForumAgentStatus: Equatable, Sendable {
    internal let profile: String
    internal let problem: String?

    internal var isReady: Bool { problem == nil }

    internal static func from(_ d: [String: AnyCodable]) -> ForumAgentStatus {
        ForumAgentStatus(
            profile: d["profile"]?.stringValue ?? "forum",
            problem: d["problem"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// What setting up a forum agent did, for the owner to review.
internal struct ForumAgentSetup: Equatable, Sendable {
    internal let status: ForumAgentStatus
    /// True when the profile was created now, as a clone of the owner's agent.
    internal let created: Bool
    /// The mounts its sandbox was given.
    internal let folders: [String]
    /// Names of the keys the profile holds. Never their values.
    internal let keys: [String]
    /// Sections dropped from the clone's config, e.g. `mcp_servers`.
    internal let removed: [String]
    internal let dockerAvailable: Bool

    internal static func from(_ d: [String: AnyCodable]) -> ForumAgentSetup {
        func strings(_ key: String) -> [String] {
            (d[key]?.arrayValue ?? []).compactMap(\.stringValue)
        }
        return ForumAgentSetup(
            status: ForumAgentStatus.from(d), created: d["created"]?.boolValue ?? false,
            folders: strings("folders"), keys: strings("keys"), removed: strings("removed"),
            dockerAvailable: d["docker_available"]?.boolValue ?? false)
    }
}

/// A host folder the owner shares with a forum agent's sandbox.
internal struct ForumSharedFolder: Equatable, Sendable {
    internal let path: String
    internal let writable: Bool

    /// One per line; a trailing ` rw` makes the folder writable.
    internal static func parse(_ text: String) -> [ForumSharedFolder] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var path = line.trimmingCharacters(in: .whitespaces)
            let writable = path.hasSuffix(" rw")
            if writable { path = String(path.dropLast(3)).trimmingCharacters(in: .whitespaces) }
            return path.isEmpty ? nil : ForumSharedFolder(path: path, writable: writable)
        }
    }
}

internal struct ForumIdentity: Equatable, Sendable {
    internal let me: ForumPerson
    /// How a message addresses the agent, e.g. `@portal`.
    internal let agentMention: String
}

internal struct ForumPage: Equatable, Sendable {
    internal let messages: [ForumMessage]
    internal let hasMore: Bool
}

/// The slice of the gateway `ForumStore` depends on, so tests drive the store
/// with a fake. A nil result means the gateway has no `forum.*` surface.
@MainActor
internal protocol ForumGateway: AnyObject, Sendable {
    var eventStream: PassthroughSubject<(GatewayEvent, String?), Never> { get }

    func forumWhoami() async throws -> ForumIdentity?
    func forumMembers() async throws -> [ForumPerson]
    func forumCreateAccount(_ account: ForumNewAccount) async throws -> ForumPerson
    /// Change this client's own password; `token` keeps this device signed in.
    func forumChangePassword(current: String, new: String, token: String) async throws
    /// Set someone else's password, which signs them out everywhere.
    func forumResetPassword(memberID: String, password: String) async throws
    /// Sign this device out of its account.
    func forumLogout(token: String) async throws
    func forumRevoke(memberID: String) async throws
    func forumChannels() async throws -> [ForumChannel]
    func forumCreateChannel(name: String, topic: String) async throws -> ForumChannel
    func forumUpdateChannel(id: String, context: String?, agentProfile: String?) async throws -> ForumChannel
    func forumAgentStatus(profile: String) async throws -> ForumAgentStatus
    func forumAgentSetup(profile: String, folders: [ForumSharedFolder]) async throws -> ForumAgentSetup
    func forumArchiveChannel(id: String) async throws
    /// Change this client's own display name.
    func forumRename(name: String) async throws -> ForumPerson
    func forumMessages(channelID: String, beforeSeq: Int?) async throws -> ForumPage
    /// The posted message and, when it mentioned the agent, the agent's
    /// placeholder reply.
    func forumPost(channelID: String, body: String, threadID: String?) async throws -> [ForumMessage]
    /// What the agent did to write `messageID`, an agent reply. The session is
    /// the channel agent's, which no client's own session list holds.
    func forumThreadSession(messageID: String) async throws -> [ForumSessionRow]
}

/// A sign-in link the reader opened: the gateway to connect to and the token
/// to connect with. Held until they confirm, because the link chose the gateway.
internal struct ForumJoinRequest: Identifiable, Equatable, Sendable {
    internal let gateway: String
    internal let token: String
    internal let name: String

    internal var id: String { gateway + token }

    /// The host the reader is asked to trust.
    internal var host: String { URL(string: gateway)?.host ?? gateway }

    /// What the saved gateway is called in Portal's gateway switcher.
    internal var gatewayName: String {
        name.isEmpty ? "Forum · \(host)" : "Forum · \(host) (\(name))"
    }
}

private struct OpenForumSignInKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    /// Opens the username-and-password sign-in form. Set at the app's root so
    /// the first-run screen can offer it before any gateway is configured.
    internal var openForumSignIn: (@MainActor () -> Void)? {
        get { self[OpenForumSignInKey.self] }
        set { self[OpenForumSignInKey.self] = newValue }
    }
}

/// The surfaces a member's Portal has: the gateway answers that connection
/// for the forum and for what its owner has shared.
internal enum MemberSurface: Hashable, Sendable {
    case forum
    case artifacts
}
