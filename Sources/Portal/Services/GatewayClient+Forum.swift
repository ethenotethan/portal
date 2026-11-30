import Foundation

// Client surface for the forum (`forum.*`): channels the people on one gateway
// share. Reads retry across a reconnect; writes use a plain `call`, because a
// blindly re-sent post would appear twice. The caller's identity is the
// socket's, so no call names an author.

extension GatewayClient: ForumGateway {
    internal func forumWhoami() async throws -> ForumIdentity? {
        let response = try await callWithRetry("forum.whoami", params: [:])
        if let error = response.error {
            if error.code == -32601 { return nil }
            throw GatewayError.rpcError(JSONRPCError(code: error.code, message: error.message))
        }
        let result = response.result?.dictionaryValue
        guard let me = ForumPerson.from(result?["me"]?.dictionaryValue) else { return nil }
        let mention = result?["agent"]?.dictionaryValue?["mention"]?.stringValue ?? "@portal"
        return ForumIdentity(me: me, agentMention: mention)
    }

    internal func forumMembers() async throws -> [ForumPerson] {
        let result = try forumResult(await callWithRetry("forum.member.list", params: [:]))
        return (result["members"]?.arrayValue ?? []).compactMap { ForumPerson.from($0.dictionaryValue) }
    }

    internal func forumCreateAccount(_ account: ForumNewAccount) async throws -> ForumPerson {
        let result = try forumResult(await call("forum.member.create", params: [
            "username": AnyCodable(account.username), "name": AnyCodable(account.name),
            "password": AnyCodable(account.password), "role": AnyCodable(account.role.rawValue),
        ]))
        guard let member = ForumPerson.from(result["member"]?.dictionaryValue) else {
            throw GatewayError.rpcError(JSONRPCError(code: -32603, message: "The gateway returned no account."))
        }
        return member
    }

    internal func forumChangePassword(current: String, new: String, token: String) async throws {
        _ = try forumResult(await call("forum.member.set_password", params: [
            "current_password": AnyCodable(current), "password": AnyCodable(new), "token": AnyCodable(token),
        ]))
    }

    internal func forumResetPassword(memberID: String, password: String) async throws {
        _ = try forumResult(await call("forum.member.set_password", params: [
            "member_id": AnyCodable(memberID), "password": AnyCodable(password),
        ]))
    }

    internal func forumLogout(token: String) async throws {
        _ = try forumResult(await call("forum.logout", params: ["token": AnyCodable(token)]))
    }

    internal func forumRevoke(memberID: String) async throws {
        _ = try forumResult(await call("forum.member.revoke", params: ["member_id": AnyCodable(memberID)]))
    }

    internal func forumChannels() async throws -> [ForumChannel] {
        let result = try forumResult(await callWithRetry("forum.channel.list", params: [:]))
        return (result["channels"]?.arrayValue ?? []).compactMap { ForumChannel.from($0.dictionaryValue) }
    }

    internal func forumCreateChannel(name: String, topic: String) async throws -> ForumChannel {
        let result = try forumResult(await call("forum.channel.create", params: [
            "name": AnyCodable(name), "topic": AnyCodable(topic),
        ]))
        guard let channel = ForumChannel.from(result["channel"]?.dictionaryValue) else {
            throw GatewayError.rpcError(JSONRPCError(code: -32603, message: "The gateway returned no channel."))
        }
        return channel
    }

    internal func forumAgentStatus(profile: String) async throws -> ForumAgentStatus {
        ForumAgentStatus.from(try forumResult(
            await callWithRetry("forum.agent.status", params: ["profile": AnyCodable(profile)])))
    }

    internal func forumAgentSetup(profile: String, folders: [ForumSharedFolder]) async throws -> ForumAgentSetup {
        let shared: [AnyCodable] = folders.map {
            .dictionary(["path": AnyCodable($0.path), "write": AnyCodable($0.writable)])
        }
        return ForumAgentSetup.from(try forumResult(await call("forum.agent.setup", params: [
            "profile": AnyCodable(profile), "folders": .array(shared),
        ])))
    }

    internal func forumUpdateChannel(id: String, context: String?, agentProfile: String?) async throws -> ForumChannel {
        var params: [String: AnyCodable] = ["channel_id": AnyCodable(id)]
        if let context { params["context"] = AnyCodable(context) }
        if let agentProfile { params["agent_profile"] = AnyCodable(agentProfile) }
        let result = try forumResult(await call("forum.channel.update", params: params))
        guard let channel = ForumChannel.from(result["channel"]?.dictionaryValue) else {
            throw GatewayError.rpcError(JSONRPCError(code: -32603, message: "The gateway returned no channel."))
        }
        return channel
    }

    internal func forumRename(name: String) async throws -> ForumPerson {
        let result = try forumResult(await call("forum.member.rename", params: ["name": AnyCodable(name)]))
        guard let member = ForumPerson.from(result["member"]?.dictionaryValue) else {
            throw GatewayError.rpcError(JSONRPCError(code: -32603, message: "The gateway returned no member."))
        }
        return member
    }

    internal func forumArchiveChannel(id: String) async throws {
        _ = try forumResult(await call("forum.channel.archive", params: ["channel_id": AnyCodable(id)]))
    }

    internal func forumMessages(channelID: String, beforeSeq: Int?) async throws -> ForumPage {
        var params: [String: AnyCodable] = ["channel_id": AnyCodable(channelID)]
        if let beforeSeq { params["before_seq"] = AnyCodable(beforeSeq) }
        let result = try forumResult(await callWithRetry("forum.message.list", params: params))
        return ForumPage(
            messages: (result["messages"]?.arrayValue ?? []).compactMap { ForumMessage.from($0.dictionaryValue) },
            hasMore: result["has_more"]?.boolValue ?? false
        )
    }

    internal func forumPost(channelID: String, body: String, threadID: String?) async throws -> [ForumMessage] {
        var params: [String: AnyCodable] = ["channel_id": AnyCodable(channelID), "body": AnyCodable(body)]
        if let threadID { params["thread_id"] = AnyCodable(threadID) }
        let result = try forumResult(await call("forum.message.post", params: params))
        return [result["message"], result["reply"]].compactMap { ForumMessage.from($0?.dictionaryValue) }
    }

    internal func forumThreadSession(messageID: String) async throws -> [ForumSessionRow] {
        let result = try forumResult(
            await callWithRetry("forum.thread.session", params: ["message_id": AnyCodable(messageID)]))
        return ForumSessionRow.rows(from: result["messages"]?.arrayValue ?? [])
    }

    private func forumResult(_ response: JSONRPCResponse) throws -> [String: AnyCodable] {
        if let error = response.error {
            throw GatewayError.rpcError(JSONRPCError(code: error.code, message: error.message))
        }
        return response.result?.dictionaryValue ?? [:]
    }
}
