import Testing
import Foundation
@testable import Portal

/// Deterministic reasoning↔tool concept linking via shared salient tokens —
/// no model. Links only on high-signal tokens; stopwords never link.
@Suite("Concept linker")
internal struct ConceptLinkerTests {

    private func beat(_ id: String, _ text: String) -> ThoughtGraphNode {
        ThoughtGraphNode(id: id, name: "reasoning", context: text, isComplete: true, startedAt: Date())
    }

    private func tool(_ id: String, name: String, _ context: String) -> ThoughtGraphNode {
        ThoughtGraphNode(id: id, name: name, context: context, isComplete: true, startedAt: Date())
    }

    @Test("a beat links to the tool that shares a file concept")
    internal func linksOnSharedFile() {
        let links = ConceptLinker.link(nodes: [
            beat("r1", "I should read the AuthService implementation"),
            tool("t1", name: "read_file", "Reading Sources/AuthService.swift"),
        ])
        #expect(links.count == 1)
        #expect(links.first?.reasoningID == "r1")
        #expect(links.first?.toolID == "t1")
        #expect(links.first?.concept == "authservice")
    }

    @Test("generic shared words (stopwords) do not link")
    internal func stopwordsDontLink() {
        let links = ConceptLinker.link(nodes: [
            beat("r1", "let me check the file and read the status"),
            tool("t1", name: "read_file", "reading a file to check status"),
        ])
        #expect(links.isEmpty)
    }

    @Test("no link when concepts don't overlap")
    internal func noOverlapNoLink() {
        let links = ConceptLinker.link(nodes: [
            beat("r1", "thinking about the Kubernetes deployment"),
            tool("t1", name: "read_file", "Reading Sources/Payment.swift"),
        ])
        #expect(links.isEmpty)
    }

    @Test("an empty reasoning beat does not prevent a later beat from linking")
    internal func emptyBeatDoesNotStopLaterLinks() {
        let links = ConceptLinker.link(nodes: [
            beat("empty", "read the file"),
            beat("matching", "Review GatewayClient"),
            tool("tool", name: "read_file", "Reading GatewayClient.swift"),
        ])

        #expect(links.count == 1)
        #expect(links.first?.reasoningID == "matching")
        #expect(links.first?.toolID == "tool")
        #expect(links.first?.concept == "gatewayclient")
    }

    @Test("one beat links to multiple tools sharing the concept")
    internal func fanOut() {
        let links = ConceptLinker.link(nodes: [
            beat("r1", "refactoring the GatewayClient connection logic"),
            tool("t1", name: "read_file", "Reading GatewayClient.swift"),
            tool("t2", name: "patch", "Editing GatewayClient.swift"),
        ])
        #expect(links.count == 2)
        #expect(Set(links.map(\.toolID)) == ["t1", "t2"])
    }

    @Test("tool-to-tool pairs are not linked (only reasoning↔tool)")
    internal func onlyReasoningToTool() {
        let links = ConceptLinker.link(nodes: [
            tool("t1", name: "read_file", "Reading GatewayClient.swift"),
            tool("t2", name: "patch", "Editing GatewayClient.swift"),
        ])
        #expect(links.isEmpty)
    }

    @Test("agent nodes are not treated as tool calls")
    internal func excludesAgentNodes() {
        let agent = ThoughtGraphNode(
            id: "a1",
            name: "researcher",
            context: "Inspecting GatewayClient.swift",
            isComplete: true,
            startedAt: Date(),
            agentID: "researcher-1"
        )
        let links = ConceptLinker.link(nodes: [
            beat("r1", "Reviewing GatewayClient.swift"),
            agent,
        ])

        #expect(links.isEmpty)
    }

    /// When a beat and tool share MORE than one salient token, the link is
    /// deterministic: it picks the smallest (alphabetically first) shared
    /// concept so two runs over the same nodes always draw the same edge.
    /// That determinism is what keeps the timeline overlay stable across
    /// redraws — a non-deterministic pick would make the displayed concept
    /// flicker between the candidates.
    @Test("multiple shared concepts resolve to the deterministic smallest token")
    internal func picksSmallestSharedConcept() {
        let links = ConceptLinker.link(nodes: [
            beat("r1", " reviewing the PortalAuth and SessionManager modules "),
            tool("t1", name: "read_file", "Reading PortalAuth and SessionManager"),
        ])
        #expect(links.count == 1)
        // Both "portalauth" and "sessionmanager" are shared and salient; the
        // smallest wins so the concept is stable, not whichever the set
        // iterator happened to return first.
        #expect(links.first?.concept == "portalauth")
    }

    @Test("link id composes reasoningID, toolID, and concept with tilde separator")
    internal func linkIDFormat() {
        let link = ConceptLink(reasoningID: "r1", toolID: "t1", concept: "authservice")
        #expect(link.id == "r1~t1~authservice")
    }

    // MARK: - Salient tokens (direct extraction)

    @Test("salientTokens extracts file basename from a tool's confident file path")
    internal func salientTokensExtractsConfidentFilePath() {
        // A patch tool with a file path in context triggers confidentFilePath,
        // whose basename stem becomes a salient token.
        let node = ThoughtGraphNode(
            id: "t1",
            name: "patch",
            context: "Editing Sources/PaymentProcessor.swift",
            isComplete: true,
            startedAt: Date()
        )
        let tokens = ConceptLinker.salientTokens(in: node)
        // File basename stem (without extension) from confidentFilePath
        #expect(tokens.contains("paymentprocessor"))
        // Stopword "Editing" is filtered out
        #expect(!tokens.contains("editing"))
    }

    @Test("salientTokens extracts compound identifiers from a reasoning beat that has no file path")
    internal func salientTokensOnReasoningBeat() {
        // A reasoning beat has category == .reasoning, so confidentFilePath
        // returns nil and tokens come only from text-based regex matching.
        let node = ThoughtGraphNode(
            id: "r1",
            name: "reasoning",
            context: "refactoring the UserManagerDelegate protocol",
            isComplete: true,
            startedAt: Date()
        )
        let tokens = ConceptLinker.salientTokens(in: node)
        // Compound camelCase identifier extracted from the text
        #expect(tokens.contains("usermanagerdelegate"))
        // Stopword "the" is filtered out
        #expect(!tokens.contains("the"))
        // Longer non-compound words still pass the length gate
        #expect(tokens.contains("refactoring"))
    }

    @Test("short snake-case, dotted, and hyphenated identifiers remain salient compounds")
    internal func salientTokensKeepShortCompounds() {
        let node = ThoughtGraphNode(
            id: "r1",
            name: "reasoning",
            context: "Compare a_b with x.y, a-b, and abc",
            isComplete: true,
            startedAt: Date()
        )

        let tokens = ConceptLinker.salientTokens(in: node)

        #expect(tokens.contains("a_b"))
        #expect(tokens.contains("x.y"))
        #expect(tokens.contains("a-b"))
        #expect(!tokens.contains("abc"))
    }

    @Test("salientTokens includes concepts carried only by the node summary")
    internal func salientTokensFromSummary() {
        let node = ThoughtGraphNode(
            id: "r1",
            name: "reasoning",
            context: nil,
            summary: "Inspecting SessionManager",
            isComplete: true,
            startedAt: Date()
        )

        let tokens = ConceptLinker.salientTokens(in: node)
        #expect(tokens.contains("sessionmanager"))
        #expect(tokens.contains("inspecting"))
    }

    @Test("salientTokens returns no concepts when context and summary are absent")
    internal func salientTokensOnEmptyNode() {
        let node = ThoughtGraphNode(
            id: "r1",
            name: "reasoning",
            context: nil,
            summary: nil,
            isComplete: true,
            startedAt: Date()
        )

        #expect(ConceptLinker.salientTokens(in: node).isEmpty)
    }
}
