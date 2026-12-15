import Foundation

/// A worker on a parent turn. The worker ID is not a resumable child session key.
internal struct AttachedRun: Identifiable, Codable, Hashable {
    internal enum Status: String, Codable {
        case unknown, queued, running, completed, failed, error, timeout, interrupted, finished

        internal var isLive: Bool { self == .queued || self == .running }
        internal var label: String {
            switch self {
            case .unknown: "Status unavailable"
            case .timeout: "Timed out"
            default: rawValue.capitalized
            }
        }
    }

    internal struct Output: Codable, Hashable {
        internal let tool: String
        internal let preview: String
        internal let isError: Bool
        internal var observedAt: Date?
        internal var observationID: UUID?
    }

    internal let id: String
    internal var ownerSessionID: String?
    internal var goal = ""
    internal var childSessionID: String?
    internal var model: String?
    internal var status: Status = .queued
    internal var summary: String?
    internal var activity: [Output] = []
    internal var outputTail: [Output] = []
    internal var startedAt: Date?
    internal var completedAt: Date?
    internal var dispatchToolID: String?
    internal var parentWorkerID: String?

    internal var title: String { goal.isEmpty ? "Delegated run" : goal }

    internal func statusLabel(parentIsStreaming: Bool) -> String {
        status.isLive && !parentIsStreaming ? "Last seen \(status.rawValue)" : status.label
    }

    /// Only lifecycle and tool observations; reasoning stays on its existing path.
    internal static func apply(_ event: GatewayEvent, to runs: inout [Self], dispatchToolID: String? = nil) -> Bool {
        switch event {
        case .subagentSpawnRequested(let payload), .subagentStart(let payload):
            guard let id = payload.subagentID, !id.isEmpty else { return false }
            return update(id, in: &runs) { run in
                if case .subagentStart = event {
                    run.status = .running
                    run.startedAt = run.startedAt ?? Date()
                }
                run.dispatchToolID = run.dispatchToolID ?? dispatchToolID
                run.parentWorkerID = run.parentWorkerID ?? payload.parentID
                if !payload.goal.isEmpty { run.goal = String(payload.goal.prefix(2_000)) }
                run.childSessionID = payload.childSessionID ?? run.childSessionID
                run.model = payload.model ?? run.model
            }
        case .subagentComplete(let payload):
            // Completion alone carries no parent turn ID. It must not turn a
            // late event for an unseen worker into an attachment on a new turn.
            guard let id = payload.subagentID, runs.contains(where: { $0.id == id }) else { return false }
            return update(id, in: &runs) { run in
                let status = payload.status.flatMap(Status.init(rawValue:)) ?? .finished
                run.status = status.isLive ? .finished : status
                run.completedAt = Date()
                if run.goal.isEmpty { run.goal = String(payload.goal.prefix(2_000)) }
                run.childSessionID = payload.childSessionID ?? run.childSessionID
                run.summary = payload.summary.map { String($0.prefix(12_000)) }
                run.outputTail = payload.outputTail
            }
        case .subagentTool(let payload):
            guard let id = payload.subagentID, let index = runs.firstIndex(where: { $0.id == id }),
                  runs[index].status.isLive, let tool = payload.toolName, !tool.isEmpty else { return false }
            let preview = String((payload.toolPreview ?? payload.text ?? "").prefix(1_000))
            // This frame reports a tool observation, not a measured duration or outcome.
            runs[index].activity.append(Output(tool: tool, preview: preview, isError: false,
                                               observedAt: Date(), observationID: UUID()))
            if runs[index].activity.count > 12 { runs[index].activity.removeFirst() }
            return true
        default:
            return false
        }
    }

    private static func update(_ id: String, in runs: inout [Self], apply: (inout Self) -> Void) -> Bool {
        let index = runs.firstIndex { $0.id == id }
        var run = index.map { runs[$0] } ?? Self(id: id)
        guard run.status.isLive else { return false }
        let before = run
        apply(&run)
        if let index {
            guard run != before else { return false }
            runs[index] = run
        } else {
            guard runs.count < 64 else { return false }
            runs.append(run)
        }
        return true
    }
}

/// A single message in the chat conversation.
struct ChatMessage: Identifiable, Codable {
    let id: UUID
    let role: Role
    /// Every value derived from the content (`contentWithoutAttachments`) is
    /// computed at most once per distinct content: the cache is a reference the
    /// struct's copies share, replaced whenever the content changes.
    internal var content: String {
        didSet { if content != oldValue { derived = ChatMessageDerived() } }
    }
    /// Parsed-once cache for values derived from `content`. A class, so the
    /// copies SwiftUI makes of this struct on every render (`prepareBubbleMessage`
    /// and friends) share one strip; `content`'s `didSet` swaps in a fresh one,
    /// so a streaming delta or an edit invalidates it. Nothing has to "prime"
    /// it: the eager scheme this replaces required every completion path to
    /// remember, and the one that forgot re-ran the MEDIA: strip over the whole
    /// message on every bubble render — the main-thread churn behind the
    /// long-session beachball. Excluded from Codable (derived, not persisted).
    private var derived = ChatMessageDerived()
    var isStreaming: Bool
    var toolCalls: [ToolCallRecord]
    /// Snapshot of the turn's thought-graph subagent + reasoning nodes,
    /// captured at message-complete so the per-session graph can replay this
    /// turn with full depth (tool bars persist via `toolCalls`; these add the
    /// reasoning diamonds and subagent lanes that the live integrators reset
    /// each turn). Empty for turns recorded before this was captured or for
    /// gateway-resumed history without live graph data.
    internal var graphSnapshot: TurnGraphSnapshot?
    /// Skills that shaped this turn — the ones the user attached before sending
    /// plus the ones the agent read mid-turn via `skill_view`.
    ///
    /// Recorded on the message because a turn's skills are a fact about that
    /// turn, not about the session: the attachment set changes as the
    /// conversation goes on, so asking "which skill produced this answer" is
    /// only answerable if each turn keeps its own copy. Empty for turns recorded
    /// before this was captured and for gateway-resumed history, which carries
    /// no skill data — those render as "not recorded" rather than as "none".
    internal var skills: [TurnSkillRecord] = []
    internal var attachedRuns: [AttachedRun] = []
    var reasoning: String?
    var thinkingTrace: ThinkingTrace?
    var usage: UsageInfo?
    var status: String? // "complete", "interrupted", "error"
    /// Whether this message should display the avatar. Set by ChatView based on
    /// grouping logic — only the last assistant message in a turn (when not streaming)
    /// shows it, creating a "traveling avatar" that follows the latest bot activity.
    var showAvatar: Bool = false
    /// Whether this message should display its timestamp. Set by ChatView —
    /// only the last message in a consecutive same-role group shows it.
    var showTimestamp: Bool = false
    internal var sentAt: Date?
    /// File attachments extracted from MEDIA: tags in the content.
    var attachments: [FileAttachment] = []

    /// Media attachments sent by the user with this message.
    var userAttachments: [MediaAttachment] = []

    /// Content with MEDIA: lines stripped (for rendering in bubbles). Stripped
    /// once per distinct content (see `derived`); the bubbles read raw `content`
    /// while a message streams, so the strip runs when the turn settles.
    var contentWithoutAttachments: String {
        derived.strippedContent { MediaParser.stripMediaTags(from: content) }
    }

    /// Whether the strip has already run for the current content — for tests
    /// that pin the once-per-content guarantee.
    internal var hasStrippedContentCached: Bool { derived.hasStrippedContent() }

    enum CodingKeys: String, CodingKey {
        case id, role, content, isStreaming, toolCalls, reasoning, thinkingTrace
        case usage, status, attachments, userAttachments, graphSnapshot, skills, attachedRuns, sentAt
    }

    internal init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(Role.self, forKey: .role)
        content = try container.decode(String.self, forKey: .content)
        isStreaming = try container.decodeIfPresent(Bool.self, forKey: .isStreaming) ?? false
        toolCalls = try container.decodeIfPresent([ToolCallRecord].self, forKey: .toolCalls) ?? []
        graphSnapshot = try container.decodeIfPresent(TurnGraphSnapshot.self, forKey: .graphSnapshot)
        skills = try container.decodeIfPresent([TurnSkillRecord].self, forKey: .skills) ?? []
        attachedRuns = try container.decodeIfPresent([AttachedRun].self, forKey: .attachedRuns) ?? []
        reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
        thinkingTrace = try container.decodeIfPresent(ThinkingTrace.self, forKey: .thinkingTrace)
        usage = try container.decodeIfPresent(UsageInfo.self, forKey: .usage)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        sentAt = try container.decodeIfPresent(Date.self, forKey: .sentAt)
        attachments = try container.decodeIfPresent([FileAttachment].self, forKey: .attachments) ?? []
        userAttachments = try container.decodeIfPresent([MediaAttachment].self, forKey: .userAttachments) ?? []
    }

    enum Role: String, Equatable, Codable {
        case user
        case assistant
    }

    init(
        id: UUID = UUID(),
        role: Role,
        content: String,
        isStreaming: Bool = false,
        toolCalls: [ToolCallRecord] = [],
        graphSnapshot: TurnGraphSnapshot? = nil,
        skills: [TurnSkillRecord] = [],
        reasoning: String? = nil,
        thinkingTrace: ThinkingTrace? = nil,
        usage: UsageInfo? = nil,
        status: String? = nil,
        userAttachments: [MediaAttachment] = [],
        sentAt: Date? = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.isStreaming = isStreaming
        self.toolCalls = toolCalls
        self.graphSnapshot = graphSnapshot
        self.skills = skills
        self.reasoning = reasoning
        self.thinkingTrace = thinkingTrace
        self.usage = usage
        self.status = status
        self.userAttachments = userAttachments
        self.sentAt = sentAt
    }

    /// True for gateway-injected cron context messages that should not
    /// be shown in the chat transcript.
    internal var isCronInjection: Bool {
        role == .user && content.hasPrefix("[IMPORTANT:") && content.contains("cron job")
    }

    /// Structured gateway async-delegation completion content. The gateway can
    /// send either a bare marker or a marker followed by the batch's returned
    /// results. Matching the first line keeps those results in a dedicated card
    /// instead of treating the whole envelope as ordinary assistant prose.
    internal var delegationBatchNotice: DelegationBatchNotice? {
        guard role == .assistant else { return nil }
        // A notice opens with "[" or the bare marker. Check that on the first
        // non-blank character before normalizing: this is read per row per
        // render, and normalizing the full content of every visible assistant
        // message made each transcript pass O(total characters on screen).
        guard let start = content.firstIndex(where: { !$0.isWhitespace }) else { return nil }
        if content[start] != "[" {
            let probe = content[start...].prefix(23)
            guard probe.uppercased() == "ASYNC DELEGATION BATCH " else { return nil }
        }
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newline = trimmed.firstIndex(of: "\n") else {
            return DelegationBatchNotice.parse(header: trimmed, details: nil)
        }

        let header = String(trimmed[..<newline])
        let detailsStart = trimmed.index(after: newline)
        let details = String(trimmed[detailsStart...])
            .trimmingCharacters(in: .newlines)
        return DelegationBatchNotice.parse(
            header: header,
            details: details.isEmpty ? nil : details
        )
    }

    /// Compatibility convenience for callers that only need the marker label.
    internal var delegationBatchNoticeLabel: String? {
        delegationBatchNotice?.label
    }

    /// Non-nil when this assistant message is a *rich* async-delegation batch
    /// completion report — the multi-task `[ASYNC DELEGATION BATCH COMPLETE —
    /// deleg_…]` block the gateway re-injects when a fan-out of subagents
    /// finishes. Unlike `delegationBatchNoticeLabel` (a bare marker with no
    /// body), this one carries the full report — a preamble plus one `--- ✓ TASK
    /// n/m … ---` section per subagent — which reads as an unformatted wall
    /// through the plain markdown bubble. Parsing it lets the transcript render
    /// each task as its own card.
    internal var asyncDelegationBatch: DelegationBatchMessage? {
        guard role == .assistant else { return nil }
        return DelegationBatchMessage.parse(content)
    }
}

/// The parse-once store behind `ChatMessage`'s derived values. One instance per
/// distinct content (the struct replaces it when `content` changes); the lock
/// exists because messages are read on the main actor and mutated by the
/// gateway's event handling, and a memo must never hand out a half-written
/// value.
internal final class ChatMessageDerived: @unchecked Sendable {
    private let lock = NSLock()
    private var stripped: String?

    internal init() {}

    /// The stripped content, computing it on first access only.
    internal func strippedContent(_ compute: () -> String) -> String {
        lock.lock()
        if let stripped {
            lock.unlock()
            return stripped
        }
        lock.unlock()
        let value = compute()
        lock.lock()
        defer { lock.unlock() }
        if let stripped { return stripped }
        stripped = value
        return value
    }

    internal func hasStrippedContent() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stripped != nil
    }
}

/// Presentation data recovered from an async-delegation batch envelope.
internal struct DelegationBatchNotice: Equatable, Sendable {
    internal let label: String
    internal let batchID: String?
    internal let details: String?

    fileprivate static func parse(header: String, details: String?) -> DelegationBatchNotice? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("]") else { return nil }
        let inner: Substring
        if trimmed.hasPrefix("[") {
            inner = trimmed.dropFirst().dropLast()
        } else {
            guard trimmed.uppercased().hasPrefix("ASYNC DELEGATION BATCH ") else { return nil }
            inner = trimmed.dropLast()
        }
        guard !inner.contains("]") else { return nil }

        let parts = inner.split(separator: "—", maxSplits: 1, omittingEmptySubsequences: false)
        let marker = parts[0].trimmingCharacters(in: .whitespaces)
        let upper = marker.uppercased()
        guard upper.contains("DELEGATION"), upper.contains("BATCH") else { return nil }
        if details != nil, upper != "ASYNC DELEGATION BATCH COMPLETE" {
            return nil
        }

        var label = marker.lowercased()
        if label.hasPrefix("async ") {
            label = String(label.dropFirst("async ".count))
        }
        let batchID = parts.count == 2
            ? parts[1].trimmingCharacters(in: .whitespaces)
            : nil

        return DelegationBatchNotice(
            label: label.isEmpty ? "delegation batch complete" : label,
            batchID: batchID?.isEmpty == false ? batchID : nil,
            details: details
        )
    }
}

/// Structured model/gateway-provided thinking/reasoning trace for a single assistant turn.
/// This is shown as an expandable trace, rather than being reparsed as normal markdown
/// while the turn is streaming.
struct ThinkingTrace: Identifiable, Codable, Equatable {
    let id: UUID
    var blocks: [ThinkingBlock]
    var isStreaming: Bool
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        blocks: [ThinkingBlock] = [],
        isStreaming: Bool = true,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.blocks = blocks
        self.isStreaming = isStreaming
        self.updatedAt = updatedAt
    }

    var fullText: String {
        blocks.map(\.text).joined(separator: "\n")
    }

    var characterCount: Int {
        blocks.reduce(0) { $0 + $1.text.count }
    }

    mutating func append(_ text: String, kind: ThinkingBlock.Kind) {
        updatedAt = Date()
        if let lastIndex = blocks.indices.last, blocks[lastIndex].kind == kind, blocks[lastIndex].label == nil {
            blocks[lastIndex].text += text
            blocks[lastIndex].updatedAt = updatedAt
        } else {
            blocks.append(ThinkingBlock(kind: kind, text: text, startedAt: updatedAt, updatedAt: updatedAt))
        }
    }

    /// Append a discrete labelled block (e.g. a MoA reference answer) that
    /// lands whole — never merged with neighbouring delta blocks.
    mutating func appendDiscreteBlock(_ text: String, kind: ThinkingBlock.Kind, label: String) {
        updatedAt = Date()
        blocks.append(ThinkingBlock(kind: kind, text: text, label: label, startedAt: updatedAt, updatedAt: updatedAt))
    }

    mutating func finish() {
        isStreaming = false
        updatedAt = Date()
    }
}

struct ThinkingBlock: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, Equatable {
        case thinking
        case reasoning
        case toolStatus
        /// A Mixture-of-Agents reference answer from one slot/model.
        case moaReference
    }

    let id: UUID
    var kind: Kind
    var text: String
    /// Slot/model label for discrete blocks (MoA references). Optional so
    /// old persisted traces decode fine.
    var label: String?
    var startedAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), kind: Kind, text: String, label: String? = nil, startedAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.text = text
        self.label = label
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }
}

/// A context-compaction event on a turn's timeline — a moment the agent folded
/// its conversation history to reclaim tokens. The thought graph draws it as a
/// full-height "fold" rule across every lane, because a compaction isn't one
/// actor's step: it reshapes the whole turn's context.
///
/// Two honest provenances, both derived from real gateway signals (never
/// inferred): `.manual` from a live `status.update kind="compressing"` (a user
/// `/compress`, so the moment is precise) and `.automatic`, detected from the
/// cumulative `usage.compressions` counter ticking at message-complete — which
/// carries no timestamp, so an auto marker is stamped at the turn's end.
internal struct CompactionMarker: Codable, Identifiable, Equatable {
    internal enum Trigger: String, Codable {
        /// Live `/compress` — precise moment the fold began.
        case manual
        /// Counter delta seen at turn end — approximate moment (turn end).
        case automatic
    }

    internal let id: String
    /// Wall-clock moment mapped onto the timeline (like a node's `startedAt`).
    internal let at: Date
    internal let trigger: Trigger
    /// Short honest rule label ("context compacted"). nil draws the bare fold.
    internal let detail: String?

    internal init(id: String, at: Date, trigger: Trigger, detail: String? = nil) {
        self.id = id
        self.at = at
        self.trigger = trigger
        self.detail = detail
    }
}

/// The thought-graph depth for one turn, snapshotted at message-complete so a
/// past turn can be replayed with reasoning beats + subagent lanes — not just
/// its tool bars. The tool calls themselves live on `ChatMessage.toolCalls`;
/// this carries the node sets the live integrators reset each turn.
/// `ThoughtGraphNode` is Codable, so this round-trips to the session JSON.
internal struct TurnGraphSnapshot: Codable {
    /// Spawned-subagent nodes (agent lanes + their tool steps).
    internal var agentNodes: [ThoughtGraphNode]
    /// Reasoning-beat marker nodes.
    internal var reasoningNodes: [ThoughtGraphNode]
    /// Context-compaction folds observed during the turn. Optional so turns
    /// persisted before this field existed still decode (same convention as
    /// `ToolCallRecord`'s later-added optionals).
    internal var compactions: [CompactionMarker]?

    internal var isEmpty: Bool {
        agentNodes.isEmpty && reasoningNodes.isEmpty && (compactions?.isEmpty ?? true)
    }

    internal init(
        agentNodes: [ThoughtGraphNode] = [],
        reasoningNodes: [ThoughtGraphNode] = [],
        compactions: [CompactionMarker] = []
    ) {
        self.agentNodes = agentNodes
        self.reasoningNodes = reasoningNodes
        self.compactions = compactions.isEmpty ? nil : compactions
    }
}

/// Record of a tool invocation within a conversation turn.
struct ToolCallRecord: Identifiable, Codable, ToolCallRepresentable {
    let id: String         // tool_call_id from server
    var name: String
    var context: String?   // Preview text from tool.start
    var summary: String?   // Summary from tool.complete
    var durationSeconds: Double?
    var inlineDiff: String?
    var isComplete: Bool
    /// Wall-clock arrival of tool.start / tool.complete. Optional so history
    /// entries (which have no timing data) and old persisted turns decode fine.
    var startedAt: Date?
    var completedAt: Date?
    /// Output-security scanner verdict (tool.output_risk). Optional so old
    /// persisted turns and unscanned tools decode fine.
    var riskLevel: ToolRiskLevel?
    var riskFindings: [String]?
    var riskRedacted: Bool?

    init(
        id: String,
        name: String,
        context: String? = nil,
        summary: String? = nil,
        durationSeconds: Double? = nil,
        inlineDiff: String? = nil,
        isComplete: Bool = false,
        startedAt: Date? = nil,
        completedAt: Date? = nil,
        riskLevel: ToolRiskLevel? = nil,
        riskFindings: [String]? = nil,
        riskRedacted: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.context = context
        self.summary = summary
        self.durationSeconds = durationSeconds
        self.inlineDiff = inlineDiff
        self.isComplete = isComplete
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.riskLevel = riskLevel
        self.riskFindings = riskFindings
        self.riskRedacted = riskRedacted
    }

    /// Apply an output-risk verdict to this record.
    mutating func applyRisk(_ payload: ToolOutputRiskPayload) {
        riskLevel = payload.risk
        riskFindings = payload.findings.isEmpty ? nil : payload.findings
        riskRedacted = payload.redacted ? true : nil
    }
}

// MARK: - File Attachment

/// A file attachment extracted from a MEDIA: tag in agent output.
struct FileAttachment: Identifiable, Codable {
    let id: UUID
    let source: Source
    var downloadState: DownloadState = .notStarted
    var mimeType: String?

    /// The source location of the attachment — local file path or remote HTTP URL.
    enum Source: Equatable, Hashable, Codable {
        case local(path: String)
        case remote(url: URL)
    }

    /// Runtime download state for remote attachments. Not persisted (excluded from Codable).
    enum DownloadState: Equatable {
        case notStarted
        case downloading(progress: Double)
        case ready(data: Data)
        case failed(error: String)
    }

    // MARK: - Computed backward-compatible properties

    /// File path. For local files, returns the absolute path.
    /// For remote files, returns the URL string (for display/logging only).
    var path: String {
        switch source {
        case .local(let p): return p
        case .remote(let url): return url.absoluteString
        }
    }

    /// Display file name extracted from the source.
    var fileName: String {
        switch source {
        case .local(let p):
            return (p as NSString).lastPathComponent
        case .remote(let url):
            return url.lastPathComponent
        }
    }

    /// File extension derived from the source.
    var fileExtension: String {
        switch source {
        case .local(let p):
            return (p as NSString).pathExtension
        case .remote(let url):
            return url.pathExtension
        }
    }

    /// Whether this attachment is a remote file that needs downloading.
    var isRemote: Bool {
        if case .remote = source { return true }
        return false
    }

    enum Category: String, Codable {
        case html
        case pdf
        case image
        case audio
        case video
        case other

        init(ext: String) {
            switch ext.lowercased() {
            case "html", "htm":       self = .html
            case "pdf":               self = .pdf
            case "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tiff":
                self = .image
            case "mp3", "wav", "ogg", "m4a", "flac", "aac":
                self = .audio
            case "mp4", "mov", "avi", "mkv", "webm":
                self = .video
            default:                  self = .other
            }
        }

        /// SF Symbol icon for this category.
        var icon: String {
            switch self {
            case .html:  "safari"
            case .pdf:   "doc.richtext"
            case .image: "photo"
            case .audio: "waveform"
            case .video: "film"
            case .other: "doc"
            }
        }
    }

    /// The category derived from the source's file extension.
    var category: Category {
        Category(ext: fileExtension)
    }

    // MARK: - Initializers

    /// Local file attachment (backward-compatible with existing code).
    init(path: String) {
        self.id = UUID()
        self.source = .local(path: path)
        self.mimeType = nil
    }

    /// Remote file attachment (needs download before preview).
    init(remoteURL: URL, mimeType: String? = nil) {
        self.id = UUID()
        self.source = .remote(url: remoteURL)
        self.mimeType = mimeType
        self.downloadState = .notStarted
    }

    // MARK: - Disk Cache

    /// Base directory for persisted remote attachment downloads.
    /// Files survive app restarts so downloaded attachments stay ready.
    static var cacheDirectory: URL {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("com.ethenotethan.Portal/attachments", isDirectory: true)
    }

    /// Deterministic cache URL for this attachment's downloaded data.
    var cacheFileURL: URL {
        let ext = fileExtension.isEmpty ? "dat" : fileExtension
        return Self.cacheDirectory.appendingPathComponent("\(id.uuidString).\(ext)")
    }

    /// A local URL suitable for native media playback or opening in another app.
    /// Remote attachments become playable after their downloaded bytes have been
    /// persisted to the attachment cache.
    internal var previewFileURL: URL? {
        switch source {
        case .local(let path):
            return URL(fileURLWithPath: path)
        case .remote:
            guard case .ready = downloadState,
                  FileManager.default.fileExists(atPath: cacheFileURL.path) else {
                return nil
            }
            return cacheFileURL
        }
    }

    /// Persist downloaded data to the disk cache so it survives app restarts.
    func persistToDisk(data: Data) {
        Self.persistToCache(id: id, data: data, fileExtension: fileExtension)
    }

    /// Persist data for a specific attachment ID (static, usable before attachment is fully constructed).
    static func persistToCache(id: UUID, data: Data, fileExtension: String) {
        let fm = FileManager.default
        let ext = fileExtension.isEmpty ? "dat" : fileExtension
        let url = cacheDirectory.appendingPathComponent("\(id.uuidString).\(ext)")
        do {
            try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            print("[FileAttachment] Failed to persist attachment \(id) to cache: \(error)")
        }
    }

    /// Remove cached file for this attachment (cleanup after failed download, etc).
    func clearDiskCache() {
        try? FileManager.default.removeItem(at: cacheFileURL)
    }

    // MARK: - Codable

    enum CodingKeys: String, CodingKey {
        case id, source, mimeType
    }

    internal init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.source = try container.decode(Source.self, forKey: .source)
        self.mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)

        // Restore from disk cache if previously downloaded
        if case .remote = source, !Self.isLocalCacheOnly {
            let cacheURL = Self.cacheDirectory.appendingPathComponent("\(id.uuidString).\(fileExtension.isEmpty ? "dat" : fileExtension)")
            if let data = try? Data(contentsOf: cacheURL) {
                self.downloadState = .ready(data: data)
            } else {
                self.downloadState = .notStarted
            }
        } else {
            self.downloadState = .notStarted
        }
    }

    /// True when running in a context where the disk cache is unavailable
    /// (unit tests, etc). Override in tests to prevent cache access.
    static var isLocalCacheOnly: Bool {
        let cached = objc_getAssociatedObject(Self.self, &cacheKey) as? Bool
        return cached ?? false
    }

    internal func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(source, forKey: .source)
        try container.encodeIfPresent(mimeType, forKey: .mimeType)
    }
}

nonisolated(unsafe) private var cacheKey: UInt8 = 0

// MARK: - MEDIA: Parser

/// Parses MEDIA: tags from agent response text.
/// Format: `MEDIA:/absolute/path/to/file.ext` or `MEDIA:http://gateway:8642/v1/files/{session}/{file}.ext` on its own line.
struct MediaParser {
    /// Regex matching standalone MEDIA: lines (not embedded in prose).
    /// Mirrors the TUI's MEDIA_LINE_RE pattern.
    nonisolated(unsafe) private static let mediaLinePattern = /^\s*`?MEDIA:\s*(\S+?)`?\s*$/

    /// Extract all MEDIA: file paths from content.
    ///
    /// - Parameter resolveHost: rewrites a remote URL's loopback host to the
    ///   reachable backend host (see `AgentBackend.resolvedMediaURL`). The
    ///   agent may hand back `http://localhost:8642/v1/files/…`, which is
    ///   unreachable off-device; resolving here means every downstream
    ///   consumer (prefetch, chip tap, preview, open) sees the fixed URL.
    ///   Defaults to identity so the parser stays pure and testable.
    internal static func extractAttachments(
        from content: String,
        resolveHost: (String) -> String = { $0 }
    ) -> [FileAttachment] {
        content.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line in
            guard let match = line.wholeMatch(of: mediaLinePattern) else { return nil }
            let captured = String(match.1)

            // Remote URL
            if captured.hasPrefix("http://") || captured.hasPrefix("https://"),
               let url = URL(string: resolveHost(captured)) {
                return FileAttachment(remoteURL: url)
            }

            // Local file path
            let path = captured
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return FileAttachment(path: path)
        }
    }

    /// Return content with MEDIA: lines stripped.
    static func stripMediaTags(from content: String) -> String {
        // The perf ratchet counts these: one per distinct message content, never
        // one per render (see ChatMessage.contentWithoutAttachments and the harness).
        PerfCounter.tick("chat.stripMediaTags")
        return content.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                line.wholeMatch(of: mediaLinePattern) == nil
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
