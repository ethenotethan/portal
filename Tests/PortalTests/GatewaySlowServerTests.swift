import Foundation
import Network
import Testing
@testable import Portal

/// A slow gateway is not a dead one. Threads stopped opening in the field because
/// `session.resume` outlasted the hot-path timeout and `callWithRetry` answered
/// every timeout by replacing the transport — failing every other in-flight
/// request and re-sending them all to a server that was already behind. These
/// tests run against a gateway that answers pings but never answers a chosen
/// method, and assert the connection survives the timeout.
@Suite("Gateway slow but live server", .serialized)
@MainActor
internal struct GatewaySlowServerTests {

    @Test("a timeout on a socket that answers pings keeps the transport")
    internal func timeoutOnLiveSocketKeepsTransport() async throws {
        let server = try ScriptedGateway(silentMethods: ["slow.method"])
        defer { server.stop() }
        let client = try await connectedClient(to: server)
        defer { client.disconnect() }

        var timedOut = false
        do {
            _ = try await client.callWithRetry("slow.method", timeout: 0.3)
        } catch GatewayError.timedOut {
            timedOut = true
        }
        #expect(timedOut)
        #expect(server.connectionCount == 1)
        #expect(await client.probeLiveness(timeout: 2) == .answered)
    }

    @Test("a live socket passes the wake liveness check without a redial")
    internal func livenessCheckKeepsLiveSocket() async throws {
        let server = try ScriptedGateway(silentMethods: [])
        defer { server.stop() }
        let client = try await connectedClient(to: server)
        defer { client.disconnect() }

        await client.verifyLivenessOrReconnect(timeout: 2)
        #expect(server.connectionCount == 1)
    }

    @Test("session.resume round-trips on both resume entry points")
    internal func resumeRoundTrips() async throws {
        let server = try ScriptedGateway(silentMethods: [])
        defer { server.stop() }
        let client = try await connectedClient(to: server)
        defer { client.disconnect() }

        let plain = try await client.resumeSession(key: "20260101_000000_abcdef")
        #expect(plain.sessionID == ScriptedGateway.sessionID)
        let detailed = try await client.resumeSessionDetailed(key: "20260101_000000_abcdef")
        #expect(detailed.sessionID == ScriptedGateway.sessionID)
        #expect(server.connectionCount == 1)
    }

    private func connectedClient(to server: ScriptedGateway) async throws -> GatewayClient {
        let client = GatewayClient(gatewayURL: server.endpoint, apiKey: "")
        // Dial directly: `connect()` first probes `/health` over plain HTTP, which
        // this WebSocket-only listener never answers, costing each test the
        // probe's full timeout.
        await client.forceReconnectAndWait(timeout: 10)
        if case .connected = client.connectionState { return client }
        client.disconnect()
        throw ScriptedGateway.ServerError.clientNeverConnected
    }
}

/// A loopback WebSocket gateway that answers pings, replies to every JSON-RPC
/// request with a minimal `session.resume`-shaped result, and stays silent for
/// the methods named in `silentMethods`.
private final class ScriptedGateway: @unchecked Sendable {
    internal static let sessionID = "abc123"

    internal enum ServerError: Error {
        case noPort
        case clientNeverConnected
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "portal.tests.scripted-gateway")
    private let silentMethods: Set<String>
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var opened = 0

    /// WebSocket connections accepted since the server started.
    internal var connectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    internal var endpoint: URL {
        guard let port = listener.port, let url = URL(string: "ws://127.0.0.1:\(port.rawValue)/v1/ws") else {
            preconditionFailure("the listener is ready before endpoint is read")
        }
        return url
    }

    internal init(silentMethods: Set<String>) throws {
        self.silentMethods = silentMethods
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)

        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled:
                ready.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard listener.port != nil else {
            listener.cancel()
            throw ServerError.noPort
        }
    }

    internal func stop() {
        lock.lock()
        let open = connections
        connections = []
        lock.unlock()
        open.forEach { $0.cancel() }
        listener.cancel()
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        connections.append(connection)
        lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            guard case .ready = state, let self else { return }
            self.lock.lock()
            self.opened += 1
            self.lock.unlock()
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data, !data.isEmpty { self.reply(to: data, on: connection) }
            self.receive(on: connection)
        }
    }

    private func reply(to data: Data, on connection: NWConnection) {
        guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = request["id"],
              let method = request["method"] as? String,
              !silentMethods.contains(method) else { return }
        let response: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": ["session_id": Self.sessionID, "messages": [Any]()] as [String: Any],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: response) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "reply", metadata: [metadata])
        connection.send(content: body, contentContext: context, completion: .idempotent)
    }
}
