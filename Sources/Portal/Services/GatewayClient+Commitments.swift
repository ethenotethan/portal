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

extension CommitmentRPCGateway {
    internal func commitmentList() async throws -> [PromptCommitment]? {
        guard let result = try await commitmentRPC("commitments.list", params: [:]) else { return nil }
        return try JSONDecoder().decode([PromptCommitment].self, from: JSONEncoder().encode(result["commitments"]))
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

    private func commitmentRPC(_ method: String, params: [String: AnyCodable]) async throws -> [String: AnyCodable]? {
        let response = try await call(method, params: params, timeout: nil)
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
