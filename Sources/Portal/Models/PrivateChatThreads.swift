import Foundation

internal struct PrivateChatModelChoice: Codable, Equatable {
    internal let id: String
    internal var provider: String?

    internal func confirmationText(_ outcome: ModelSwitchOutcome) -> String {
        outcome.confirmMessage.isEmpty
            ? "Switching to \(AgentModel.displayName(for: id)) may be expensive. Continue?"
            : outcome.confirmMessage
    }
}

internal struct PrivateChatThreads: Codable {
    internal struct Root: Codable, Identifiable {
        internal let id: UUID
        internal let text: String
        internal var sentAt: Date?
        internal var model: PrivateChatModelChoice?
        internal var runtimeID: String?
        internal var stableID: String?
        internal var replyCount = 0

        internal var sessionKey: String? { stableID ?? runtimeID }

        internal func status(pending: Bool, running: Bool, failed: Bool) -> Status {
            if failed { return .needsAttention }
            if running { return .working }
            if pending { return .sending }
            if replyCount > 0 { return .replied }
            return sessionKey == nil ? .notSent : .noReply
        }
    }

    internal enum Status: String {
        case needsAttention = "Needs attention"
        case working = "Working"
        case sending = "Sending…"
        case replied = "Replied"
        case notSent = "Not sent"
        case noReply = "No reply yet"
    }

    internal private(set) var roots: [Root] = []

    internal struct SearchResult: Identifiable {
        internal let root: Root
        internal let snippet: String?
        internal var id: Root.ID { root.id }
    }

    internal static func searchTerm(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    internal func search(_ query: String, cachedMessages: (Root) -> [ChatMessage]) -> [SearchResult] {
        let term = Self.searchTerm(query)
        guard !term.isEmpty else { return [] }
        return roots.reversed().compactMap { root in
            if let match = Self.match(term, in: root.text) {
                let snippet = root.text.count > 144 ? Self.snippet(in: root.text, around: match) : nil
                return SearchResult(root: root, snippet: snippet)
            }
            for message in Self.replies(in: cachedMessages(root)).reversed() where !message.isStreaming {
                let content = message.contentWithoutAttachments
                if let match = Self.match(term, in: content) {
                    return SearchResult(root: root, snippet: Self.snippet(in: content, around: match))
                }
            }
            return nil
        }
    }

    private static func match(_ term: String, in text: String) -> Range<String.Index>? {
        text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func snippet(in text: String, around match: Range<String.Index>) -> String {
        let start = text.index(match.lowerBound, offsetBy: -48, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: 144, limitedBy: text.endIndex) ?? text.endIndex
        let excerpt = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start == text.startIndex ? "" : "…") + excerpt + (end == text.endIndex ? "" : "…")
    }

    internal var commitmentAssociationRoots: [Root] {
        let counts = roots.compactMap(\.stableID).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return roots.reversed().filter { root in
            guard let source = root.stableID, !source.isEmpty else { return false }
            return counts[source] == 1
        }
    }

    internal func rootID(forCommitmentSource source: String) -> Root.ID? {
        guard !source.isEmpty else { return nil }
        let matches = roots.filter { $0.stableID == source }
        return matches.count == 1 ? matches.first?.id : nil
    }

    internal mutating func addRoot(_ draft: String, model: PrivateChatModelChoice? = nil, now: Date = Date()) -> Root? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let root = Root(id: UUID(), text: text, sentAt: now, model: model)
        roots.append(root)
        return root
    }

    internal mutating func bindRuntime(_ runtimeID: String, to id: Root.ID) {
        guard let index = roots.firstIndex(where: { $0.id == id && $0.runtimeID == nil }) else { return }
        roots[index].runtimeID = runtimeID
    }

    internal mutating func resolveStableID(_ stableID: String, forRuntime runtimeID: String) {
        guard stableID != runtimeID,
              let index = roots.firstIndex(where: { $0.runtimeID == runtimeID && $0.stableID == nil }) else { return }
        roots[index].stableID = stableID
    }

    internal mutating func recordReplyCount(_ count: Int, forSession key: String) {
        guard let index = roots.firstIndex(where: { $0.stableID == key || $0.runtimeID == key }),
              count > roots[index].replyCount else { return }
        roots[index].replyCount = count
    }

    /// The local root is rendered separately from the resumed transcript. Do
    /// not deduplicate authored follow-ups by text: repeated prompts are valid.
    internal static func replies(in messages: [ChatMessage]) -> [ChatMessage] {
        let conversation = messages.filter(isConversational)
        guard let root = conversation.firstIndex(where: { $0.role == .user }) else { return conversation }
        return Array(conversation.suffix(from: root + 1))
    }

    internal static func replyCount(in messages: [ChatMessage]) -> Int {
        messages.filter { $0.role == .assistant && !$0.isStreaming && !$0.content.isEmpty && isConversational($0) }.count
    }

    private static func isConversational(_ message: ChatMessage) -> Bool {
        let lines = message.content.split(separator: "\n", maxSplits: 1)
        guard lines.count == 2, lines[0].hasPrefix("[ASYNC DELEGATION BATCH COMPLETE — deleg_"),
              lines[0].hasSuffix("]"), lines[1].hasPrefix("A background fan-out unit you dispatched earlier") else {
            return message.delegationBatchNotice == nil && message.asyncDelegationBatch == nil
        }
        return false
    }

    internal static func activity(for tools: [ToolCallRecord]) -> String {
        let activeTool = tools.filter { !$0.isComplete }.max {
            ($0.startedAt ?? .distantPast, $0.name) < ($1.startedAt ?? .distantPast, $1.name)
        }
        switch activeTool?.name {
        case nil: return "Working on a reply…"
        case "web_search", "web_extract", "web_fetch": return "Web · Looking up information…"
        case "read_file", "search_files": return "Files · Reviewing relevant files…"
        case "write_file", "patch": return "Files · Making changes…"
        case "terminal": return "Terminal · Running a command…"
        case "delegate_task": return "Delegation · Coordinating help…"
        case "skill_view": return "Skills · Reading guidance…"
        case "browser", "browser_navigate", "browser_exec": return "Browser · Reviewing a page…"
        default: return "Tool · Working on your request…"
        }
    }
}

/// Portal-only index; the gateway still owns the conversational transcript.
internal struct PrivateChatThreadStore {
    internal var defaults: UserDefaults = .standard

    internal func load(for scope: ChatHomeScope) -> PrivateChatThreads {
        #if DEBUG
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--uitest"), process.environment["PORTAL_REMINDER_FIXTURE_ROOTS"] == "1",
           process.environment["PORTAL_GATEWAY_URL"] == scope.address, URL(string: scope.address)?.host == "127.0.0.1" {
            var fixture = PrivateChatThreads()
            for key in ["a", "b"] {
                if let root = fixture.addRoot("Synthetic commitment source " + key) {
                    fixture.bindRuntime("fixture-runtime-" + key, to: root.id)
                    fixture.resolveStableID("commitment-source-" + key, forRuntime: "fixture-runtime-" + key)
                }
            }
            return fixture
        }
        #endif
        guard let data = defaults.data(forKey: scope.threadStorageKey) else { return PrivateChatThreads() }
        do {
            return try JSONDecoder().decode(PrivateChatThreads.self, from: data)
        } catch {
            PortalLogger(category: "PrivateChatThreadStore").error("Could not decode the private thread index")
            return PrivateChatThreads()
        }
    }

    internal func save(_ threads: PrivateChatThreads, for scope: ChatHomeScope) {
        do {
            defaults.set(try JSONEncoder().encode(threads), forKey: scope.threadStorageKey)
        } catch {
            PortalLogger(category: "PrivateChatThreadStore").error("Could not encode the private thread index")
        }
    }
}
