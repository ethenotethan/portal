import Combine
import Foundation
import Testing
@testable import Portal

// The forum client: what the wire shapes parse into, and what the store shows
// after each action and each change the gateway pushes.

private func message(
    _ id: String, seq: Int, channel: String = "c-general", thread: String? = nil,
    author: String = "Ada", agent: Bool = false, body: String = "hello",
    status: ForumMessage.Status = .posted, session: String? = nil
) -> ForumMessage {
    ForumMessage(
        id: id, seq: seq, channelID: channel, threadID: thread, authorID: agent ? "portal" : "u-1",
        authorName: agent ? "Portal" : author, isAgent: agent, body: body, status: status,
        sessionID: session, createdAt: Date(timeIntervalSince1970: 0))
}

private func channel(_ id: String, _ name: String, lastSeq: Int = 0) -> ForumChannel {
    ForumChannel(
        id: id, name: name, topic: "", context: "", agentProfile: "forum", lastSeq: lastSeq, isArchived: false)
}

private struct Refused: LocalizedError {
    internal var errorDescription: String? { "only the owner or an admin can do that" }
}

@MainActor
private final class FakeForumGateway: ForumGateway {
    internal let eventStream = PassthroughSubject<(GatewayEvent, String?), Never>()
    internal var identity: ForumIdentity? = ForumIdentity(
        me: ForumPerson(id: "owner", name: "Grace", role: .owner), agentMention: "@portal")
    internal var channels = [channel("c-general", "general", lastSeq: 2), channel("c-dev", "dev")]
    internal var members = [ForumPerson(id: "owner", name: "Grace", role: .owner)]
    internal var pages: [String: [ForumMessage]] = [
        "c-general": [message("m-1", seq: 1), message("m-2", seq: 2)],
    ]
    internal var pageSize = 50
    internal var failure: Error?
    internal private(set) var posted: [(channelID: String, body: String, threadID: String?)] = []
    private var nextSeq = 100

    internal func forumWhoami() async throws -> ForumIdentity? {
        if let failure { throw failure }
        return identity
    }

    internal func forumMembers() async throws -> [ForumPerson] {
        if let failure { throw failure }
        return members
    }

    internal func forumCreateAccount(_ account: ForumNewAccount) async throws -> ForumPerson {
        if let failure { throw failure }
        let member = ForumPerson(
            id: "u-\(members.count)", name: account.name, role: account.role, username: account.username)
        members.append(member)
        return member
    }

    internal private(set) var passwordChanges: [String] = []
    internal private(set) var signedOutTokens: [String] = []

    internal func forumChangePassword(current: String, new: String, token: String) async throws {
        if let failure { throw failure }
        passwordChanges.append("own")
    }

    internal func forumResetPassword(memberID: String, password: String) async throws {
        if let failure { throw failure }
        passwordChanges.append(memberID)
    }

    internal func forumLogout(token: String) async throws {
        if let failure { throw failure }
        signedOutTokens.append(token)
    }

    internal func forumRevoke(memberID: String) async throws {
        if let failure { throw failure }
        members.removeAll { $0.id == memberID }
    }

    internal func forumChannels() async throws -> [ForumChannel] {
        if let failure { throw failure }
        return channels
    }

    internal func forumCreateChannel(name: String, topic: String) async throws -> ForumChannel {
        if let failure { throw failure }
        let created = ForumChannel(
            id: "c-\(name)", name: name, topic: topic, context: "", agentProfile: "forum", lastSeq: 0,
            isArchived: false)
        channels.append(created)
        return created
    }

    internal func forumUpdateChannel(id: String, context: String?, agentProfile: String?) async throws -> ForumChannel {
        if let failure { throw failure }
        guard let index = channels.firstIndex(where: { $0.id == id }) else { throw Refused() }
        let old = channels[index]
        channels[index] = ForumChannel(
            id: old.id, name: old.name, topic: old.topic, context: context ?? old.context,
            agentProfile: agentProfile ?? old.agentProfile, lastSeq: old.lastSeq, isArchived: false)
        return channels[index]
    }

    internal var transcript: [ForumSessionRow] = []

    internal func forumThreadSession(messageID: String) async throws -> [ForumSessionRow] {
        if let failure { throw failure }
        return transcript
    }

    internal var readyProfiles: Set<String> = []
    internal private(set) var setUps: [(profile: String, folders: [ForumSharedFolder])] = []

    internal func forumAgentStatus(profile: String) async throws -> ForumAgentStatus {
        if let failure { throw failure }
        return ForumAgentStatus(profile: profile, problem: readyProfiles.contains(profile) ? nil : "not set up yet")
    }

    internal func forumAgentSetup(profile: String, folders: [ForumSharedFolder]) async throws -> ForumAgentSetup {
        if let failure { throw failure }
        setUps.append((profile, folders))
        let created = readyProfiles.insert(profile).inserted
        return ForumAgentSetup(
            status: ForumAgentStatus(profile: profile, problem: nil), created: created,
            folders: folders.map { "\($0.path):/workspace/x" + ($0.writable ? "" : ":ro") },
            keys: ["MODEL_KEY"], removed: ["mcp_servers"], dockerAvailable: true)
    }

    internal func forumRename(name: String) async throws -> ForumPerson {
        if let failure { throw failure }
        guard let me = identity?.me else { throw Refused() }
        let renamed = ForumPerson(id: me.id, name: name, role: me.role)
        members = members.map { $0.id == me.id ? renamed : $0 }
        return renamed
    }

    internal func forumArchiveChannel(id: String) async throws {
        if let failure { throw failure }
        channels.removeAll { $0.id == id }
    }

    internal func forumMessages(channelID: String, beforeSeq: Int?) async throws -> ForumPage {
        if let failure { throw failure }
        let older = (pages[channelID] ?? []).filter { $0.seq < (beforeSeq ?? Int.max) }
        return ForumPage(messages: Array(older.suffix(pageSize)), hasMore: older.count > pageSize)
    }

    internal func forumPost(channelID: String, body: String, threadID: String?) async throws -> [ForumMessage] {
        if let failure { throw failure }
        posted.append((channelID, body, threadID))
        nextSeq += 1
        let sent = message("m-\(nextSeq)", seq: nextSeq, channel: channelID, thread: threadID, author: "Grace", body: body)
        guard body.contains("@portal") else { return [sent] }
        nextSeq += 1
        return [sent, message("m-\(nextSeq)", seq: nextSeq, channel: channelID, thread: threadID ?? sent.id,
                              agent: true, body: "", status: .working)]
    }
}

@MainActor
private func makeStore(_ gateway: FakeForumGateway) async -> ForumStore {
    let name = "forum-tests-\(UUID().uuidString)"
    let store = ForumStore(defaults: UserDefaults(suiteName: name) ?? .standard)
    store.setClient(gateway)
    await store.load()
    return store
}

@Suite("Forum wire shapes")
internal struct ForumWireTests {
    @Test("a message parses with its author, thread and agent status")
    internal func parsesMessage() {
        let parsed = ForumMessage.from([
            "id": AnyCodable("m-9"), "seq": AnyCodable(9), "channel_id": AnyCodable("c-1"),
            "thread_id": AnyCodable("m-3"), "body": AnyCodable(""), "status": AnyCodable("working"),
            "session_id": AnyCodable("20261130_1"), "created_at": AnyCodable("2026-11-30T09:14:03+00:00"),
            "author": .dictionary([
                "id": AnyCodable("portal"), "name": AnyCodable("Portal"), "kind": AnyCodable("agent"),
            ]),
        ])
        #expect(parsed?.threadID == "m-3")
        #expect(parsed?.isAgent == true)
        #expect(parsed?.status == .working)
        #expect(parsed?.sessionID == "20261130_1")

        let plain = ForumMessage.from([
            "id": AnyCodable("m-1"), "seq": AnyCodable(1), "channel_id": AnyCodable("c-1"),
            "body": AnyCodable("hi"),
            "author": .dictionary(["id": AnyCodable("u-1"), "name": AnyCodable("Ada"), "kind": AnyCodable("user")]),
        ])
        #expect(plain?.threadID == nil && plain?.status == .posted && plain?.isAgent == false)
        #expect(ForumMessage.from(["body": AnyCodable("no id")]) == nil)
    }

    @Test("a role decides what a person can manage and whether the app is forum-only")
    internal func roles() {
        let member = ForumPerson.from(["id": AnyCodable("u-1"), "name": AnyCodable("Ada"), "role": AnyCodable("member")])
        let admin = ForumPerson.from(["id": AnyCodable("u-2"), "name": AnyCodable("Bo"), "role": AnyCodable("admin")])
        let owner = ForumPerson.from(["id": AnyCodable("owner"), "name": AnyCodable("Grace"), "role": AnyCodable("owner")])
        #expect(member?.isForumOnly == true && member?.isManager == false)
        #expect(admin?.isForumOnly == false && admin?.isManager == true)
        #expect(owner?.isForumOnly == false && owner?.isManager == true)
        // An unrecognised role gets the least: the forum only.
        let odd = ForumPerson.from(["id": AnyCodable("u-3"), "role": AnyCodable("superuser")])
        #expect(odd?.role == .member)
    }

    @Test("the four forum events parse into one change each")
    internal func parsesEvents() {
        let body: AnyCodable = .dictionary([
            "channel_id": AnyCodable("c-1"),
            "message": .dictionary([
                "id": AnyCodable("m-1"), "seq": AnyCodable(1), "channel_id": AnyCodable("c-1"),
                "body": AnyCodable("hi"),
                "author": .dictionary(["id": AnyCodable("u-1"), "name": AnyCodable("Ada"), "kind": AnyCodable("user")]),
            ]),
        ])
        for type in ["forum.message.posted", "forum.message.updated"] {
            guard case .forumChanged(.message(let parsed)) = GatewayEvent.from(type: type, payload: body) else {
                Issue.record("\(type) did not parse as a message change")
                continue
            }
            #expect(parsed.id == "m-1")
        }
        if case .forumChanged(.channels) = GatewayEvent.from(type: "forum.channel.changed", payload: nil) {} else {
            Issue.record("forum.channel.changed did not parse as a channel change")
        }
        if case .forumChanged(.members) = GatewayEvent.from(type: "forum.member.changed", payload: nil) {} else {
            Issue.record("forum.member.changed did not parse as a member change")
        }
        // A message event with no message is not a change anyone can apply.
        if case .forumChanged = GatewayEvent.from(type: "forum.message.posted", payload: nil) {
            Issue.record("an empty message event parsed as a change")
        }
    }

    @Test("a channel carries the context its agent sessions start with")
    internal func parsesChannelContext() {
        let parsed = ForumChannel.from([
            "id": AnyCodable("c-1"), "name": AnyCodable("ops"), "context": AnyCodable("Deploys run from ~/infra."),
            "last_seq": AnyCodable(7),
        ])
        #expect(parsed?.context == "Deploys run from ~/infra.")
        #expect(parsed?.with(lastSeq: 9).context == "Deploys run from ~/infra.")
        #expect(ForumChannel.from(["id": AnyCodable("c-2"), "name": AnyCodable("old")])?.context.isEmpty == true)
    }

    @Test("a sign-in link round-trips through the deep link")
    internal func signInLink() {
        // Built from the prefix so the secret scanner does not read a made-up token as a key.
        let made = PortalDeepLink.forumTokenPrefix + "made-up"
        let join = PortalDeepLink.forumJoin(
            gateway: "wss://harness.example.com/v1/ws", token: made, name: "Ada Lovelace")
        #expect(join.url?.scheme == "hermesnative")
        #expect(join.url.flatMap(PortalDeepLink.init(url:)) == join)

        let request = ForumJoinRequest(gateway: "wss://harness.example.com/v1/ws", token: "hfm_x", name: "Ada")
        #expect(request.host == "harness.example.com")
        #expect(request.gatewayName == "Forum · harness.example.com (Ada)")
    }

    @Test("a sign-in link is refused unless it names a socket and a member's token")
    internal func refusesBadSignInLinks() {
        func parse(_ query: String) -> PortalDeepLink? {
            URL(string: "hermesnative://forum-join?\(query)").flatMap(PortalDeepLink.init(url:))
        }
        #expect(parse("gateway=ws://10.0.0.5:8642/v1/ws&token=hfm_ok") != nil)
        // An owner's key, or anything else that is not a member token.
        #expect(parse("gateway=wss://h.example/v1/ws&token=not-a-member-token") == nil)
        #expect(parse("gateway=wss://h.example/v1/ws") == nil)
        // Not a socket address.
        #expect(parse("gateway=https://h.example/v1/ws&token=hfm_ok") == nil)
        #expect(parse("gateway=file:///etc/passwd&token=hfm_ok") == nil)
        #expect(parse("gateway=wss:///v1/ws&token=hfm_ok") == nil)
        #expect(parse("token=hfm_ok") == nil)
        #expect(parse("gateway=wss://h.example/v1/ws&token=hfm_" + String(repeating: "a", count: 300)) == nil)
    }

    @Test("a thread's session parses into what was said and which tools ran")
    internal func parsesSessionRows() {
        let rows = ForumSessionRow.rows(from: [
            .dictionary(["role": AnyCodable("user"), "text": AnyCodable("Grace: @portal what broke?")]),
            .dictionary(["role": AnyCodable("tool"), "name": AnyCodable("terminal"), "context": AnyCodable("git log -1")]),
            .dictionary(["role": AnyCodable("assistant"), "text": AnyCodable("Deploy 41.")]),
            .dictionary(["role": AnyCodable("assistant"), "text": AnyCodable("")]),
            .dictionary(["role": AnyCodable("system"), "text": AnyCodable("hidden")]),
            AnyCodable("not a row"),
        ])
        #expect(rows.map(\.kind) == [
            .said(byAgent: false, text: "Grace: @portal what broke?"),
            .tool(name: "terminal", preview: "git log -1"),
            .said(byAgent: true, text: "Deploy 41."),
        ])
        #expect(rows.map(\.id) == [0, 1, 2])
    }

    @Test("the forum capability gates the surface")
    internal func capability() {
        func capabilities(_ names: Set<String>) -> GatewayCapabilities {
            GatewayCapabilities(
                gatewayVersion: nil, agentVersion: nil, capabilityNames: names,
                hasImageInput: false, hasACPImagePrompts: false,
                source: .gateway(method: "gateway.capabilities"))
        }
        #expect(capabilities(["forum", "forum.message"]).supportsForum)
        #expect(!capabilities(["artifact.comment", "platform.forums"]).supportsForum)
    }
}

@Suite("Forum store")
@MainActor
internal struct ForumStoreTests {
    @Test("loading shows who I am, the channels by name and the people")
    internal func loads() async {
        let store = await makeStore(FakeForumGateway())
        #expect(store.me?.name == "Grace")
        #expect(store.channels.map(\.name) == ["dev", "general"])
        #expect(store.members.count == 1)
        #expect(!store.isForumOnly)
    }

    @Test("a gateway without a forum leaves the store empty and says nothing")
    internal func noForum() async {
        let gateway = FakeForumGateway()
        gateway.identity = nil
        let store = await makeStore(gateway)
        #expect(store.identity == nil && store.channels.isEmpty && store.failure == nil)
    }

    @Test("a member's connection makes the app forum-only")
    internal func memberIsForumOnly() async {
        let gateway = FakeForumGateway()
        gateway.identity = ForumIdentity(me: ForumPerson(id: "u-1", name: "Ada", role: .member), agentMention: "@portal")
        #expect(await makeStore(gateway).isForumOnly)
    }

    @Test("opening a channel shows its messages as threads")
    internal func opensChannel() async {
        let gateway = FakeForumGateway()
        gateway.pages["c-general"] = [
            message("m-1", seq: 1), message("m-2", seq: 2, thread: "m-1"), message("m-3", seq: 3),
        ]
        let store = await makeStore(gateway)
        await store.open("c-general")
        #expect(store.topLevel(in: "c-general").map(\.id) == ["m-1", "m-3"])
        #expect(store.replies(to: "m-1", in: "c-general").map(\.id) == ["m-2"])
    }

    @Test("older messages load in front of what is shown")
    internal func loadsOlder() async {
        let gateway = FakeForumGateway()
        gateway.pageSize = 2
        gateway.pages["c-general"] = (1...5).map { message("m-\($0)", seq: $0) }
        let store = await makeStore(gateway)
        await store.open("c-general")
        #expect(store.messagesByChannel["c-general"]?.map(\.seq) == [4, 5])
        #expect(store.hasOlderByChannel["c-general"] == true)
        await store.loadOlder("c-general")
        await store.loadOlder("c-general")
        #expect(store.messagesByChannel["c-general"]?.map(\.seq) == [1, 2, 3, 4, 5])
        #expect(store.hasOlderByChannel["c-general"] == false)
    }

    @Test("posting shows the message, and the agent's placeholder when it was mentioned")
    internal func posts() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        await store.open("c-general")

        #expect(await store.post(channelID: "c-general", body: "  @portal what broke?  ", threadID: nil))
        #expect(gateway.posted.last?.body == "@portal what broke?")
        let shown = store.messagesByChannel["c-general"] ?? []
        #expect(shown.suffix(2).map(\.status) == [.posted, .working])
        #expect(shown.last?.threadID == shown.dropLast().last?.id)

        #expect(!(await store.post(channelID: "c-general", body: "   ", threadID: nil)))
        #expect(gateway.posted.count == 1)
    }

    @Test("a post that fails says why and is not shown")
    internal func postFails() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        await store.open("c-general")
        gateway.failure = Refused()
        #expect(!(await store.post(channelID: "c-general", body: "hello", threadID: nil)))
        #expect(store.failure?.contains("only the owner or an admin") == true)
        #expect(store.messagesByChannel["c-general"]?.count == 2)
    }

    @Test("the agent's reply replaces its placeholder when it arrives")
    internal func replySettles() async {
        let store = await makeStore(FakeForumGateway())
        await store.open("c-general")
        store.apply(.message(message("m-9", seq: 9, thread: "m-1", agent: true, body: "", status: .working)))
        store.apply(.message(message("m-9", seq: 9, thread: "m-1", agent: true, body: "Deploy 41.", session: "s-1")))
        let replies = store.replies(to: "m-1", in: "c-general")
        #expect(replies.count == 1 && replies.first?.body == "Deploy 41." && replies.first?.status == .posted)
    }

    @Test("a message in a channel that is not on screen marks it unread until it is opened")
    internal func unread() async {
        let store = await makeStore(FakeForumGateway())
        // History that predates this device is not news.
        #expect(!store.hasUnread)

        store.apply(.message(message("m-7", seq: 7, channel: "c-dev")))
        #expect(store.channels.first { $0.id == "c-dev" }.map(store.isUnread) == true)
        #expect(store.hasUnread)
        // Not fetched yet, so nothing to append to.
        #expect(store.messagesByChannel["c-dev"] == nil)

        store.visibleChannelID = "c-dev"
        #expect(!store.hasUnread)
        store.apply(.message(message("m-8", seq: 8, channel: "c-dev")))
        #expect(!store.hasUnread, "a message arriving in the channel on screen is read on arrival")
    }

    @Test("a created account joins the list, and a refusal says why")
    internal func createsAccounts() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        let ada = await store.createAccount(ForumNewAccount(username: "ada", name: "Ada", password: "long enough"))
        #expect(ada?.username == "ada" && ada?.role == .member)
        #expect(store.members.map(\.name) == ["Grace", "Ada"])

        if let id = ada?.id { await store.revoke(id) }
        #expect(store.members.map(\.name) == ["Grace"])

        gateway.failure = Refused()
        #expect(await store.createAccount(ForumNewAccount(username: "eve", name: "Eve", password: "long enough")) == nil)
        #expect(store.failure?.contains("create the account") == true)
    }

    @Test("the key's holder is asked to make an admin account until one exists")
    internal func needsAdminAccount() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        #expect(store.needsAdminAccount)
        _ = await store.createAccount(ForumNewAccount(username: "ada", name: "Ada", password: "long enough"))
        #expect(store.needsAdminAccount, "a member account is not the owner's own")
        _ = await store.createAccount(
            ForumNewAccount(username: "grace", name: "Grace H", password: "long enough", role: .admin))
        #expect(!store.needsAdminAccount)

        let member = FakeForumGateway()
        member.identity = ForumIdentity(me: ForumPerson(id: "u-1", name: "Ada", role: .member), agentMention: "@portal")
        #expect(!(await makeStore(member)).needsAdminAccount)
    }

    @Test("passwords change and reset through the gateway, and signing out tells it")
    internal func passwords() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        #expect(await store.changePassword(current: "old one here", new: "new one here", token: "t"))
        #expect(await store.resetPassword(memberID: "u-1", password: "new one here"))
        #expect(gateway.passwordChanges == ["own", "u-1"])
        await store.signOut(token: "this-device")
        #expect(gateway.signedOutTokens == ["this-device"])

        gateway.failure = Refused()
        #expect(!(await store.changePassword(current: "old one here", new: "new one here", token: "t")))
        #expect(store.failure?.contains("change the password") == true)
        #expect(!(await store.resetPassword(memberID: "u-1", password: "new one here")))
        #expect(store.failure?.contains("reset the password") == true)
        // Signing out is best effort: the device forgets its token either way.
        await store.signOut(token: "this-device")
        #expect(gateway.signedOutTokens == ["this-device"])
    }

    @Test("saving a channel's context shows it, and a refusal keeps the old one")
    internal func updatesContext() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        store.apply(.message(message("m-7", seq: 7, channel: "c-dev")))

        #expect(await store.updateContext("c-dev", context: "Staging first."))
        let dev = store.channels.first { $0.id == "c-dev" }
        #expect(dev?.context == "Staging first.")
        #expect(store.channels.map(\.name) == ["dev", "general"])

        gateway.failure = Refused()
        #expect(!(await store.updateContext("c-dev", context: "Changed.")))
        #expect(store.channels.first { $0.id == "c-dev" }?.context == "Staging first.")
        #expect(store.failure?.contains("context") == true)
    }

    @Test("setting up an agent and binding a channel to it")
    internal func agentScope() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        #expect(store.channels.allSatisfy { $0.agentProfile == "forum" })
        #expect(await store.agentStatus(profile: "ops")?.isReady == false)

        let folders = ForumSharedFolder.parse("/srv/infra rw\n\n  /srv/docs  \n")
        #expect(folders == [
            ForumSharedFolder(path: "/srv/infra", writable: true), ForumSharedFolder(path: "/srv/docs", writable: false),
        ])
        let setup = await store.setUpAgent(profile: "ops", folders: folders)
        #expect(setup?.created == true && setup?.status.isReady == true && setup?.keys == ["MODEL_KEY"])
        #expect(gateway.setUps.last?.folders == folders)

        #expect(await store.bindAgent("c-dev", profile: "ops"))
        let dev = store.channels.first { $0.id == "c-dev" }
        #expect(dev?.agentProfile == "ops" && dev?.context.isEmpty == true, "binding leaves the brief alone")

        gateway.failure = Refused()
        #expect(!(await store.bindAgent("c-dev", profile: "forum")))
        #expect(store.channels.first { $0.id == "c-dev" }?.agentProfile == "ops")
    }

    @Test("an agent's status and setup result parse, with a missing problem meaning ready")
    internal func parsesAgent() {
        #expect(ForumAgentStatus.from(["profile": AnyCodable("forum"), "ready": AnyCodable(true)]).isReady)
        let blocked = ForumAgentStatus.from(["profile": AnyCodable("forum"), "problem": AnyCodable("not sandboxed")])
        #expect(!blocked.isReady && blocked.problem == "not sandboxed")
        let setup = ForumAgentSetup.from([
            "profile": AnyCodable("forum"), "created": AnyCodable(true),
            "folders": .array([AnyCodable("/srv/docs:/workspace/docs:ro")]),
            "keys": .array([AnyCodable("MODEL_KEY")]), "removed": .array([AnyCodable("mcp_servers")]),
            "docker_available": AnyCodable(false),
        ])
        #expect(setup.created && setup.status.isReady && !setup.dockerAvailable)
        #expect(setup.folders == ["/srv/docs:/workspace/docs:ro"] && setup.removed == ["mcp_servers"])
    }

    @Test("renaming myself changes who I am signed in as and my row in the list")
    internal func renames() async {
        let store = await makeStore(FakeForumGateway())
        #expect(await store.renameMe("Grace H."))
        #expect(store.me?.name == "Grace H." && store.me?.role == .owner)
        #expect(store.members.map(\.name) == ["Grace H."])
        #expect(store.identity?.agentMention == "@portal")
    }

    @Test("every action that the gateway refuses says why and leaves what is shown alone")
    internal func refusals() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)
        await store.open("c-general")
        let ada = await store.createAccount(ForumNewAccount(username: "ada", name: "Ada", password: "long enough"))
        gateway.failure = Refused()

        func failed(_ word: String, _ comment: Comment) {
            #expect(store.failure?.contains(word) == true, comment)
            store.failure = nil
        }
        await store.load()
        failed("load the forum", "loading")
        await store.open("c-dev")
        failed("load messages", "opening a channel")
        #expect(store.messagesByChannel["c-dev"] == nil)
        #expect(await store.createChannel(name: "alerts", topic: "") == nil)
        failed("create the channel", "creating a channel")
        await store.archiveChannel("c-dev")
        failed("archive the channel", "archiving")
        if let id = ada?.id { await store.revoke(id) }
        failed("revoke access", "revoking")
        #expect(!(await store.renameMe("Someone else")))
        failed("change your name", "renaming")
        #expect(await store.agentStatus(profile: "forum") == nil)
        failed("check the agent", "agent status")
        #expect(await store.setUpAgent(profile: "forum", folders: []) == nil)
        failed("set up the agent", "agent setup")

        #expect(store.channels.map(\.name) == ["dev", "general"])
        #expect(store.members.map(\.name) == ["Grace", "Ada"])
        #expect(store.me?.name == "Grace")
    }

    @Test("a failure while paging back keeps the page that is shown")
    internal func olderPageFails() async {
        let gateway = FakeForumGateway()
        gateway.pageSize = 2
        gateway.pages["c-general"] = (1...5).map { message("m-\($0)", seq: $0) }
        let store = await makeStore(gateway)
        await store.open("c-general")
        gateway.failure = Refused()
        await store.loadOlder("c-general")
        #expect(store.messagesByChannel["c-general"]?.map(\.seq) == [4, 5])
        #expect(store.failure?.contains("older messages") == true)
    }

    @Test("with no gateway nothing is sent and posting says so")
    internal func noGateway() async {
        let store = ForumStore(defaults: UserDefaults(suiteName: "forum-tests-\(UUID().uuidString)") ?? .standard)
        await store.load()
        await store.open("c-general")
        await store.loadOlder("c-general")
        await store.archiveChannel("c-general")
        await store.revoke("u-1")
        #expect(!(await store.post(channelID: "c-general", body: "hello", threadID: nil)))
        #expect(store.failure == "Not connected to a gateway.")
        #expect(await store.createChannel(name: "x", topic: "") == nil)
        #expect(await store.createAccount(ForumNewAccount(username: "ada", name: "Ada", password: "long enough")) == nil)
        #expect(!(await store.changePassword(current: "a", new: "b", token: "t")))
        #expect(!(await store.resetPassword(memberID: "u-1", password: "b")))
        await store.signOut(token: "t")
        #expect(!(await store.updateContext("c-general", context: "x")))
        #expect(!(await store.renameMe("x")))
        #expect(await store.agentStatus(profile: "forum") == nil)
        #expect(await store.setUpAgent(profile: "forum", folders: []) == nil)
        #expect(!(await store.bindAgent("c-general", profile: "forum")))
        #expect(store.identity == nil && store.channels.isEmpty && !store.isForumOnly)
        store.markRead("c-general")
        #expect(store.lastSeenByChannel.isEmpty)
    }

    @Test("a pushed channel or member change refetches the list")
    internal func pushedListChanges() async {
        let gateway = FakeForumGateway()
        let store = await makeStore(gateway)

        gateway.channels.append(channel("c-ops", "ops"))
        store.apply(.channels)
        gateway.members.append(ForumPerson(id: "u-9", name: "Bo", role: .admin))
        store.apply(.members)
        for _ in 0..<200 where store.channels.count < 3 || store.members.count < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(store.channels.map(\.name) == ["dev", "general", "ops"])
        #expect(store.members.map(\.name) == ["Grace", "Bo"])

        gateway.failure = Refused()
        store.apply(.channels)
        for _ in 0..<200 where store.failure == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(store.failure?.contains("refresh channels") == true || store.failure?.contains("load the forum") == true)
    }

    @Test("an unknown forum event is no change, and a join request is known by its gateway and token")
    internal func smallShapes() {
        #expect(ForumChange.from(type: "forum.something.else", payload: [:]) == nil)
        let one = ForumJoinRequest(gateway: "wss://a.example/v1/ws", token: "t1", name: "")
        let two = ForumJoinRequest(gateway: "wss://a.example/v1/ws", token: "t2", name: "")
        #expect(one.id != two.id)
        #expect(one.gatewayName == "Forum · a.example")
        #expect(ForumJoinRequest(gateway: "not a url", token: "t", name: "").host == "not a url")
    }

    @Test("reading a thread's session returns its rows, or says why it could not")
    internal func readsThreadSession() async {
        let gateway = FakeForumGateway()
        gateway.transcript = [ForumSessionRow(id: 0, kind: .said(byAgent: true, text: "Deploy 41."))]
        let store = await makeStore(gateway)
        #expect(await store.threadSession(messageID: "m-9") == gateway.transcript)

        gateway.failure = Refused()
        #expect(await store.threadSession(messageID: "m-9") == nil)
        #expect(store.failure?.contains("agent's session") == true)

        let unconnected = ForumStore(defaults: UserDefaults(suiteName: "forum-tests-\(UUID().uuidString)") ?? .standard)
        #expect(await unconnected.threadSession(messageID: "m-9") == nil)
    }

    @Test("creating and archiving a channel updates the list")
    internal func channels() async {
        let store = await makeStore(FakeForumGateway())
        let created = await store.createChannel(name: "alerts", topic: "pages")
        #expect(created?.name == "alerts")
        #expect(store.channels.map(\.name) == ["alerts", "dev", "general"])
        await store.archiveChannel("c-dev")
        #expect(store.channels.map(\.name) == ["alerts", "general"])
    }
}

/// The forum's RPC wrappers without a socket: each must build its params and
/// fail fast through the client's not-connected path rather than hang.
@Suite("Forum gateway calls")
@MainActor
internal struct ForumGatewayCallTests {
    private func expectNotConnected(_ what: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("\(what) did not fail without a socket")
        } catch GatewayError.notConnected {
            // the one acceptable outcome
        } catch {
            Issue.record("\(what): expected notConnected, got \(error)")
        }
    }

    @Test("every forum call fails fast without a socket")
    internal func failFast() async {
        guard let url = URL(string: "ws://127.0.0.1:9/v1/ws") else { return }
        let client = GatewayClient(gatewayURL: url, apiKey: "")
        await expectNotConnected("whoami") { _ = try await client.forumWhoami() }
        await expectNotConnected("members") { _ = try await client.forumMembers() }
        await expectNotConnected("create account") {
            _ = try await client.forumCreateAccount(ForumNewAccount(username: "ada", name: "Ada", password: "long enough"))
        }
        await expectNotConnected("change password") {
            try await client.forumChangePassword(current: "old one here", new: "new one here", token: "t")
        }
        await expectNotConnected("reset password") { try await client.forumResetPassword(memberID: "u-1", password: "new one") }
        await expectNotConnected("logout") { try await client.forumLogout(token: "t") }
        await expectNotConnected("revoke") { try await client.forumRevoke(memberID: "u-1") }
        await expectNotConnected("rename") { _ = try await client.forumRename(name: "Ada") }
        await expectNotConnected("channels") { _ = try await client.forumChannels() }
        await expectNotConnected("create") { _ = try await client.forumCreateChannel(name: "ops", topic: "") }
        await expectNotConnected("update") {
            _ = try await client.forumUpdateChannel(id: "c-1", context: "brief", agentProfile: "forum")
        }
        await expectNotConnected("archive") { try await client.forumArchiveChannel(id: "c-1") }
        await expectNotConnected("messages") { _ = try await client.forumMessages(channelID: "c-1", beforeSeq: 9) }
        await expectNotConnected("post") { _ = try await client.forumPost(channelID: "c-1", body: "hi", threadID: "m-1") }
        await expectNotConnected("thread session") { _ = try await client.forumThreadSession(messageID: "m-1") }
        await expectNotConnected("agent status") { _ = try await client.forumAgentStatus(profile: "forum") }
        await expectNotConnected("agent setup") {
            _ = try await client.forumAgentSetup(
                profile: "forum", folders: [ForumSharedFolder(path: "/srv/docs", writable: false)])
        }
    }
}

@Suite("Forum sign-in")
internal struct ForumSignInTests {
    @Test("sign-in goes to the gateway's own host and port over the matching scheme")
    internal func loginURL() {
        #expect(ForumSignIn.loginURL(for: "wss://harness.example.com/v1/ws")?.absoluteString
            == "https://harness.example.com/v1/forum/login")
        #expect(ForumSignIn.loginURL(for: "ws://10.0.0.5:8642/v1/ws?x=1")?.absoluteString
            == "http://10.0.0.5:8642/v1/forum/login")
        #expect(ForumSignIn.loginURL(for: "") == nil)
        #expect(ForumSignIn.isUnencrypted("ws://10.0.0.5:8642/v1/ws"))
        #expect(!ForumSignIn.isUnencrypted("wss://harness.example.com/v1/ws"))
        #expect(!ForumSignIn.isUnencrypted(""))
    }

    private func outcome(_ status: Int, _ json: String) -> Result<ForumSignIn.Session, ForumSignIn.Failure> {
        ForumSignIn.outcome(status: status, body: Data(json.utf8))
    }

    @Test("an accepted sign-in yields the person and the token to connect with")
    internal func accepted() {
        let made = PortalDeepLink.forumTokenPrefix + "made-up"
        let body = #"{"member":{"id":"u-1","name":"Ada","role":"admin","username":"ada"},"token":""# + made + #""}"#
        guard case .success(let session) = outcome(200, body) else {
            Issue.record("a 200 with a member and a token is a sign-in")
            return
        }
        #expect(session.token == made)
        #expect(session.member == ForumPerson(id: "u-1", name: "Ada", role: .admin, username: "ada"))
        // A 200 that is not a sign-in is not trusted as one.
        #expect(outcome(200, #"{"ok":true}"#) == .failure(.unreachable("the gateway's answer was not a sign-in")))
    }

    @Test("each refusal is told apart")
    internal func refusals() {
        #expect(outcome(401, #"{"error":{"code":"sign_in_failed"}}"#) == .failure(.wrongCredentials))
        #expect(outcome(429, #"{"error":{"retry_after":42}}"#) == .failure(.tooManyAttempts(retryAfter: 42)))
        #expect(outcome(429, "") == .failure(.tooManyAttempts(retryAfter: 60)))
        #expect(outcome(404, "Not Found") == .failure(.noForum))
        #expect(outcome(502, "") == .failure(.unreachable("HTTP 502")))
        for failure in [ForumSignIn.Failure.badAddress, .wrongCredentials, .tooManyAttempts(retryAfter: 3), .noForum,
                        .unreachable("x")] {
            #expect(failure.errorDescription?.isEmpty == false)
        }
    }

    @Test("a signed-in gateway is named for where it is and who is signed in")
    internal func gatewayName() {
        let ada = ForumPerson(id: "u-1", name: "Ada", role: .member, username: "ada")
        #expect(ForumSignIn.gatewayName(for: "wss://harness.example.com/v1/ws", member: ada) == "harness.example.com (Ada)")
        #expect(ForumSignIn.gatewayName(for: "10.0.0.5:8642", member: ada) == "10.0.0.5 (Ada)")
    }

    @Test("signing in to an address that is not one fails before any request")
    internal func badAddress() async {
        #expect(await ForumSignIn.signIn(gateway: "", username: "ada", password: "x") == .failure(.badAddress))
    }

    @Test("a new account says what is missing before it is sent")
    internal func newAccountProblems() {
        var account = ForumNewAccount()
        #expect(account.problem?.contains("username") == true)
        account.username = "Ada Lovelace"
        #expect(account.problem?.contains("username") == true)
        account.username = " Ada "
        #expect(account.problem?.contains("name") == true)
        account.name = "Ada"
        #expect(account.problem?.contains("password") == true)
        account.password = "long enough"
        #expect(account.problem == nil && account.role == .member)
    }

    @Test("a person's username parses when they have one")
    internal func parsesUsername() {
        let ada = ForumPerson.from(["id": AnyCodable("u-1"), "name": AnyCodable("Ada"), "username": AnyCodable("ada")])
        #expect(ada?.username == "ada")
        #expect(ForumPerson.from(["id": AnyCodable("owner"), "role": AnyCodable("owner")])?.username == nil)
    }
}
