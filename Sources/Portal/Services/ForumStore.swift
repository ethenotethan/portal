import Combine
import Foundation

/// The forum on the connected gateway: who this client is there, the channels,
/// the people, and the messages of every channel that has been opened.
///
/// The gateway is the only copy of the conversation. This store keeps what has
/// been fetched, applies the changes the gateway pushes, and remembers per
/// channel the last message this device showed, which is all "unread" means.
@MainActor
internal final class ForumStore: ObservableObject {
    /// Nil until the gateway has answered; nil afterwards on a gateway with no forum.
    @Published internal private(set) var identity: ForumIdentity?
    @Published internal private(set) var channels: [ForumChannel] = []
    @Published internal private(set) var members: [ForumPerson] = []
    @Published internal private(set) var messagesByChannel: [String: [ForumMessage]] = [:]
    @Published internal private(set) var hasOlderByChannel: [String: Bool] = [:]
    /// The last `seq` this device showed in each channel.
    @Published internal private(set) var lastSeenByChannel: [String: Int] = [:]
    /// Why the last action did not land, for the view to show.
    @Published internal var failure: String?

    /// The channel on screen. A message arriving there is read on arrival.
    internal var visibleChannelID: String? {
        didSet { if let visibleChannelID { markRead(visibleChannelID) } }
    }

    private var client: (any ForumGateway)?
    private var eventCancellable: AnyCancellable?
    private let defaults: UserDefaults
    private static let lastSeenKey = "forum.lastSeenByChannel"

    internal init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lastSeenByChannel = (defaults.dictionary(forKey: Self.lastSeenKey) as? [String: Int]) ?? [:]
    }

    internal var me: ForumPerson? { identity?.me }

    /// True when this client is on the gateway's key and nobody has an admin
    /// account yet: the moment to make one in the key holder's own name.
    internal var needsAdminAccount: Bool {
        me?.role == .owner && !members.contains { $0.role == .admin }
    }

    /// True when this connection reaches the forum and nothing else, so the
    /// rest of the app has nothing to show.
    internal var isForumOnly: Bool { me?.isForumOnly ?? false }

    internal func setClient(_ client: (any ForumGateway)?) {
        guard self.client !== client else { return }
        self.client = client
        identity = nil
        channels = []
        members = []
        messagesByChannel = [:]
        hasOlderByChannel = [:]
        eventCancellable = client?.eventStream
            .receive(on: RunLoop.main)
            .sink { [weak self] event, _ in
                if case .forumChanged(let change) = event { self?.apply(change) }
            }
        Task { await load() }
    }

    /// Who this client is, the channels and the people. A gateway without a
    /// forum answers nil and the store stays empty.
    internal func load() async {
        guard let client else { return }
        do {
            guard let identity = try await client.forumWhoami() else {
                self.identity = nil
                return
            }
            self.identity = identity
            async let fetchedChannels = client.forumChannels()
            async let fetchedMembers = client.forumMembers()
            adopt(try await fetchedChannels)
            members = try await fetchedMembers
        } catch {
            failure = Self.describe(error, doing: "load the forum")
        }
    }

    /// Fetch a channel's newest messages. Called when it is opened and again
    /// on return to it, since changes pushed while disconnected were missed.
    internal func open(_ channelID: String) async {
        guard let client else { return }
        do {
            let page = try await client.forumMessages(channelID: channelID, beforeSeq: nil)
            messagesByChannel[channelID] = page.messages
            hasOlderByChannel[channelID] = page.hasMore
            if visibleChannelID == channelID { markRead(channelID) }
        } catch {
            failure = Self.describe(error, doing: "load messages")
        }
    }

    internal func loadOlder(_ channelID: String) async {
        guard let client, hasOlderByChannel[channelID] == true,
              let oldest = messagesByChannel[channelID]?.first else { return }
        do {
            let page = try await client.forumMessages(channelID: channelID, beforeSeq: oldest.seq)
            messagesByChannel[channelID] = page.messages + (messagesByChannel[channelID] ?? [])
            hasOlderByChannel[channelID] = page.hasMore
        } catch {
            failure = Self.describe(error, doing: "load older messages")
        }
    }

    /// Post as this client. Returns false when it was not stored, so the
    /// composer keeps the words.
    internal func post(channelID: String, body: String, threadID: String?) async -> Bool {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard let client else {
            failure = "Not connected to a gateway."
            return false
        }
        do {
            for message in try await client.forumPost(channelID: channelID, body: text, threadID: threadID) {
                apply(.message(message))
            }
            failure = nil
            return true
        } catch {
            failure = Self.describe(error, doing: "post the message")
            return false
        }
    }

    internal func createChannel(name: String, topic: String) async -> ForumChannel? {
        guard let client else { return nil }
        do {
            let channel = try await client.forumCreateChannel(name: name, topic: topic)
            adopt(channels.filter { $0.id != channel.id } + [channel])
            failure = nil
            return channel
        } catch {
            failure = Self.describe(error, doing: "create the channel")
            return nil
        }
    }

    /// Replace a channel's brief. Returns false when it was not saved, so the
    /// editor keeps the text.
    internal func updateContext(_ channelID: String, context: String) async -> Bool {
        guard let client else { return false }
        do {
            let channel = try await client.forumUpdateChannel(id: channelID, context: context, agentProfile: nil)
            adopt(channels.filter { $0.id != channel.id } + [channel])
            failure = nil
            return true
        } catch {
            failure = Self.describe(error, doing: "save the channel's context")
            return false
        }
    }

    /// Whether a profile may answer in the forum right now.
    internal func agentStatus(profile: String) async -> ForumAgentStatus? {
        guard let client else { return nil }
        do {
            return try await client.forumAgentStatus(profile: profile)
        } catch {
            failure = Self.describe(error, doing: "check the agent")
            return nil
        }
    }

    /// Make a profile a forum agent: a clone of the owner's, sandboxed to `folders`.
    internal func setUpAgent(profile: String, folders: [ForumSharedFolder]) async -> ForumAgentSetup? {
        guard let client else { return nil }
        do {
            let result = try await client.forumAgentSetup(profile: profile, folders: folders)
            failure = nil
            return result
        } catch {
            failure = Self.describe(error, doing: "set up the agent")
            return nil
        }
    }

    /// Bind a channel to the profile its agent runs as.
    internal func bindAgent(_ channelID: String, profile: String) async -> Bool {
        guard let client else { return false }
        do {
            let channel = try await client.forumUpdateChannel(id: channelID, context: nil, agentProfile: profile)
            adopt(channels.filter { $0.id != channel.id } + [channel])
            failure = nil
            return true
        } catch {
            failure = Self.describe(error, doing: "change this channel's agent")
            return false
        }
    }

    /// Change the name this client posts under.
    internal func renameMe(_ name: String) async -> Bool {
        guard let client, let identity else { return false }
        do {
            let renamed = try await client.forumRename(name: name)
            self.identity = ForumIdentity(me: renamed, agentMention: identity.agentMention)
            members = members.map { $0.id == renamed.id ? renamed : $0 }
            failure = nil
            return true
        } catch {
            failure = Self.describe(error, doing: "change your name")
            return false
        }
    }

    internal func archiveChannel(_ channelID: String) async {
        guard let client else { return }
        do {
            try await client.forumArchiveChannel(id: channelID)
            adopt(channels.filter { $0.id != channelID })
            failure = nil
        } catch {
            failure = Self.describe(error, doing: "archive the channel")
        }
    }

    /// Create an account someone signs in with. Nil when the gateway refused;
    /// the reason is in `failure`.
    internal func createAccount(_ account: ForumNewAccount) async -> ForumPerson? {
        guard let client else { return nil }
        do {
            let member = try await client.forumCreateAccount(account)
            members = members.filter { $0.id != member.id } + [member]
            failure = nil
            return member
        } catch {
            failure = Self.describe(error, doing: "create the account")
            return nil
        }
    }

    internal func changePassword(current: String, new: String, token: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.forumChangePassword(current: current, new: new, token: token)
            failure = nil
            return true
        } catch {
            failure = Self.describe(error, doing: "change the password")
            return false
        }
    }

    internal func resetPassword(memberID: String, password: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.forumResetPassword(memberID: memberID, password: password)
            failure = nil
            return true
        } catch {
            failure = Self.describe(error, doing: "reset the password")
            return false
        }
    }

    /// Tell the gateway this device is signing out, so its token stops
    /// working. Best effort: the caller forgets the token either way.
    internal func signOut(token: String) async {
        do {
            try await client?.forumLogout(token: token)
        } catch {
            // Not shown: the reader is leaving, and the token is dropped here regardless.
            // It stays valid on the gateway until its account's password changes.
        }
    }

    internal func revoke(_ memberID: String) async {
        guard let client else { return }
        do {
            try await client.forumRevoke(memberID: memberID)
            members.removeAll { $0.id == memberID }
            failure = nil
        } catch {
            failure = Self.describe(error, doing: "revoke access")
        }
    }

    /// What the agent did to write one of its replies. Nil when it could not
    /// be read; the reason is in `failure`.
    internal func threadSession(messageID: String) async -> [ForumSessionRow]? {
        guard let client else { return nil }
        do {
            let rows = try await client.forumThreadSession(messageID: messageID)
            failure = nil
            return rows
        } catch {
            failure = Self.describe(error, doing: "read the agent's session")
            return nil
        }
    }

    // MARK: - Reading

    /// A channel's top-level messages, oldest first.
    internal func topLevel(in channelID: String) -> [ForumMessage] {
        (messagesByChannel[channelID] ?? []).filter { $0.threadID == nil }
    }

    internal func replies(to messageID: String, in channelID: String) -> [ForumMessage] {
        (messagesByChannel[channelID] ?? []).filter { $0.threadID == messageID }
    }

    internal func isUnread(_ channel: ForumChannel) -> Bool {
        channel.lastSeq > (lastSeenByChannel[channel.id] ?? 0)
    }

    internal var hasUnread: Bool { channels.contains(where: isUnread) }

    internal func markRead(_ channelID: String) {
        guard let channel = channels.first(where: { $0.id == channelID }),
              channel.lastSeq > (lastSeenByChannel[channelID] ?? 0) else { return }
        lastSeenByChannel[channelID] = channel.lastSeq
        defaults.set(lastSeenByChannel, forKey: Self.lastSeenKey)
    }

    // MARK: - Changes

    /// Apply a change the gateway pushed, or one this client just made.
    internal func apply(_ change: ForumChange) {
        switch change {
        case .message(let message):
            if var list = messagesByChannel[message.channelID] {
                if let index = list.firstIndex(where: { $0.id == message.id }) {
                    list[index] = message
                } else {
                    list.append(message)
                    list.sort { $0.seq < $1.seq }
                }
                messagesByChannel[message.channelID] = list
            }
            if let index = channels.firstIndex(where: { $0.id == message.channelID }),
               channels[index].lastSeq < message.seq {
                channels[index] = channels[index].with(lastSeq: message.seq)
            }
            if visibleChannelID == message.channelID { markRead(message.channelID) }
        case .channels:
            Task { await refreshChannels() }
        case .members:
            // A rename or a revoke may be about this client.
            Task { await load() }
        }
    }

    private func refreshChannels() async {
        guard let client else { return }
        do {
            adopt(try await client.forumChannels())
        } catch {
            failure = Self.describe(error, doing: "refresh channels")
        }
    }

    /// Take a channel list. A channel this device has never shown starts read:
    /// history that predates this client is not news.
    private func adopt(_ fetched: [ForumChannel]) {
        channels = fetched.filter { !$0.isArchived }.sorted { $0.name < $1.name }
        var changed = false
        for channel in channels where lastSeenByChannel[channel.id] == nil {
            lastSeenByChannel[channel.id] = channel.lastSeq
            changed = true
        }
        if changed { defaults.set(lastSeenByChannel, forKey: Self.lastSeenKey) }
    }

    private static func describe(_ error: Error, doing action: String) -> String {
        "Couldn't \(action): \(error.localizedDescription)"
    }
}
