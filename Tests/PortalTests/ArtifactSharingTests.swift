import Foundation
import Testing
@testable import Portal

// Which artifacts are shared with the people on a gateway: reading it from the
// gateway's list, changing it, and what the control shows when a change is refused.

@MainActor
private final class FakeSharingGateway: ArtifactSharingGateway {
    internal var shared: Set<String>? = ["q3"]
    internal var failure: Error?
    internal private(set) var changes: [(id: String, shared: Bool)] = []

    internal func artifactSharedIDs() async throws -> Set<String>? {
        if let failure { throw failure }
        return shared
    }

    internal func artifactShare(id: String, shared: Bool) async throws -> Bool {
        if let failure { throw failure }
        changes.append((id, shared))
        if shared { self.shared?.insert(id) } else { self.shared?.remove(id) }
        return shared
    }
}

private struct Refused: LocalizedError {
    internal var errorDescription: String? { "only the owner or an admin can change what is shared" }
}

@Suite("Artifact sharing")
@MainActor
internal struct ArtifactSharingTests {
    @Test("what is shared is read from the gateway, and everything else is private")
    internal func reads() async {
        let store = ArtifactSharingStore()
        #expect(!store.isShared("q3"), "private until the gateway says otherwise")
        store.setClient(FakeSharingGateway())
        await store.refresh()
        #expect(store.isShared("q3") && !store.isShared("taxes"))
    }

    @Test("sharing and unsharing follow what the gateway answers")
    internal func changes() async {
        let gateway = FakeSharingGateway()
        let store = ArtifactSharingStore()
        store.setClient(gateway)
        await store.refresh()

        #expect(await store.setShared("taxes", true))
        #expect(store.isShared("taxes"))
        #expect(await store.setShared("q3", false))
        #expect(!store.isShared("q3"))
        #expect(gateway.changes.map(\.id) == ["taxes", "q3"])

        store.forget("taxes")
        #expect(!store.isShared("taxes"))
    }

    @Test("a refused change says why and leaves the artifact as it was")
    internal func refused() async {
        let gateway = FakeSharingGateway()
        let store = ArtifactSharingStore()
        store.setClient(gateway)
        await store.refresh()
        gateway.failure = Refused()

        #expect(!(await store.setShared("taxes", true)))
        #expect(!store.isShared("taxes") && store.isShared("q3"))
        #expect(store.failure?.contains("only the owner or an admin") == true)
        // A failed refresh keeps what is shown rather than showing everything as private.
        await store.refresh()
        #expect(store.isShared("q3"))
    }

    @Test("a gateway that does not share artifacts, or no gateway, shares nothing")
    internal func unsupported() async {
        let gateway = FakeSharingGateway()
        gateway.shared = nil
        let store = ArtifactSharingStore()
        store.setClient(gateway)
        await store.refresh()
        #expect(store.sharedIDs.isEmpty)

        let unconnected = ArtifactSharingStore()
        await unconnected.refresh()
        #expect(!(await unconnected.setShared("q3", true)))
        #expect(unconnected.failure == "Not connected to a gateway.")
    }

    @Test("switching gateway forgets what the last one shared")
    internal func switching() async {
        let store = ArtifactSharingStore()
        store.setClient(FakeSharingGateway())
        await store.refresh()
        store.setClient(nil)
        #expect(store.sharedIDs.isEmpty)
    }

    @Test("shared ids are the rows marked shared; an old gateway marks none")
    internal func parsesList() {
        let rows: [AnyCodable] = [
            .dictionary(["id": AnyCodable("q3"), "shared": AnyCodable(true)]),
            .dictionary(["id": AnyCodable("taxes"), "shared": AnyCodable(false)]),
            .dictionary(["id": AnyCodable("old-gateway-row")]),
            .dictionary(["shared": AnyCodable(true)]),
            AnyCodable("not a row"),
        ]
        #expect(GatewayClient.sharedIDs(in: rows) == ["q3"])
        #expect(GatewayClient.sharedIDs(in: []).isEmpty)
    }

    @Test("the sharing calls fail fast without a socket")
    internal func failFast() async {
        guard let url = URL(string: "ws://127.0.0.1:9/v1/ws") else { return }
        let client = GatewayClient(gatewayURL: url, apiKey: "")
        for attempt in [
            { _ = try await client.artifactSharedIDs() },
            { _ = try await client.artifactShare(id: "q3", shared: true) },
        ] as [() async throws -> Void] {
            do {
                try await attempt()
                Issue.record("expected the call to fail without a socket")
            } catch GatewayError.notConnected {
                // the one acceptable outcome
            } catch {
                Issue.record("expected notConnected, got \(error)")
            }
        }
    }

    @Test("the capability gates the Share control")
    internal func capability() {
        func capabilities(_ names: Set<String>) -> GatewayCapabilities {
            GatewayCapabilities(
                gatewayVersion: nil, agentVersion: nil, capabilityNames: names,
                hasImageInput: false, hasACPImagePrompts: false,
                source: .gateway(method: "gateway.capabilities"))
        }
        #expect(capabilities(["artifact.share", "artifact.share_folder"]).supportsArtifactSharing)
        #expect(!capabilities(["artifact.set", "artifact.share_folder"]).supportsArtifactSharing)
    }
}
