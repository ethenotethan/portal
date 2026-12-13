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
        case "unsupported", "failure", "conflict":
            let code = mode == "unsupported" ? -32601 : (mode == "conflict" ? 4090 : -32000)
            reply["error"] = ["code": code, "message": "fixture error"]
        case "missing": reply["result"] = "invalid envelope"
        case "empty": reply["result"] = [String: String]()
        case "malformed": reply["result"] = ["commitments": ["bad"]]
        default:
            switch method {
            case "commitments.list":
                let reminder: [String: Any] = ["commitment_id": "c1", "due": 100.25, "created_at": 101.5]
                let second: [String: Any] = ["commitment_id": "c1", "due": 200.25, "created_at": 201.5]
                let orphan: [String: Any] = ["commitment_id": "missing", "due": 110, "created_at": 111]
                let progress: [String: Any] = ["commitment_id": "c1", "source_session_id": "source-a",
                                               "update_id": "100.25", "text": "Timer tests passed", "created_at": 100]
                var wrongSource = progress
                wrongSource["source_session_id"] = "source-b"
                wrongSource["update_id"] = "wrong-source"
                var result: [String: Any] = ["commitments": [item]]
                if mode == "reminders" || mode == "mixed" {
                    result["reminders"] = [second, reminder, orphan, reminder]
                }
                if mode == "progress" || mode == "mixed" {
                    result["progress_updates"] = [wrongSource, progress, progress]
                }
                reply["result"] = result
            case "commitments.capture": reply["result"] = ["commitment": mode == "casual" ? NSNull() : item]
            case "commitments.update": reply["result"] = ["commitment": item]
            case "commitments.history": reply["result"] = ["history": [item]]
            case "commitments.push.get_mute", "commitments.push.set_mute":
                if mode == "invalid-mute" {
                    reply["result"] = ["muted": "false"]
                } else {
                    reply["result"] = ["muted": mode == "muted"]
                }
            case "commitments.follow.get", "commitments.follow.opt_in", "commitments.follow.revoke":
                let revision = method == "commitments.follow.get" ? 0 : (params?["expected_revision"]?.intValue ?? -1) + 1
                let source = mode == "wrong-source" ? "source-b" : "source-a"
                reply["result"] = ["follow": ["commitment_id": "c1", "source_session_id": source,
                                              "enabled": method == "commitments.follow.opt_in", "revision": revision]]
            default: throw GatewayError.invalidResponse("Unexpected commitment method: \(method)")
            }
        }
        return try JSONDecoder().decode(JSONRPCResponse.self, from: JSONSerialization.data(withJSONObject: reply))
    }
}

@Suite("Commitment Gateway adapter")
@MainActor
internal struct CommitmentGatewayTests {
    @Test("Mute uses the durable source and requires an exact Boolean receipt")
    internal func muteWireContract() async throws {
        let client = CommitmentRPCPeer()
        let item = try #require(try await client.commitmentList()?.first)
        let key = ["commitment_id": AnyCodable(item.id), "source_session_id": AnyCodable(item.sourceSessionID)]
        #expect(try await !client.commitmentPushMuted(item))
        #expect(client.parameters(for: "commitments.push.get_mute") == key)
        client.setMode("muted")
        #expect(try await client.setCommitmentPushMuted(item, muted: true))
        #expect(client.parameters(for: "commitments.push.set_mute") == key.merging(["muted": .bool(true)]) { _, rhs in rhs })
        await #expect(throws: GatewayError.self) { try await client.setCommitmentPushMuted(item, muted: false) }
        for mode in ["invalid-mute", "empty", "unsupported", "failure"] {
            client.setMode(mode)
            await #expect(throws: GatewayError.self) { try await client.commitmentPushMuted(item) }
        }
    }

    @Test("Mute capability requires both owner methods")
    internal func muteCapability() {
        var capabilities = GatewayCapabilities.fallback(reason: "legacy")
        #expect(!capabilities.supportsCommitmentPushMute)
        capabilities.capabilityNames = ["commitments.push.get_mute"]
        #expect(!capabilities.supportsCommitmentPushMute)
        capabilities.capabilityNames.insert("commitments.push.set_mute")
        #expect(capabilities.supportsCommitmentPushMute)
    }

    @Test("Follow uses the durable source and only a confirmed server revision")
    internal func followWireContract() async throws {
        let client = CommitmentRPCPeer()
        let item = try JSONDecoder().decode(PromptCommitment.self, from: Data(commitmentFixture.utf8))
        let key = ["commitment_id": AnyCodable("c1"), "source_session_id": AnyCodable("source-a")]
        let initial = try #require(try await client.commitmentFollow(item))
        #expect(!initial.enabled && initial.revision == 0)
        #expect(client.parameters(for: "commitments.follow.get") == key)
        let followed = try await client.setCommitmentFollow(item, enabled: true, from: initial)
        #expect(followed.enabled && followed.revision == 1)
        var mutation = key
        mutation["expected_revision"] = AnyCodable(0)
        #expect(client.parameters(for: "commitments.follow.opt_in") == mutation)
        let revoked = try await client.setCommitmentFollow(item, enabled: false, from: followed)
        #expect(!revoked.enabled && revoked.revision == 2)
        mutation["expected_revision"] = AnyCodable(1)
        #expect(client.parameters(for: "commitments.follow.revoke") == mutation)

        client.setMode("unsupported")
        #expect(try await client.commitmentFollow(item) == nil)
        client.setMode("wrong-source")
        await #expect(throws: GatewayError.self) { try await client.commitmentFollow(item) }
        client.setMode("conflict")
        await #expect(throws: GatewayError.self) { try await client.setCommitmentFollow(item, enabled: true, from: revoked) }
    }

    @Test("Durable reminders project once, only into the exact private source thread")
    internal func threadReminderProjection() async throws {
        let client = CommitmentRPCPeer()
        var threads = PrivateChatThreads()
        let firstRoot = threads.addRoot("Same text")
        let secondRoot = threads.addRoot("Same text")
        let a = try #require(firstRoot)
        let b = try #require(secondRoot)
        threads.bindRuntime("runtime-a", to: a.id)
        threads.bindRuntime("source-a", to: b.id) // A runtime ID is never a durable match.
        threads.resolveStableID("source-a", forRuntime: "runtime-a")

        #expect(try await client.commitmentThreadReplies(in: threads).isEmpty)
        client.setMode("unsupported")
        #expect(try await client.commitmentThreadReplies(in: threads).isEmpty)
        client.setMode("reminders")
        let first = try await client.commitmentThreadReplies(in: threads)
        #expect(first[b.id] == nil)
        let replies = try #require(first[a.id])
        #expect(replies.compactMap(\.id.due) == [100.25, 200.25])
        #expect(replies.map(\.createdAt) == [101.5, 201.5])
        #expect(replies.allSatisfy { $0.text.contains("Build timer") })
        #expect(try await client.commitmentThreadReplies(in: threads) == first)

        client.setMode("progress")
        let progress = try #require(try await client.commitmentThreadReplies(in: threads)[a.id])
        #expect(progress.map(\.text) == ["Timer tests passed"])
        client.setMode("mixed")
        let mixed = try await client.commitmentThreadReplies(in: threads)
        #expect(mixed[a.id] == progress + replies)
        #expect(mixed[b.id] == nil)
        #expect(try await client.commitmentThreadReplies(in: threads) == mixed)

        let duplicateRoot = threads.addRoot("Duplicate durable source")
        let ambiguous = try #require(duplicateRoot)
        threads.bindRuntime("runtime-c", to: ambiguous.id)
        threads.resolveStableID("source-a", forRuntime: "runtime-c")
        #expect(try await client.commitmentThreadReplies(in: threads).isEmpty)
    }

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
