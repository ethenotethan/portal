import Foundation

/// Normalized capability data reported by the connected gateway.
struct GatewayCapabilities: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case gateway(method: String)
        case fallback(reason: String)

        var label: String {
            switch self {
            case .gateway(let method): method
            case .fallback: "conservative defaults"
            }
        }
    }

    var gatewayVersion: String?
    var agentVersion: String?
    var capabilityNames: Set<String>

    internal var supportsCommitmentFollow: Bool {
        ["commitments.follow.get", "commitments.follow.opt_in", "commitments.follow.revoke"]
            .allSatisfy(capabilityNames.contains)
    }

    internal var supportsCommitmentPushMute: Bool {
        ["commitments.push.get_mute", "commitments.push.set_mute"].allSatisfy(capabilityNames.contains)
    }

    internal var supportsCommitmentAssociation: Bool { capabilityNames.contains("commitments.associate") }
    internal var supportsCommitmentReconciliation: Bool { capabilityNames.contains("commitments.reconcile") }
    var hasImageInput: Bool
    var hasACPImagePrompts: Bool
    var source: Source

    var versionDisplay: String {
        gatewayVersion ?? agentVersion ?? "Unknown"
    }

    var statusDisplay: String {
        switch source {
        case .gateway:
            return "Detected"
        case .fallback:
            return "Not reported"
        }
    }

    var supportsImagePrompts: Bool {
        hasImageInput || hasACPImagePrompts
    }

    /// Whether the gateway supports artifact.action.invoke / confirm.
    /// Old gateways return method-not-found; this flag lets the UI hide
    /// intent controls rather than showing a button that always errors.
    internal var supportsArtifactActions: Bool {
        capabilityNames.contains(where: {
            $0.contains("artifact.action") || $0.contains("artifact_action")
        })
    }

    /// Whether the gateway stores comments pinned to artifacts
    /// (artifact.comment.*). Gates the comment controls on an HTML artifact,
    /// so an old gateway shows none rather than a pin that cannot be saved.
    internal var supportsArtifactComments: Bool {
        capabilityNames.contains(where: {
            $0.contains("artifact.comment") || $0.contains("artifact_comment")
        })
    }

    /// Whether the gateway lets its owner share artifacts with the people
    /// invited to it (artifact.share). Gates the Share control.
    internal var supportsArtifactSharing: Bool {
        capabilityNames.contains("artifact.share")
    }

    /// Whether the gateway has a forum (forum.*): channels the people on it
    /// share. Gates the Forum surface.
    internal var supportsForum: Bool {
        capabilityNames.contains(where: { $0 == "forum" || $0.hasPrefix("forum.") })
    }

    /// One-line rendering of the negotiated set for diagnostics.
    ///
    /// The capability list gates whole features (artifact intents among them)
    /// and is displayed by no view, so when a feature silently isn't there this
    /// is the only way to see why. Kept here, as a pure function of the value,
    /// rather than interpolated at the log site — the summary is the part worth
    /// asserting, and a log statement isn't reachable from `swift test`.
    internal var diagnosticSummary: String {
        let names = capabilityNames.sorted().joined(separator: ", ")
        let actions = supportsArtifactActions ? "supported" : "ABSENT"
        let detail = names.isEmpty ? "none listed" : names
        return "\(capabilityNames.count) advertised, artifact actions \(actions): \(detail)"
    }

    /// Whether the gateway supports artifact.query.invoke / subscribe — the
    /// read side of intents. Gates the page-side query bridge, so a dashboard
    /// on an old gateway reports `unsupported` instead of waiting on nothing.
    internal var supportsArtifactQueries: Bool {
        capabilityNames.contains(where: {
            $0.contains("artifact.query") || $0.contains("artifact_query")
        })
    }

    /// Whether the gateway can file artifacts into folders
    /// (artifact.categorize). Gates the "Move to Folder" menu, so an older
    /// gateway shows no control that would only fail.
    internal var supportsArtifactCategories: Bool {
        capabilityNames.contains(where: {
            $0.contains("artifact.categorize") || $0.contains("artifact_categorize")
        })
    }

    /// Whether the gateway supports artifact.action.log (ledger query).
    /// Present in gateways shipping §2 of the intents V2 spec; older
    /// gateways return method-not-found so the call is skipped entirely.
    internal var supportsActionLog: Bool {
        capabilityNames.contains(where: {
            $0.contains("artifact.action.log") || $0.contains("artifact_action_log")
        })
    }

    /// Whether the gateway persists the learning surface (learning.* RPCs:
    /// courses, decks, progress, SRS reviews). `LearningStore` also probes
    /// at runtime (nil list = unsupported), so this flag is for UI gating
    /// like a "synced" badge, not correctness.
    internal var supportsLearning: Bool {
        capabilityNames.contains(where: { $0.contains("learning.") })
    }

    /// Whether the gateway owns per-wiki proper-noun policy. Older gateways
    /// neither advertise nor implement these RPCs, so the editor stays hidden.
    internal var supportsWikiGlossary: Bool {
        let names = Set(capabilityNames)
        return names.contains("wiki.glossary") && names.contains("wiki.glossary.update")
    }

    /// Whether to offer the "Restart gateway" control.
    ///
    /// Inverted relative to `supportsArtifactActions`: a gateway that reports
    /// nothing at all still gets the button. The other capability gates hide a
    /// feature when unsure because a hidden feature costs the user nothing,
    /// whereas restart is the recovery control — hiding it is how you get back
    /// to needing shell access on the host, which is the whole thing it exists
    /// to avoid. So an unknown gateway is allowed to be asked, and answers for
    /// itself: `gateway.restart` returns method-not-found on gateways that
    /// predate it, and that reply is surfaced honestly rather than as a failure.
    ///
    /// A gateway that DID report capabilities and didn't list restart is taken
    /// at its word.
    internal var supportsGatewayRestart: Bool {
        guard !capabilityNames.isEmpty else { return true }
        return capabilityNames.contains { $0.contains("gateway.restart") || $0.contains("gateway_restart") }
    }

    static let conservativeDefaults = GatewayCapabilities(
        gatewayVersion: nil,
        agentVersion: nil,
        capabilityNames: [],
        hasImageInput: false,
        hasACPImagePrompts: false,
        source: .fallback(reason: "Gateway did not report capabilities")
    )

    static func fallback(reason: String) -> GatewayCapabilities {
        var capabilities = conservativeDefaults
        capabilities.source = .fallback(reason: reason)
        return capabilities
    }

    static func from(result: AnyCodable?, method: String) -> GatewayCapabilities {
        guard let result else {
            var capabilities = conservativeDefaults
            capabilities.source = .gateway(method: method)
            return capabilities
        }
        return from(value: result, method: method)
    }

    static func from(value: AnyCodable, method: String) -> GatewayCapabilities {
        if value.dictionaryValue == nil,
           let version = value.stringValue ?? value.intValue.map({ String($0) }) ?? value.doubleValue.map({ String($0) }) {
            return GatewayCapabilities(
                gatewayVersion: method.contains("gateway") ? version : nil,
                agentVersion: method.contains("hermes") || method.contains("agent") ? version : nil,
                capabilityNames: [],
                hasImageInput: false,
                hasACPImagePrompts: false,
                source: .gateway(method: method)
            )
        }

        let root = value.dictionaryValue ?? [:]
        let nested = firstDictionary(in: root, keys: ["capabilities", "features", "data", "result", "gateway", "hermes"])
        let capabilityContainer = nested ?? root

        let names = normalizedCapabilityNames(from: value)
            .union(normalizedCapabilityNames(from: .dictionary(capabilityContainer)))

        let gatewayVersion = firstString(in: root, keys: [
            "gateway_version", "gatewayVersion", "version", "server_version", "serverVersion"
        ]) ?? firstString(in: capabilityContainer, keys: [
            "gateway_version", "gatewayVersion", "version", "server_version", "serverVersion"
        ])

        let agentVersion = firstString(in: root, keys: [
            "hermes_version", "hermesVersion", "agent_version", "agentVersion", "version"
        ]) ?? firstString(in: capabilityContainer, keys: [
            "hermes_version", "hermesVersion", "agent_version", "agentVersion", "version"
        ])

        return GatewayCapabilities(
            gatewayVersion: gatewayVersion,
            agentVersion: agentVersion,
            capabilityNames: names,
            hasImageInput: boolCapability(
                names: names,
                root: root,
                container: capabilityContainer,
                boolKeys: ["has_image_input", "hasImageInput", "image_input", "imageInput", "vision", "supports_images", "supportsImages"],
                nameFragments: ["image.input", "image_input", "image-input", "vision", "multimodal", "images"]
            ),
            hasACPImagePrompts: boolCapability(
                names: names,
                root: root,
                container: capabilityContainer,
                boolKeys: ["has_acp_image_prompts", "hasACPImagePrompts", "acp_image_prompts", "acpImagePrompts", "image_prompts", "imagePrompts"],
                nameFragments: ["acp.image", "acp_image", "acp-image", "image.prompt", "image_prompt", "image-prompt"]
            ),
            source: .gateway(method: method)
        )
    }

    private static func boolCapability(
        names: Set<String>,
        root: [String: AnyCodable],
        container: [String: AnyCodable],
        boolKeys: [String],
        nameFragments: [String]
    ) -> Bool {
        for key in boolKeys {
            if root[key]?.boolValue == true || container[key]?.boolValue == true {
                return true
            }
            if root[key]?.stringValue.map(normalizedTruth) == true || container[key]?.stringValue.map(normalizedTruth) == true {
                return true
            }
        }

        return names.contains { name in
            nameFragments.contains { fragment in name.contains(fragment) }
        }
    }

    private static func normalizedTruth(_ value: String) -> Bool {
        ["true", "yes", "1", "supported", "enabled"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func firstString(in dictionary: [String: AnyCodable], keys: [String]) -> String? {
        for key in keys {
            if let value = dictionary[key]?.stringValue, !value.isEmpty {
                return value
            }
            if let intValue = dictionary[key]?.intValue {
                return String(intValue)
            }
            if let doubleValue = dictionary[key]?.doubleValue {
                return String(doubleValue)
            }
        }
        return nil
    }

    private static func firstDictionary(in dictionary: [String: AnyCodable], keys: [String]) -> [String: AnyCodable]? {
        for key in keys {
            if let nested = dictionary[key]?.dictionaryValue {
                return nested
            }
        }
        return nil
    }

    private static func normalizedCapabilityNames(from value: AnyCodable) -> Set<String> {
        var names = Set<String>()
        collectCapabilityNames(from: value, into: &names)
        return names
    }

    private static func collectCapabilityNames(from value: AnyCodable, into names: inout Set<String>) {
        switch value {
        case .string(let string):
            let normalized = normalizeName(string)
            if !normalized.isEmpty { names.insert(normalized) }
        case .array(let array):
            array.forEach { collectCapabilityNames(from: $0, into: &names) }
        case .dictionary(let dictionary):
            for (key, value) in dictionary {
                if value.boolValue == true {
                    let normalized = normalizeName(key)
                    if !normalized.isEmpty { names.insert(normalized) }
                }

                if ["capabilities", "features", "supported", "supports", "modalities", "inputs"].contains(normalizeName(key)) {
                    collectCapabilityNames(from: value, into: &names)
                } else if value.dictionaryValue != nil || value.arrayValue != nil {
                    collectCapabilityNames(from: value, into: &names)
                }
            }
        case .int, .double, .bool, .null:
            break
        }
    }

    private static func normalizeName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
    }
}
