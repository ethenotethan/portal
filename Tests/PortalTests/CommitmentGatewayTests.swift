import Foundation
import Testing
@testable import Portal

private let commitmentFixture = """
{"commitment_id":"c1","source_session_id":"source-a","desired_result":"Build timer",
"completion_evidence":"","completion_criteria":"Timer runs","next_action":"Run tests",
"next_actor":"assistant","revisit_rule":"tomorrow","scope":"request only","status":"working",
"revisit_at":100,"revision":2,"created_at":1,"updated_at":1}
"""

/// Exercises the same adapter methods as GatewayClient but supplies decoded
/// wire envelopes synchronously. The opt-in restart test covers the socket.
private final class CommitmentRPCPeer: CommitmentRPCGateway, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [String: [String: AnyCodable]] = [:]
    private var mode = "success"

    internal func setMode(_ mode: String) {
        lock.withLock { self.mode = mode }
    }

    internal func parameters(for method: String) -> [String: AnyCodable]? {
        lock.withLock { requests[method] }
    }

    internal func call(_ method: String, params: [String: AnyCodable]?, timeout: Double?) async throws -> JSONRPCResponse {
        let mode = lock.withLock {
            requests[method] = params
            return self.mode
        }
        let item = try JSONSerialization.jsonObject(with: Data(commitmentFixture.utf8))
        var reply: [String: Any] = ["jsonrpc": "2.0", "id": 1]
        switch mode {
        case "unsupported", "failure":
            reply["error"] = ["code": mode == "unsupported" ? -32601 : -32000, "message": "fixture error"]
        case "missing": reply["result"] = "invalid envelope"
        case "empty": reply["result"] = [String: String]()
        case "malformed": reply["result"] = ["commitments": ["bad"]]
        default:
            switch method {
            case "commitments.list": reply["result"] = ["commitments": [item]]
            case "commitments.capture": reply["result"] = ["commitment": mode == "casual" ? NSNull() : item]
            case "commitments.update": reply["result"] = ["commitment": item]
            case "commitments.history": reply["result"] = ["history": [item]]
            default: throw GatewayError.invalidResponse("Unexpected commitment method: \(method)")
            }
        }
        return try JSONDecoder().decode(JSONRPCResponse.self, from: JSONSerialization.data(withJSONObject: reply))
    }
}

@Suite("Commitment Gateway adapter")
@MainActor
internal struct CommitmentGatewayTests {
    @Test("Production adapter exercises success, fallback and malformed wire responses")
    internal func wireContract() async throws {
        let client = CommitmentRPCPeer()
        let items = try #require(try await client.commitmentList())
        let item = try #require(items.first)
        #expect(item.id == "c1")
        #expect(try await client.commitmentCapture(sessionID: "source-a", text: "Build timer") == item)
        #expect(try await client.commitmentUpdate(item, changes: ["next_action": AnyCodable("Check timer")]) == item)
        #expect(try await client.commitmentHistory(id: item.id) == [item])
        let capture = try #require(client.parameters(for: "commitments.capture"))
        #expect(capture["session_id"]?.stringValue == "source-a")
        #expect(capture["text"]?.stringValue == "Build timer")
        let update = try #require(client.parameters(for: "commitments.update"))
        #expect(update["commitment_id"]?.stringValue == "c1")
        #expect(update["revision"]?.intValue == 2)
        #expect(update["changes"]?.dictionaryValue?["next_action"]?.stringValue == "Check timer")
        #expect(client.parameters(for: "commitments.history")?["commitment_id"]?.stringValue == "c1")
        client.setMode("casual")
        #expect(try await client.commitmentCapture(sessionID: "source-a", text: "hello") == nil)
        client.setMode("unsupported")
        #expect(try await client.commitmentList() == nil)
        #expect(try await client.commitmentCapture(sessionID: "source-a", text: "Build timer") == nil)
        #expect(try await client.commitmentHistory(id: "c1").isEmpty)
        await #expect(throws: GatewayError.self) { try await client.commitmentUpdate(item, changes: [:]) }
        client.setMode("empty")
        await #expect(throws: GatewayError.self) { try await client.commitmentUpdate(item, changes: [:]) }
        client.setMode("failure")
        await #expect(throws: GatewayError.self) { try await client.commitmentList() }
        client.setMode("missing")
        await #expect(throws: GatewayError.self) { try await client.commitmentList() }
        client.setMode("malformed")
        await #expect(throws: DecodingError.self) { try await client.commitmentList() }
    }
}

@MainActor
private final class CommitmentInboxPeer: CommitmentGateway {
    internal var items: [PromptCommitment]?
    internal var failList = false
    internal var failUpdate = false
    internal func commitmentList() async throws -> [PromptCommitment]? {
        if failList { throw GatewayError.invalidResponse("list failed") }
        return items
    }
    internal func commitmentCapture(sessionID: String, text: String) async throws -> PromptCommitment? { nil }
    internal func commitmentUpdate(_ item: PromptCommitment, changes: [String: AnyCodable]) async throws -> PromptCommitment {
        if failUpdate { throw GatewayError.invalidResponse("update failed") }
        return item
    }
    internal func commitmentHistory(id: String) async throws -> [PromptCommitment] { items ?? [] }
}

@Suite("Commitment inbox state")
@MainActor
internal struct CommitmentInboxTests {
    @Test("Refresh and updates preserve actionable failure and unsupported state")
    internal func stateTransitions() async throws {
        let item = try JSONDecoder().decode(PromptCommitment.self, from: Data(commitmentFixture.utf8))
        let model = CommitmentInboxModel()
        #expect(model.items.isEmpty)
        #expect(!model.busy)
        #expect(!model.unsupported)
        await model.connect(nil)
        #expect(!(await model.update(item, changes: [:])))
        let peer = CommitmentInboxPeer()
        await model.connect(peer)
        #expect(model.unsupported)
        peer.items = [item]
        await model.refresh()
        #expect(!model.unsupported)
        #expect(model.items == [item])
        #expect(await model.update(item, changes: [:]))
        #expect(!model.busy)
        peer.failUpdate = true
        #expect(!(await model.update(item, changes: [:])))
        #expect(model.error?.contains("update failed") == true)
        #expect(model.items == [item])
        peer.failList = true
        await model.refresh()
        #expect(model.error?.contains("list failed") == true)
        peer.failList = false
        await model.refresh()
        #expect(model.error == nil)
    }
}
