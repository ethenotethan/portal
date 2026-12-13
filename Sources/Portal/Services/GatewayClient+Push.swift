import Foundation

/// Never pass a device token to a gateway that hasn't advertised the scoped
/// contract on this connection. In particular, do not fall back to legacy push.
@MainActor
internal enum PrivatePushRegistrationRPC {
    internal enum Operation {
        case capabilities, register, unregister
    }

    internal enum Registration: Equatable {
        case notRegistered
        case registered(apnsConfigured: Bool)
    }

    private static let capability = "push.private_commitments.v2"

    internal static func register(
        token: String, platform: String, bundleID: String, installationID: UUID, scope: String,
        isCurrent: () -> Bool, nextGeneration: () throws -> Int,
        call: (Operation, [String: AnyCodable]?) async throws -> JSONRPCResponse
    ) async throws -> Registration {
        guard isCurrent() else { return .notRegistered }
        let capabilities = try await call(.capabilities, nil)
        let names = GatewayCapabilities.from(result: capabilities.result, method: "gateway.capabilities")
        guard capabilities.error == nil, names.capabilityNames.contains(capability), isCurrent() else { return .notRegistered }

        let generation = try nextGeneration()
        let response = try await call(.register, [
            "token": AnyCodable(token),
            "platform": AnyCodable(platform),
            "bundle_id": AnyCodable(bundleID),
            "installation_id": AnyCodable(installationID.uuidString.lowercased()),
            "gateway_scope": AnyCodable(scope),
            "registration_generation": AnyCodable(generation),
        ])
        if let error = response.error {
            throw GatewayError.rpcError(JSONRPCError(code: error.code, message: error.message))
        }
        let result = response.result?.dictionaryValue
        guard result?["registered"]?.boolValue == true,
              result?["private_commitments"]?.boolValue == true,
              result?["registration_generation"]?.intValue == generation,
              let configured = result?["apns_configured"]?.boolValue else {
            throw GatewayError.invalidResponse("Unconfirmed private push registration")
        }
        return .registered(apnsConfigured: configured)
    }
    internal static func revoke(
        installationID: UUID, scope: String, generation: Int, isCurrent: () -> Bool,
        call: (Operation, [String: AnyCodable]?) async throws -> JSONRPCResponse
    ) async throws -> Bool {
        guard isCurrent() else { return false }
        let capabilities = try await call(.capabilities, nil)
        let names = GatewayCapabilities.from(result: capabilities.result, method: "gateway.capabilities")
        guard capabilities.error == nil, names.capabilityNames.contains(capability), isCurrent() else { return false }
        let response = try await call(.unregister, [
            "installation_id": AnyCodable(installationID.uuidString.lowercased()),
            "gateway_scope": AnyCodable(scope),
            "registration_generation": AnyCodable(generation),
        ])
        let result = response.result?.dictionaryValue
        return isCurrent() && response.error == nil && result?["private_commitments"]?.boolValue == true
            && result?["removed"]?.boolValue != nil && result?["registration_generation"]?.intValue == generation
    }
}

// The transport owns the concrete RPC methods; the scoped registration flow
// controls when each operation may run and is independently testable.
extension GatewayClient {
    internal func privatePushRPC(_ operation: PrivatePushRegistrationRPC.Operation,
                                 params: [String: AnyCodable]?) async throws -> JSONRPCResponse {
        switch operation {
        case .capabilities:
            return try await call("gateway.capabilities", timeout: Self.hotPathTimeout)
        case .register:
            return try await call("push.register", params: params, timeout: Self.hotPathTimeout)
        case .unregister:
            return try await call("push.unregister", params: params, timeout: Self.hotPathTimeout)
        }
    }
}
