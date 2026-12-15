import Foundation
import Testing
@testable import Portal

/// Opt in against the companion backend's `--portal-auth` loopback fixture.
@MainActor
internal struct PrivatePushLiveIntegrationTests {
    @Test
    internal func privatePushRegistrationOverOwnerWebSocket() async throws {
        let env = ProcessInfo.processInfo.environment
        let endpoint = try #require(env["COMMITMENT_E2E_URL"].flatMap(URL.init(string:)))
        try #require(endpoint.scheme == "ws" && endpoint.host == "127.0.0.1" && endpoint.path == "/v1/ws")
        let apiKey = try #require(env["COMMITMENT_E2E_API_KEY"])
        let client = GatewayClient(gatewayURL: endpoint, apiKey: apiKey)
        client.connect()
        defer { client.disconnect() }
        for _ in 0..<100 {
            if case .connected = client.connectionState { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .connected = client.connectionState else {
            Issue.record("Owner WebSocket did not connect")
            return
        }

        let installation = UUID()
        let token = String(repeating: "12", count: 32)
        let scope = PrivateThreadNotificationRoute.scopeToken(gatewayID: UUID(), address: endpoint.absoluteString)
        let connectionID = client.connectionInstanceID
        let result = try await PrivatePushRegistrationRPC.register(
            token: token, platform: "macos", bundleID: "com.test.portal", installationID: installation,
            scope: scope, isCurrent: { client.connectionInstanceID == connectionID }, nextGeneration: { 1 },
            call: { operation, params in
                try await client.privatePushRPC(operation, params: params)
            }
        )
        guard case .registered = result else {
            Issue.record("Scoped registration was not acknowledged")
            return
        }
        let revoked = try await PrivatePushRegistrationRPC.revoke(
            installationID: installation, scope: scope, generation: 2,
            isCurrent: { client.connectionInstanceID == connectionID },
            call: { operation, params in
                try await client.privatePushRPC(operation, params: params)
            }
        )
        #expect(revoked)
    }
}

/// Opt in against scripts/commitments_e2e_gateway.py in the companion backend.
/// No URLProtocol, canned RPC replies, or replacement gateway transport is used.
@Suite("Commitment live gateway integration")
@MainActor
internal struct CommitmentLiveIntegrationTests {
    @Test
    internal func durableContractAcrossBackendRestart() async throws {
        let env = ProcessInfo.processInfo.environment
        let phase = try #require(env["COMMITMENT_E2E_PHASE"])
        let url = try #require(URL(string: env["COMMITMENT_E2E_URL"] ?? "ws://127.0.0.1:18783/v1/ws"))
        let client = GatewayClient(gatewayURL: url, apiKey: env["COMMITMENT_E2E_API_KEY"] ?? "")
        client.onLog = { message, _ in print("COMMITMENT_CLIENT \(message)") }
        client.connect()
        defer { client.disconnect() }
        for _ in 0..<100 {
            if case .connected = client.connectionState { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .connected = client.connectionState else {
            Issue.record("Gateway did not connect within ten seconds")
            return
        }
        if phase == "prepare" {
            #expect(try await client.commitmentCapture(sessionID: "commitment-source-a", text: "hello") == nil)
            let item = try #require(try await client.commitmentCapture(sessionID: "commitment-source-a", text: "Build a verified synthetic timer"))
            #expect(item.sourceSessionID == "commitment-source-a")
            #expect(try await client.commitmentCapture(sessionID: "commitment-source-a", text: "continue")?.id == item.id)
            #expect(try await client.commitmentCapture(sessionID: "commitment-source-a", text: item.desiredResult)?.id == item.id)
            await #expect(throws: (any Error).self) {
                _ = try await client.commitmentUpdate(item, changes: ["status": AnyCodable("closed")])
            }
            await #expect(throws: (any Error).self) {
                _ = try await client.commitmentCapture(sessionID: "missing-source", text: "Build another timer")
            }
            let edited = try await client.commitmentUpdate(item, changes: [
                "status": AnyCodable("waiting"), "next_actor": AnyCodable("user"),
                "next_action": AnyCodable("Review the timer tests"),
                "revisit_at": AnyCodable(Date().addingTimeInterval(3).timeIntervalSince1970)
            ])
            #expect(edited.revision == 2)
            await #expect(throws: (any Error).self) {
                _ = try await client.commitmentUpdate(item, changes: ["status": AnyCodable("dropped")])
            }
            #expect(try await client.commitmentHistory(id: item.id).count == 2)
            print("COMMITMENT_E2E_PREPARED source=\(item.sourceSessionID) id=\(item.id) revision=\(edited.revision)")
        } else {
            let items = try #require(try await client.commitmentList())
            let due = try #require(items.first { $0.sourceSessionID == "commitment-source-a" })
            #expect(due.status == .needsYou)
            #expect(due.revision == 3)
            let first = try await client.call("commitments.list", params: [:])
            let second = try await client.call("commitments.list", params: [:])
            #expect(first.result?.dictionaryValue?["reminders"]?.arrayValue?.count == 1)
            #expect(second.result?.dictionaryValue?["reminders"]?.arrayValue?.count == 1)
            var threads = PrivateChatThreads()
            let firstRoot = threads.addRoot("Synthetic commitment source a")
            let secondRoot = threads.addRoot("Synthetic commitment source b")
            let a = try #require(firstRoot)
            let b = try #require(secondRoot)
            threads.bindRuntime("old-runtime-a", to: a.id)
            threads.bindRuntime("old-runtime-b", to: b.id)
            threads.resolveStableID("commitment-source-a", forRuntime: "old-runtime-a")
            threads.resolveStableID("commitment-source-b", forRuntime: "old-runtime-b")
            let restored = try JSONDecoder().decode(PrivateChatThreads.self, from: JSONEncoder().encode(threads))
            let projected = try await client.commitmentThreadSnapshot(in: restored)
            #expect(projected.replies[b.id] == nil && projected.commitments[b.id] == nil)
            #expect(projected.replies[a.id]?.map(\.id.commitmentID) == [due.id])
            #expect(projected.commitments[a.id] == [due])
            #expect(try await client.commitmentThreadSnapshot(in: restored) == projected)
            let resumed = try await client.resumeSession(key: due.sourceSessionID)
            var history = resumed.messages
            for _ in 0..<30 where history.isEmpty {
                try await Task.sleep(for: .milliseconds(100))
                history = try await client.sessionHistory(sessionID: resumed.sessionID)
            }
            #expect(history.contains { $0["text"]?.stringValue == "Synthetic commitment source a" })
            #expect(!history.contains { $0["text"]?.stringValue == "Synthetic commitment source b" })
            // Exercise the same production chat model used by the inbox's source
            // callback; this must work even without a sidebar selection entry.
            let chat = ChatViewModel()
            chat.setGatewayClient(client)
            let generation = chat.beginSwitchToSession(key: due.sourceSessionID)
            #expect(await chat.resumeSession(key: due.sourceSessionID, generation: generation))
            #expect(chat.currentSessionID == resumed.sessionID)
            #expect(chat.messages.contains { $0.content == "Synthetic commitment source a" })
            #expect(!chat.messages.contains { $0.content == "Synthetic commitment source b" })
            let snoozed = try await client.commitmentUpdate(due, changes: [
                "status": AnyCodable("waiting"), "revisit_at": AnyCodable(Date().addingTimeInterval(86400).timeIntervalSince1970)
            ])
            #expect(snoozed.status == .waiting)
            let closed = try await client.commitmentUpdate(snoozed, changes: [
                "status": AnyCodable("closed"), "completion_evidence": AnyCodable("Synthetic timer acceptance checked by this live integration test")
            ])
            #expect(closed.status == .closed && closed.revisitAt == nil)
            #expect(try await client.commitmentHistory(id: due.id).count == 5)
            let other = try #require(try await client.commitmentCapture(sessionID: "commitment-source-b", text: "Review another synthetic task"))
            let dropped = try await client.commitmentUpdate(other, changes: ["status": AnyCodable("dropped")])
            #expect(dropped.status == .dropped && dropped.revisitAt == nil)
            // Real first-send API: durable capture precedes agent initialization;
            // the fixture deliberately has no reachable model or outbound tools.
            let liveID = try await client.createSession(cols: 80)
            try await client.submitPrompt(sessionID: liveID, text: "Build a synthetic first-send deliverable")
            let final = try #require(try await client.commitmentList())
            let captured = try #require(final.first { $0.desiredResult == "Build a synthetic first-send deliverable" })
            #expect(captured.sourceSessionID != liveID)
            #expect(captured.status == .working)
            print("COMMITMENT_E2E_VERIFIED restart reminder-dedupe source-resume snooze evidence-close drop first-send")
        }
    }
}
