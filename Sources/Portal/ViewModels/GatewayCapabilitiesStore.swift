import Foundation
import os

private let log = PortalLogger(category: "GatewayCapabilities")

@MainActor
final class GatewayCapabilitiesStore: ObservableObject {
    @Published private(set) var capabilities: GatewayCapabilities = .conservativeDefaults
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefreshError: String?
    @Published internal private(set) var resolvedConnection: UUID?
    private var refreshingConnection: UUID?

    var hasImageInput: Bool { capabilities.hasImageInput }
    var hasACPImagePrompts: Bool { capabilities.hasACPImagePrompts }

    internal func reset(reason: String = "No harness connection") {
        resolvedConnection = nil
        refreshingConnection = nil
        capabilities = .fallback(reason: reason)
        lastRefreshError = nil
        isRefreshing = false
    }

    func refresh(using client: GatewayClient) async {
        let connection = client.connectionInstanceID
        guard refreshingConnection != connection else { return }
        refreshingConnection = connection
        isRefreshing = true
        let resolved = await client.capabilities()
        guard refreshingConnection == connection else { return }
        refreshingConnection = nil
        isRefreshing = false
        guard client.connectionInstanceID == connection else { return }
        capabilities = resolved
        resolvedConnection = connection

        // The negotiated capability set drives whether whole features are even
        // offered (artifact intents among them), and until now it went nowhere a
        // human could read — no view surfaces `capabilityNames`. When a feature
        // silently isn't there, this is the first thing worth checking.
        log.notice("gateway capabilities resolved: \(resolved.diagnosticSummary, privacy: .public)")

        if case .fallback(let reason) = resolved.source {
            lastRefreshError = reason
        } else {
            lastRefreshError = nil
        }
    }
}
