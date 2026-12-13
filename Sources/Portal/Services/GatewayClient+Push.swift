import Foundation

/// Never pass a device token to a gateway that hasn't advertised the scoped
/// contract on this connection. In particular, do not fall back to legacy push.
@MainActor
internal enum PrivatePushRegistrationRPC {
    static let capability = "push.private_commitments.v2"

    static func register(
        token: String, platform: String, bundleID: String, installationID: UUID, scope: String,
        isCurrent: () -> Bool, nextGeneration: () throws -> Int,
        call: (String, [String: AnyCodable]?) async throws -> JSONRPCResponse
    ) async throws -> Bool? {
        guard isCurrent() else { return nil }
        let capabilities = try await call("gateway.capabilities", nil)
        let names = GatewayCapabilities.from(result: capabilities.result, method: "gateway.capabilities")
        guard capabilities.error == nil, names.capabilityNames.contains(capability), isCurrent() else { return nil }

        let generation = try nextGeneration()
        let response = try await call("push.register", [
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
        return configured
    }
    internal static func revoke(
        installationID: UUID, scope: String, generation: Int, isCurrent: () -> Bool,
        call: (String, [String: AnyCodable]?) async throws -> JSONRPCResponse
    ) async throws -> Bool {
        guard isCurrent() else { return false }
        let capabilities = try await call("gateway.capabilities", nil)
        let names = GatewayCapabilities.from(result: capabilities.result, method: "gateway.capabilities")
        guard capabilities.error == nil, names.capabilityNames.contains(capability), isCurrent() else { return false }
        let response = try await call("push.unregister", [
            "installation_id": AnyCodable(installationID.uuidString.lowercased()),
            "gateway_scope": AnyCodable(scope),
            "registration_generation": AnyCodable(generation),
        ])
        let result = response.result?.dictionaryValue
        return isCurrent() && response.error == nil && result?["private_commitments"]?.boolValue == true
            && result?["removed"]?.boolValue != nil && result?["registration_generation"]?.intValue == generation
    }
}
