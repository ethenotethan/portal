import Foundation
import Network
import Testing
@testable import Portal

private let commitmentFixture = """
{"commitment_id":"c1","source_session_id":"source-a","desired_result":"Build timer",
"completion_evidence":"","completion_criteria":"Timer runs","next_action":"Run tests",
"next_actor":"assistant","revisit_rule":"tomorrow","scope":"request only","status":"working",
"revisit_at":100,"revision":2,"created_at":1,"updated_at":1}
"""

/// A real loopback WebSocket peer: tests exercise GatewayClient serialization,
/// pending-response dispatch and the commitment adapter, without Python or opt-in CI.
private final class CommitmentSocketPeer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "portal.tests.commitments")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var requests: [[String: Any]] = []
    private var mode = "success"
    internal let port: UInt16

    internal init() throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        // Reserve an OS-selected loopback port so the endpoint is initialized
        // before installing the listener callbacks.
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw GatewayError.invalidResponse("socket failed") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        close(descriptor)
        guard bound == 0, named == 0, let selected = NWEndpoint.Port(rawValue: address.sin_port.bigEndian) else {
            throw GatewayError.invalidResponse("port allocation failed")
        }
        let listener = try NWListener(using: parameters, on: selected)
        self.listener = listener
        self.port = selected.rawValue
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.lock.lock()
            self.connections.append(connection)
            self.lock.unlock()
            connection.start(queue: self.queue)
            self.receive(connection)
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, listener.port != nil else {
            listener.cancel()
            throw GatewayError.invalidResponse("Loopback listener did not start")
        }
    }

    internal func setMode(_ mode: String) {
        lock.lock()
        self.mode = mode
        lock.unlock()
    }

    internal func recordedRequests() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    internal func stop() {
        listener.cancel()
        lock.lock()
        let current = connections
        lock.unlock()
        current.forEach { $0.cancel() }
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, let data, error == nil else { return }
            do {
                let request = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                self.lock.lock()
                self.requests.append(request)
                let mode = self.mode
                self.lock.unlock()
                let method = request["method"] as? String ?? ""
                let item = try JSONSerialization.jsonObject(with: Data(commitmentFixture.utf8))
                var reply: [String: Any] = ["jsonrpc": "2.0", "id": request["id"] ?? 0]
                if mode == "unsupported" || mode == "failure" {
                    reply["error"] = ["code": mode == "unsupported" ? -32601 : -32000, "message": "fixture error"]
                } else if mode == "missing" {
                    reply["result"] = "invalid envelope"
                } else if mode == "empty" {
                    reply["result"] = [String: String]()
                } else if mode == "malformed" {
                    reply["result"] = ["commitments": ["bad"]]
                } else {
                    switch method {
                    case "commitments.list": reply["result"] = ["commitments": [item]]
                    case "commitments.capture": reply["result"] = ["commitment": mode == "casual" ? NSNull() : item]
                    case "commitments.update": reply["result"] = ["commitment": item]
                    case "commitments.history": reply["result"] = ["history": [item]]
                    default: reply["result"] = [String: String]()
                    }
                }
                let payload = try JSONSerialization.data(withJSONObject: reply)
                let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
                let context = NWConnection.ContentContext(identifier: "reply", metadata: [metadata])
                connection.send(content: payload, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
                self.receive(connection)
            } catch { connection.cancel() }
        }
    }
}

@Suite("Commitment Gateway adapter")
@MainActor
internal struct CommitmentGatewayTests {
    @Test("Production client exercises success, fallback and malformed wire responses")
    internal func wireContract() async throws {
        let peer = try CommitmentSocketPeer()
        defer { peer.stop() }
        let url = try #require(URL(string: "ws://127.0.0.1:\(peer.port)/v1/ws"))
        let client = GatewayClient(gatewayURL: url, apiKey: "synthetic-test-key")
        client.onLog = { message, _ in print("commitment-test: \(message)") }
        defer { client.disconnect() }
        await client.forceReconnectAndWait(timeout: 5)
        for _ in 0..<200 {
            if case .connected = client.connectionState { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .connected = client.connectionState else {
            Issue.record("Loopback client did not connect")
            return
        }
        let items = try #require(try await client.commitmentList())
        let item = try #require(items.first)
        #expect(item.id == "c1")
        #expect(try await client.commitmentCapture(sessionID: "source-a", text: "Build timer") == item)
        #expect(try await client.commitmentUpdate(item, changes: ["next_action": AnyCodable("Check timer")]) == item)
        #expect(try await client.commitmentHistory(id: item.id) == [item])
        let requests = peer.recordedRequests()
        let capture = try #require(requests.first { $0["method"] as? String == "commitments.capture" }?["params"] as? [String: Any])
        #expect(capture["session_id"] as? String == "source-a")
        #expect(capture["text"] as? String == "Build timer")
        let update = try #require(requests.first { $0["method"] as? String == "commitments.update" }?["params"] as? [String: Any])
        #expect(update["commitment_id"] as? String == "c1")
        #expect(update["revision"] as? Int == 2)
        #expect((update["changes"] as? [String: String])?["next_action"] == "Check timer")
        peer.setMode("casual")
        #expect(try await client.commitmentCapture(sessionID: "source-a", text: "hello") == nil)
        peer.setMode("unsupported")
        #expect(try await client.commitmentList() == nil)
        #expect(try await client.commitmentCapture(sessionID: "source-a", text: "Build timer") == nil)
        #expect(try await client.commitmentHistory(id: "c1").isEmpty)
        await #expect(throws: GatewayError.self) { try await client.commitmentUpdate(item, changes: [:]) }
        peer.setMode("empty")
        await #expect(throws: GatewayError.self) { try await client.commitmentUpdate(item, changes: [:]) }
        peer.setMode("failure")
        await #expect(throws: GatewayError.self) { try await client.commitmentList() }
        peer.setMode("missing")
        await #expect(throws: GatewayError.self) { try await client.commitmentList() }
        peer.setMode("malformed")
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
