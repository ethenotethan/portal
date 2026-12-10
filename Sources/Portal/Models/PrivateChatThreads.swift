import Foundation

internal struct PrivateChatThreads: Codable {
    internal struct Root: Codable, Identifiable {
        internal let id: UUID
        internal let text: String
        internal var runtimeID: String?
        internal var stableID: String?
        internal var replyCount = 0

        internal var sessionKey: String? { stableID ?? runtimeID }
    }

    internal private(set) var roots: [Root] = []

    internal func rootID(forCommitmentSource source: String) -> Root.ID? {
        guard !source.isEmpty else { return nil }
        let matches = roots.filter { $0.stableID == source }
        return matches.count == 1 ? matches.first?.id : nil
    }

    internal mutating func addRoot(_ draft: String) -> Root? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let root = Root(id: UUID(), text: text)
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
