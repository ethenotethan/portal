import Foundation
import os
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

private let log = PortalLogger(category: "PushRegistration")

/// Each new connection re-registers with the authenticated Portal owner gateway.
@MainActor
final class PushRegistrationService: ObservableObject {
    static let shared = PushRegistrationService()

    internal struct Target: Hashable {
        internal let gatewayID: UUID
        internal let connectionID: UUID
        internal let token: String
        internal let scope: String
    }

    @Published private(set) var deviceTokenHex: String?
    /// ACK reported credentials, not that an alert can be delivered.
    @Published private(set) var gatewayAPNsConfigured: Bool?

    private let installationID: UUID
    private let lifecycleOverride: URL?
    private var pending: Task<Void, Never>?
    private var generation: UUID?

    private struct Lifecycle: Codable {
        struct Attempt: Codable {
            let scope: String
            var removing: Bool
        }
        // This is a durable monotonic version, not the in-flight identity below.
        var registrationVersion = 0
        var attempts: [UUID: Attempt] = [:]

        private enum CodingKeys: String, CodingKey {
            case registrationVersion = "generation"
            case attempts
        }
    }

    private func lifecycleURL() throws -> URL {
        if let lifecycleOverride { return lifecycleOverride }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return support.appendingPathComponent("Portal/PrivatePush/\(installationID.uuidString).json")
    }

    private func readLifecycle() throws -> Lifecycle {
        do {
            return try JSONDecoder().decode(Lifecycle.self, from: Data(contentsOf: lifecycleURL()))
        } catch CocoaError.fileReadNoSuchFile {
            return Lifecycle()
        }
    }

    private func reserve(_ state: Lifecycle, gatewayID: UUID, scope: String, removing: Bool) throws -> Int {
        guard state.registrationVersion >= 0, state.registrationVersion < 9_007_199_254_740_991 else {
            throw CocoaError(.fileWriteUnknown)
        }
        var next = state
        next.registrationVersion += 1
        next.attempts[gatewayID] = .init(scope: scope, removing: removing)
        let url = try lifecycleURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Persist intent and generation together before any token or revoke is sent.
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        return next.registrationVersion
    }

    internal func confirmRemoval(gatewayID: UUID, scope: String, client: GatewayClient?,
                                 isCurrent: () -> Bool) async -> Bool {
        let connection = client?.connectionInstanceID
        return await confirmRemoval(gatewayID: gatewayID, scope: scope) { revocation in
            guard let client, isCurrent(), client.connectionInstanceID == connection else { return false }
            return try await PrivatePushRegistrationRPC.revoke(
                installationID: installationID, scope: scope, generation: revocation,
                isCurrent: { isCurrent() && client.connectionInstanceID == connection },
                call: { operation, params in
                    try await client.privatePushRPC(operation, params: params)
                }
            )
        }
    }

    internal func confirmRemoval(gatewayID: UUID, scope: String, revoke: (Int) async throws -> Bool) async -> Bool {
        do {
            let state = try readLifecycle()
            // A missing attempt means no v2 registration was sent for this ID.
            guard let attempt = state.attempts[gatewayID] else { return true }
            guard attempt.scope == scope else { return false }
            let revocation = try reserve(state, gatewayID: gatewayID, scope: scope, removing: true)
            gatewayAPNsConfigured = nil
            // A potentially in-flight registration has a lower generation. Do
            // not wait for its ambiguous response, and suppress registration
            // even on relaunch while the user retries removal.
            return try await revoke(revocation)
        } catch {
            return false
        }
    }

    internal func nextRegistration(for target: Target) throws -> Int {
        let state = try readLifecycle()
        if let attempt = state.attempts[target.gatewayID], attempt.removing || attempt.scope != target.scope {
            throw CocoaError(.fileWriteNoPermission)
        }
        return try reserve(state, gatewayID: target.gatewayID, scope: target.scope, removing: false)
    }

    internal init(installationID: UUID, lifecycleURL: URL) {
        self.installationID = installationID
        lifecycleOverride = lifecycleURL
    }

    private init() {
        lifecycleOverride = nil
        let key = "portal.privatePushInstallationID"
        if let saved = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) {
            installationID = saved
        } else {
            let created = UUID()
            UserDefaults.standard.set(created.uuidString, forKey: key)
            installationID = created
        }
    }

    static func requestDeviceToken() {
        #if os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #else
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func store(deviceToken: Data) {
        guard !deviceToken.isEmpty else { return }
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard hex != deviceTokenHex else { return }
        deviceTokenHex = hex
        log.info("APNs device token acquired")
    }

    func registrationFailed(_ error: Error) {
        log.info("APNs registration unavailable: \(error.localizedDescription)")
    }

    internal func sync(target: Target?, client: GatewayClient, isCurrent: @escaping @MainActor () -> Bool) async {
        guard !Task.isCancelled, isCurrent() else { return }
        let generation = UUID()
        self.generation = generation
        gatewayAPNsConfigured = nil
        guard let target, target.connectionID == client.connectionInstanceID,
              let bundleID = Bundle.main.bundleIdentifier else { return }
        #if os(macOS)
        let platform = "macos"
        #else
        let platform = "ios"
        #endif
        // Don't let replacement writes run in parallel with an earlier token.
        let predecessor = pending
        let work = Task { @MainActor in
            await predecessor?.value
            let valid = { self.generation == generation && isCurrent() }
            guard valid() else { return }
            do {
                let registration = try await PrivatePushRegistrationRPC.register(
                    token: target.token, platform: platform, bundleID: bundleID,
                    installationID: installationID, scope: target.scope, isCurrent: valid,
                    nextGeneration: { try self.nextRegistration(for: target) },
                    call: { operation, params in
                        try await client.privatePushRPC(operation, params: params)
                    }
                )
                if valid(), (try readLifecycle()).attempts[target.gatewayID]?.removing != true,
                   case .registered(let configured) = registration {
                    gatewayAPNsConfigured = configured
                }
            } catch {
                // Diagnostics must not echo RPC errors containing device data.
                log.info("Private push registration unavailable")
            }
        }
        pending = work
        await work.value
        if self.generation == generation { pending = nil }
    }
}
