import Foundation

internal protocol CommitmentGateway: AnyObject, Sendable {
    func commitmentList() async throws -> [PromptCommitment]?
    func commitmentCapture(sessionID: String, text: String) async throws -> PromptCommitment?
    func commitmentUpdate(_ item: PromptCommitment, changes: [String: AnyCodable]) async throws -> PromptCommitment
    func commitmentHistory(id: String) async throws -> [PromptCommitment]
}

/// The commitment adapter shares GatewayClient's RPC implementation. Keeping the
/// call boundary explicit lets the unit suite exercise real envelopes without
/// depending on an open socket; the restart qualification exercises transport.
internal protocol CommitmentRPCGateway: CommitmentGateway {
    func call(_ method: String, params: [String: AnyCodable]?, timeout: Double?) async throws -> JSONRPCResponse
}

extension GatewayClient: CommitmentRPCGateway {}

internal struct CommitmentFollowDecision: Decodable, Sendable {
    internal let commitmentID: String
    internal let sourceSessionID: String
    internal let enabled: Bool
    internal let revision: Int

    private enum CodingKeys: String, CodingKey {
        case commitmentID = "commitment_id"
        case sourceSessionID = "source_session_id"
        case enabled, revision
    }
}

extension CommitmentRPCGateway {
    internal func commitmentPushMuted(_ item: PromptCommitment) async throws -> Bool {
        try await pushMuteRPC("commitments.push.get_mute", item: item)
    }

    @discardableResult
    internal func setCommitmentPushMuted(_ item: PromptCommitment, muted: Bool) async throws -> Bool {
        let confirmed = try await pushMuteRPC("commitments.push.set_mute", item: item, changes: ["muted": .bool(muted)])
        guard confirmed == muted else { throw GatewayError.invalidResponse("Unconfirmed alert setting") }
        return confirmed
    }

    private func pushMuteRPC(_ method: String, item: PromptCommitment,
                             changes: [String: AnyCodable] = [:]) async throws -> Bool {
        var params = changes
        params["commitment_id"] = AnyCodable(item.id)
        params["source_session_id"] = AnyCodable(item.sourceSessionID)
        guard let confirmed = try await commitmentRPC(method, params: params, timeout: 10)?["muted"]?.boolValue else {
            throw GatewayError.invalidResponse("Missing alert setting")
        }
        return confirmed
    }

    internal func commitmentFollow(_ item: PromptCommitment) async throws -> CommitmentFollowDecision? {
        try await followRPC("commitments.follow.get", item: item)
    }

    internal func setCommitmentFollow(_ item: PromptCommitment, enabled: Bool,
                                      from decision: CommitmentFollowDecision) async throws -> CommitmentFollowDecision {
        guard decision.commitmentID == item.id, decision.sourceSessionID == item.sourceSessionID,
              let result = try await followRPC(enabled ? "commitments.follow.opt_in" : "commitments.follow.revoke",
                                               item: item, revision: decision.revision),
              result.enabled == enabled, result.revision > decision.revision else {
            throw GatewayError.invalidResponse("Unconfirmed follow decision")
        }
        return result
    }

    private func followRPC(_ method: String, item: PromptCommitment,
                           revision: Int? = nil) async throws -> CommitmentFollowDecision? {
        var params = ["commitment_id": AnyCodable(item.id), "source_session_id": AnyCodable(item.sourceSessionID)]
        if let revision { params["expected_revision"] = AnyCodable(revision) }
        guard let fields = try await commitmentRPC(method, params: params) else { return nil }
        let decision = try JSONDecoder().decode(CommitmentFollowDecision.self, from: JSONEncoder().encode(fields["follow"]))
        guard decision.commitmentID == item.id, decision.sourceSessionID == item.sourceSessionID,
              decision.revision >= 0, !decision.enabled || decision.revision > 0 else {
            throw GatewayError.invalidResponse("Mismatched follow decision")
        }
        return decision
    }

    internal func commitmentList() async throws -> [PromptCommitment]? {
        guard let result = try await commitmentRPC("commitments.list", params: [:]) else { return nil }
        return try JSONDecoder().decode([PromptCommitment].self, from: JSONEncoder().encode(result["commitments"]))
    }

    /// Pass only the thread index for this connection's gateway/profile. Treat
    /// the result as a replacement snapshot so reconnect cannot append duplicates.
    internal func commitmentThreadReplies(in threads: PrivateChatThreads) async throws -> [UUID: [CommitmentThreadReply]] {
        guard let result = try await commitmentRPC("commitments.list", params: [:]) else { return [:] }
        let reminders = result["reminders"]?.arrayValue ?? []
        let progress = result["progress_updates"]?.arrayValue ?? []
        guard !reminders.isEmpty || !progress.isEmpty else { return [:] }
        let items = try JSONDecoder().decode([PromptCommitment].self, from: JSONEncoder().encode(result["commitments"]))
        let itemsByID = Dictionary(grouping: items, by: \.id)
        var seen = Set<CommitmentThreadReply.ID>()
        var replies: [UUID: [CommitmentThreadReply]] = [:]
        for reminder in reminders {
            guard let fields = reminder.dictionaryValue,
                  let commitmentID = fields["commitment_id"]?.stringValue,
                  let due = fields["due"]?.doubleValue, due.isFinite,
                  let createdAt = fields["created_at"]?.doubleValue, createdAt.isFinite,
                  let matches = itemsByID[commitmentID], matches.count == 1, let item = matches.first,
                  let rootID = threads.rootID(forCommitmentSource: item.sourceSessionID) else { continue }
            let id = CommitmentThreadReply.ID.reminder(commitmentID: commitmentID, due: due)
            guard seen.insert(id).inserted else { continue }
            let reply = CommitmentThreadReply(id: id, createdAt: createdAt,
                                              text: "Commitment reminder: \(item.desiredResult)")
            replies[rootID, default: []].append(reply)
        }
        for occurrence in progress {
            guard let fields = occurrence.dictionaryValue,
                  let commitmentID = fields["commitment_id"]?.stringValue,
                  let source = fields["source_session_id"]?.stringValue,
                  let updateID = fields["update_id"]?.stringValue,
                  !updateID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let text = fields["text"]?.stringValue,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let createdAt = fields["created_at"]?.doubleValue, createdAt.isFinite,
                  let matches = itemsByID[commitmentID], matches.count == 1, matches.first?.sourceSessionID == source,
                  let rootID = threads.rootID(forCommitmentSource: source) else { continue }
            let id = CommitmentThreadReply.ID.progress(commitmentID: commitmentID, updateID: updateID)
            guard seen.insert(id).inserted else { continue }
            replies[rootID, default: []].append(CommitmentThreadReply(id: id, createdAt: createdAt, text: text))
        }
        return replies.mapValues { rows in
            rows.sorted {
                ($0.createdAt, $0.id.due ?? -.infinity, $0.id.commitmentID, $0.id.updateID ?? "")
                    < ($1.createdAt, $1.id.due ?? -.infinity, $1.id.commitmentID, $1.id.updateID ?? "")
            }
        }
    }

    internal func commitmentCapture(sessionID: String, text: String) async throws -> PromptCommitment? {
        guard let result = try await commitmentRPC("commitments.capture", params: [
            "session_id": AnyCodable(sessionID), "text": AnyCodable(text)
        ]), let value = result["commitment"], value.dictionaryValue != nil else { return nil }
        return try JSONDecoder().decode(PromptCommitment.self, from: JSONEncoder().encode(value))
    }

    internal func commitmentUpdate(_ item: PromptCommitment, changes: [String: AnyCodable]) async throws -> PromptCommitment {
        guard let result = try await commitmentRPC("commitments.update", params: [
            "commitment_id": AnyCodable(item.id), "revision": AnyCodable(item.revision), "changes": .dictionary(changes)
        ]), let value = result["commitment"] else {
            throw GatewayError.invalidResponse("Commitment editing requires a newer gateway")
        }
        return try JSONDecoder().decode(PromptCommitment.self, from: JSONEncoder().encode(value))
    }

    internal func commitmentHistory(id: String) async throws -> [PromptCommitment] {
        guard let result = try await commitmentRPC("commitments.history", params: ["commitment_id": AnyCodable(id)]) else { return [] }
        return try JSONDecoder().decode([PromptCommitment].self, from: JSONEncoder().encode(result["history"]))
    }

    private func commitmentRPC(_ method: String, params: [String: AnyCodable],
                               timeout: Double? = nil) async throws -> [String: AnyCodable]? {
        let response = try await call(method, params: params, timeout: timeout)
        if let error = response.error {
            if error.code == -32601 { return nil }
            throw GatewayError.rpcError(JSONRPCError(code: error.code, message: error.message))
        }
        guard let result = response.result?.dictionaryValue else {
            throw GatewayError.invalidResponse("Missing commitment response")
        }
        return result
    }
}
