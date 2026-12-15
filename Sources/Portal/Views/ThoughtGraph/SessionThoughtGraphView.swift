import SwiftUI

// MARK: - Turn model

/// One turn's worth of thought-graph data, reconstructed from a persisted
/// assistant `ChatMessage`. A session is an ensemble of these — the per-turn
/// flamechart, replayable across the whole conversation.
internal struct SessionTurn: Identifiable {
    internal let id: UUID
    /// 1-based turn number for display.
    internal let index: Int
    /// The user prompt that opened this turn, trimmed for the rail label.
    internal let prompt: String
    /// Assistant reply preview, for the rail subtitle.
    internal let replyPreview: String
    /// Nodes composed for this turn: tool bars (always) + subagent lanes and
    /// reasoning beats (present when the turn carried a graph snapshot).
    internal let nodes: [ThoughtGraphNode]
    /// Context-compaction folds during this turn, drawn as full-height rules
    /// across the flamechart. Empty for turns with no compaction (the common
    /// case) or persisted before compaction capture existed.
    internal let compactions: [CompactionMarker]
    /// Skills that shaped this turn ("what") — those the user attached before
    /// sending plus those the agent read mid-turn via `skill_view`, replayed from
    /// `ChatMessage.skills`. Empty for turns recorded before per-turn capture
    /// existed and for gateway-resumed history, which carries no skill data; the
    /// panel shows an honest "not recorded" state rather than inventing them.
    internal let skills: [TurnSkillRecord]
    /// Tool-call count, for the rail badge.
    internal let toolCount: Int
    /// Whether full depth (reasoning/subagents) is available, vs tool-only —
    /// true for turns recorded before graph-snapshot capture or resumed from
    /// gateway history without timing.
    internal let toolsOnly: Bool

    internal var title: String {
        prompt.isEmpty ? "Turn \(index)" : prompt
    }
}

/// A scoped projection that never consumes the reasoning or subagent snapshots.
internal struct PrivateThreadActivity {
    internal let messages: [ChatMessage]
    internal let tools: [ToolCallRecord]
    internal let streamingMessageID: UUID?
    internal let live: Bool

    @MainActor
    internal var graph: (turns: [SessionTurn], liveTurnID: UUID?) {
        let recorded = SessionTurnBuilder.memoizedTurns(from: messages, toolActivityOnly: true)
        var turns = recorded.filter { !$0.nodes.isEmpty }
        guard live, let streamingMessageID else { return (turns, nil) }
        let runs = messages.first { $0.id == streamingMessageID }?.attachedRuns ?? []
        let sortedTools = tools.sorted {
            ($0.startedAt ?? .distantPast, $0.id) < ($1.startedAt ?? .distantPast, $1.id)
        }
        let workers = SessionTurnBuilder.workerNodes(runs: runs, tools: sortedTools)
        guard !tools.isEmpty || !workers.isEmpty else { return (turns, nil) }
        turns.append(SessionTurn(id: streamingMessageID, index: recorded.count + 1, prompt: "Current turn",
                                 replyPreview: "", nodes: ThoughtGraphLayoutEngine.composeTimeline(tools: sortedTools, agentNodes: workers),
                                 compactions: [], skills: [],
                                 toolCount: sortedTools.count + workers.filter { !$0.isAgent }.count, toolsOnly: workers.isEmpty))
        return (turns, streamingMessageID)
    }
}

internal enum SessionTurnBuilder {
    /// Split a transcript into per-turn graphs. Each assistant message is one
    /// turn; the nearest preceding user message supplies the prompt label.
    /// MainActor-isolated because `composeTimeline` is (it lives on the engine).
    @MainActor
    internal static func turns(from messages: [ChatMessage], toolActivityOnly: Bool = false) -> [SessionTurn] {
        var turns: [SessionTurn] = []
        var pendingPrompt = ""
        var pendingSkills: [TurnSkillRecord] = []
        var turnIndex = 0

        for message in messages {
            switch message.role {
            case .user:
                pendingPrompt = message.content
                pendingSkills = message.skills
            case .assistant:
                if toolActivityOnly && message.isStreaming { continue }
                // Skip empty assistant turns (no tools, no reply) — nothing to graph.
                let snapshot = toolActivityOnly ? nil : message.graphSnapshot
                let workers = toolActivityOnly ? workerNodes(runs: message.attachedRuns, tools: message.toolCalls) : []
                guard !message.toolCalls.isEmpty || !workers.isEmpty
                    || snapshot?.isEmpty == false
                    || !message.content.isEmpty else { continue }
                turnIndex += 1
                let nodes = ThoughtGraphLayoutEngine.composeTimeline(
                    tools: message.toolCalls.sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) },
                    agentNodes: toolActivityOnly ? workers : snapshot?.agentNodes ?? [],
                    reasoningNodes: snapshot?.reasoningNodes ?? []
                )
                turns.append(SessionTurn(
                    id: message.id,
                    index: turnIndex,
                    prompt: pendingPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                    replyPreview: String(message.content.prefix(80)),
                    nodes: nodes,
                    compactions: snapshot?.compactions ?? [],
                    // The assistant message carries the full record (attached +
                    // agent-loaded). Fall back to the prompt's attached-only set
                    // for a turn interrupted before it completed, which never got
                    // stamped.
                    skills: toolActivityOnly ? [] : (message.skills.isEmpty ? pendingSkills : message.skills),
                    toolCount: message.toolCalls.count + workers.filter { !$0.isAgent }.count,
                    toolsOnly: workers.isEmpty && (snapshot == nil || snapshot?.isEmpty == true)
                ))
                pendingPrompt = ""
                pendingSkills = []
            }
        }
        return turns
    }

    /// Project only observations recorded on this assistant message. A cold
    /// locator without lifecycle evidence is a card, not a measured run.
    internal static func workerNodes(runs: [AttachedRun], tools: [ToolCallRecord]) -> [ThoughtGraphNode] {
        let observed = runs.filter { $0.startedAt != nil || $0.completedAt != nil }
        let workerIDs = Set(observed.map(\.id))
        let toolIDs = Set(tools.map(\.id))
        return observed.flatMap { run in
            let nodeID = SubagentGraphIntegrator.agentNodeID(for: run.id)
            let parentID: String?
            if let parent = run.parentWorkerID, parent != run.id, workerIDs.contains(parent) {
                parentID = SubagentGraphIntegrator.agentNodeID(for: parent)
            } else {
                parentID = run.dispatchToolID.flatMap { toolIDs.contains($0) ? $0 : nil }
            }
            let failed = [.failed, .error, .timeout, .interrupted].contains(run.status)
            let span = ThoughtGraphNode(id: nodeID, name: "agent", context: run.title,
                                        isComplete: run.completedAt != nil, isError: failed,
                                        parentIDs: parentID.map { [$0] } ?? [],
                                        startedAt: run.startedAt, completedAt: run.completedAt,
                                        agentID: run.id, modelName: run.model)
            var previous = nodeID
            let steps = run.activity.compactMap { output -> ThoughtGraphNode? in
                guard let time = output.observedAt, let id = output.observationID else { return nil }
                let step = ThoughtGraphNode(id: "\(nodeID)-tool-\(id)", name: output.tool,
                                            context: output.preview, isComplete: true,
                                            parentIDs: [previous], startedAt: time, completedAt: time,
                                            ownerAgentID: run.id)
                previous = step.id
                return step
            }
            return [span] + steps
        }
    }

    /// A cheap identity for `messages` as far as `turns(from:)` is concerned:
    /// every field the builder and `composeTimeline` read, hashed per message.
    /// Assistant content is hashed by length — a streaming message grows with
    /// every delta and the turn only needs its preview — while a user prompt is
    /// hashed by value because it IS the turn's label.
    internal static func fingerprint(of messages: [ChatMessage], includeWorkers: Bool = false) -> Int {
        var hasher = Hasher()
        hasher.combine(messages.count)
        for message in messages {
            hasher.combine(message.id)
            hasher.combine(message.role.rawValue)
            if message.role == .user {
                hasher.combine(message.content)
            } else {
                hasher.combine(message.content.count)
            }
            hasher.combine(message.isStreaming)
            hasher.combine(message.skills.count)
            if includeWorkers { hasher.combine(message.attachedRuns) }
            hasher.combine(message.toolCalls.count)
            for tool in message.toolCalls {
                hasher.combine(tool.id)
                hasher.combine(tool.name)
                hasher.combine(tool.isComplete)
                hasher.combine(tool.startedAt)
                hasher.combine(tool.completedAt)
                hasher.combine(tool.summary?.count ?? -1)
                hasher.combine(tool.context?.count ?? -1)
                hasher.combine(tool.durationSeconds)
                hasher.combine(tool.riskLevel?.rawValue)
            }
            if let snapshot = message.graphSnapshot {
                hasher.combine(snapshot.agentNodes.count)
                hasher.combine(snapshot.reasoningNodes.count)
                hasher.combine(snapshot.compactions?.count ?? -1)
            } else {
                hasher.combine(-1)
            }
        }
        return hasher.finalize()
    }

    /// `turns(from:)` is read from several computed properties of one view body
    /// (the pager, the counter, the panel context, the export scope), so each
    /// publish ran it about five times — every pass sorting every turn's tool
    /// calls and composing its timeline over the whole session. The canvas and
    /// the graph pane go through this memo instead; a few entries so the two
    /// surfaces showing different transcripts don't evict each other.
    @MainActor private static var memo: [(fingerprint: Int, turns: [SessionTurn])] = []
    private static let memoLimit = 4

    @MainActor
    internal static func memoizedTurns(from messages: [ChatMessage], toolActivityOnly: Bool = false) -> [SessionTurn] {
        var hasher = Hasher()
        hasher.combine(fingerprint(of: messages, includeWorkers: toolActivityOnly))
        hasher.combine(toolActivityOnly)
        let fingerprint = hasher.finalize()
        if let hit = memo.first(where: { $0.fingerprint == fingerprint }) { return hit.turns }
        let built = turns(from: messages, toolActivityOnly: toolActivityOnly)
        memo.append((fingerprint, built))
        if memo.count > memoLimit { memo.removeFirst() }
        return built
    }

    /// How many transcripts the memo currently holds — for tests.
    @MainActor internal static var memoizedTranscriptCount: Int { memo.count }
}

// MARK: - Per-turn metrics

/// The consolidated numbers for one turn, derived purely from its nodes — no
/// invention. Drives the metrics bar so a turn reads at a glance (how long, how
/// many tools/thoughts/subagents, what it cost) before you dive into the graph.
private struct TurnMetrics {
    let toolCount: Int
    let reasoningCount: Int
    let subagentCount: Int
    let errorCount: Int
    let compactionCount: Int
    /// Wall-clock span of the turn (first start → last finish). nil when no
    /// node carried a timestamp (a tools-only history snapshot).
    let duration: TimeInterval?
    /// Summed subagent token/cost rollups. nil when nothing reported usage.
    let totalTokens: Int?
    let totalCostUSD: Double?

    /// Build from raw nodes + compaction folds. `toolCount` is authoritative
    /// when the caller knows it (a persisted turn's `message.toolCalls.count`);
    /// otherwise it's derived from the nodes (main-loop tool bars only — not
    /// subagents, reasoning beats, or a subagent's own steps).
    init(nodes: [ThoughtGraphNode], compactions: [CompactionMarker], toolCount: Int? = nil) {
        self.toolCount = toolCount ?? nodes.filter {
            !$0.isAgent && $0.category != .reasoning && $0.ownerAgentID == nil
        }.count
        self.reasoningCount = nodes.filter { $0.category == .reasoning }.count
        self.subagentCount = nodes.filter { $0.isAgent }.count
        self.errorCount = nodes.filter { $0.isError }.count
        self.compactionCount = compactions.count

        let starts = nodes.compactMap(\.startedAt)
        let ends = nodes.compactMap { $0.completedAt ?? $0.startedAt }
        if let first = starts.min(), let last = ends.max(), last > first {
            self.duration = last.timeIntervalSince(first)
        } else {
            self.duration = nil
        }

        let tokens = nodes.compactMap(\.totalTokens).reduce(0, +)
        self.totalTokens = tokens > 0 ? tokens : nil
        let cost = nodes.compactMap(\.costUSD).reduce(0, +)
        self.totalCostUSD = cost > 0 ? cost : nil
    }

    init(turn: SessionTurn) {
        self.init(nodes: turn.nodes, compactions: turn.compactions, toolCount: turn.toolCount)
    }
}

// MARK: - Shared per-turn UI (metrics bar + bare flamechart)

/// A live "streaming" chip — a pulsing dot + "live", shared by the rail view's
/// header and the canvas's turn flamechart so the current turn reads the same
/// everywhere.
internal struct TurnLiveBadge: View {
    internal var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Theme.warning)
                .frame(width: 5, height: 5)
            Text("live")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(Theme.warning)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.warning.opacity(0.12), in: Capsule())
    }
}

/// The row of metric chips for one turn — duration, tools, thoughts, subagents,
/// tokens/cost, compactions, errors. A chip is hidden when its value is
/// zero/unknown rather than showing a fake "0". Shared by the rail view and the
/// canvas turn flamechart. Shows a leading live badge when `isLive`.
private struct TurnMetricsBar: View {
    let metrics: TurnMetrics
    var isLive: Bool = false
    var toolsOnly: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            if isLive { TurnLiveBadge() }
            if let dur = metrics.duration {
                chip("timer", DurationFormatter.short(dur), Theme.secondary)
            }
            chip("wrench.and.screwdriver", "\(metrics.toolCount) tools", Theme.secondary)
            if metrics.reasoningCount > 0 {
                chip("diamond.fill", "\(metrics.reasoningCount) thoughts", Theme.graphReasoning)
            }
            if metrics.subagentCount > 0 {
                chip("brain", "\(metrics.subagentCount) subagents", Theme.agentAccent)
            }
            if let tokens = metrics.totalTokens {
                chip("number.circle", "\(tokens) tok", Theme.secondary)
            }
            if let cost = metrics.totalCostUSD {
                chip("dollarsign.circle", String(format: "$%.4f", cost), Theme.secondary)
            }
            if metrics.compactionCount > 0 {
                chip("arrow.triangle.2.circlepath.circle", "\(metrics.compactionCount) compacted", Theme.graphCompaction)
            }
            if metrics.errorCount > 0 {
                chip("xmark.circle.fill", "\(metrics.errorCount) errors", .red)
            }
            if toolsOnly {
                chip("square.dashed", "tools only", Theme.tertiary)
            }
            Spacer()
        }
    }

    private func chip(_ icon: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9))
            Text(text)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.10), in: Capsule())
    }
}

/// One turn as a **shape**: a slim metrics chip row over the turn's flamechart —
/// no turn rail. This is what the canvas shows for the turn its own pager is on,
/// so the turn is tracked in exactly one place (the canvas) instead of being
/// re-tracked by a rail wrapped around the graph. `onExpand`, when provided,
/// surfaces the flamechart's expand affordance (the host takes it fullscreen).
internal struct TurnFlamechartView: View {
    internal let engine: ThoughtGraphLayoutEngine
    internal let nodes: [ThoughtGraphNode]
    internal let compactions: [CompactionMarker]
    internal let isStreaming: Bool
    internal var isThinking: Bool = false
    internal let selection: Binding<String?>?
    internal var onJumpToTool: ((String) -> Void)?
    internal var onExpand: (() -> Void)?

    internal var body: some View {
        VStack(spacing: 0) {
            TurnMetricsBar(
                metrics: TurnMetrics(nodes: nodes, compactions: compactions),
                isLive: isStreaming
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Theme.surface.opacity(0.5))

            Divider().overlay(Theme.border)

            ThoughtGraphView(
                engine: engine,
                nodes: nodes,
                compactions: compactions,
                isStreaming: isStreaming,
                isThinking: isThinking,
                usageSummary: nil,
                selection: selection,
                onJumpToTool: onJumpToTool,
                onExpand: onExpand
            )
        }
    }
}

// MARK: - Session thought graph

/// The per-session Agent Thought Graph, as a **turn view**: a session is an
/// ensemble of per-turn flamecharts, and you page through them.
///
/// - A left **rail** lists every turn (prompt, tool count, live badge).
/// - Selecting a turn shows a consolidated **metrics bar** (duration, tools,
///   thoughts, subagents, tokens/cost, compactions, errors) — the turn at a
///   glance — over the turn's **flamechart**, which is the main surface.
/// - The flamechart fits its box and grows in place while streaming; it can be
///   expanded to true fullscreen.
///
/// This replaces the earlier free-form multi-panel dashboard (drag/resize/add
/// panel), which buried the per-turn story under chrome. The flamechart still
/// owns the only 30 Hz redraw timer, so there's exactly one live graph at a time.
internal struct SessionThoughtGraphView: View {
    internal let turns: [SessionTurn]
    /// The local reasoning model is summarizing right now (heartbeat).
    internal var isThinking: Bool = false
    /// The session is streaming — the last turn is the live "Current turn", so
    /// its flamechart grows in real time.
    internal var isStreaming: Bool = false
    /// Newest turn is selected by default (most recent activity).
    @State private var selectedTurnID: UUID?
    /// Selection shared between the flamechart (when) and its detail panel.
    @State private var selectedNodeID: String?
    /// True while the flamechart is presented true-fullscreen (whole view).
    @State private var isFlamechartFullscreen = false
    /// The one flamechart engine, owned here — never one-per-panel (the
    /// anti-beachball rule: exactly one 30 Hz redraw timer).
    @StateObject private var engine = ThoughtGraphLayoutEngine()

    internal var onJumpToTool: ((String) -> Void)?
    internal var compactActivity = false
    internal var liveTurnID: UUID?

    private var selectedTurn: SessionTurn? {
        turns.first { $0.id == selectedTurnID } ?? turns.last
    }

    /// Whether the selected turn is the live one (last turn while streaming) —
    /// gates the flamechart's growing right edge and the thinking heartbeat.
    private var selectedTurnIsLive: Bool {
        isLive(turnID: selectedTurn?.id)
    }

    private func isLive(turnID: UUID?) -> Bool {
        if compactActivity, let turnID,
           turns.first(where: { $0.id == turnID })?.nodes.contains(where: { $0.isAgent && !$0.isComplete }) == true {
            return true
        }
        guard isStreaming, let turnID else { return false }
        return turnID == (liveTurnID ?? turns.last?.id)
    }

    internal var body: some View {
        if turns.isEmpty {
            emptyState
        } else if compactActivity {
            VStack(spacing: 0) {
                if turns.count > 1 { compactTurnPicker }
                turnDetail
            }
            .onChange(of: selectedTurn?.id) { _, _ in selectedNodeID = nil }
        } else {
            HStack(spacing: 0) {
                turnRail
                    .frame(width: 200)
                Divider().overlay(Theme.border)
                turnDetail
            }
            .onAppear { if selectedTurnID == nil { selectedTurnID = turns.last?.id } }
            // Clear cross-highlight when switching turns (ids don't carry over).
            .onChange(of: selectedTurnID) { _, _ in selectedNodeID = nil }
            // True-fullscreen flamechart: covers the whole view, close returns.
            .overlay {
                if isFlamechartFullscreen, let turn = selectedTurn {
                    fullscreenFlamechart(turn: turn)
                        .transition(.opacity)
                }
            }
        }
    }

    private var compactTurnPicker: some View {
        Menu {
            Button("Latest activity") { selectedTurnID = nil }
            ForEach(turns.reversed()) { turn in
                Button("Turn \(turn.index): \(turn.title)") { selectedTurnID = turn.id }
            }
        } label: {
            Label("Choose turn", systemImage: "list.bullet")
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 14)
    }

    // MARK: - Turn detail (metrics bar + flamechart)

    private var turnDetail: some View {
        VStack(spacing: 0) {
            if let turn = selectedTurn {
                metricsBar(for: turn)
                Divider().overlay(Theme.border)
                flamechart(for: turn, onExpand: compactActivity ? nil : {
                    withAnimation(.easeInOut(duration: 0.2)) { isFlamechartFullscreen = true }
                })
                // Re-seed the flamechart engine when the turn changes.
                .id(turn.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The turn's flamechart — the main surface. Fits its box and grows in
    /// place; `onExpand` (when provided) shows the expand affordance.
    private func flamechart(for turn: SessionTurn, onExpand: (() -> Void)?) -> some View {
        ThoughtGraphView(
            engine: engine,
            nodes: turn.nodes,
            compactions: turn.compactions,
            isStreaming: selectedTurnIsLive,
            isThinking: isThinking && selectedTurnIsLive,
            usageSummary: nil,
            selection: $selectedNodeID,
            onJumpToTool: onJumpToTool,
            onExpand: onExpand
        )
    }

    // MARK: - Metrics bar

    /// The consolidated per-turn header: turn number + prompt, then a row of
    /// metric chips. Everything is derived from the turn's nodes — a chip is
    /// hidden when its value is zero/unknown rather than showing a fake "0".
    private func metricsBar(for turn: SessionTurn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Turn \(turn.index)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospaced()
                    .foregroundStyle(Theme.accent)
                if selectedTurnIsLive {
                    TurnLiveBadge()
                }
                Text(turn.title)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                Spacer()
            }

            TurnMetricsBar(metrics: TurnMetrics(turn: turn), toolsOnly: turn.toolsOnly)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface.opacity(0.5))
    }

    // MARK: - Fullscreen flamechart

    /// True-fullscreen flamechart: fills the whole session-graph view, opaque
    /// background, with a close button. No expand affordance here (already
    /// expanded). Its own engine instance so it doesn't fight the inline one's
    /// camera/layout state.
    @StateObject private var fullscreenEngine = ThoughtGraphLayoutEngine()

    private func fullscreenFlamechart(turn: SessionTurn) -> some View {
        ZStack(alignment: .topLeading) {
            Theme.background.ignoresSafeArea()
            ThoughtGraphView(
                engine: fullscreenEngine,
                nodes: turn.nodes,
                compactions: turn.compactions,
                isStreaming: selectedTurnIsLive,
                isThinking: isThinking && selectedTurnIsLive,
                usageSummary: nil,
                selection: $selectedNodeID,
                onJumpToTool: onJumpToTool
            )
            .id(turn.id)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isFlamechartFullscreen = false }
            } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 30, height: 30)
                    .background(Theme.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Exit fullscreen (Esc)")
            .keyboardShortcut(.cancelAction)
            .padding(.top, 64)
            .padding(.leading, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Esc collapses the inner fullscreen flamechart first (it's the topmost
        // overlay), returning to the rail view rather than closing everything.
        #if os(macOS)
        .onExitCommand { withAnimation(.easeInOut(duration: 0.2)) { isFlamechartFullscreen = false } }
        #endif
    }

    // MARK: - Turn rail

    private var turnRail: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(turns) { turn in
                    turnRow(turn)
                }
            }
            .padding(10)
        }
        .background(Theme.surface.opacity(0.4))
    }

    private func turnRow(_ turn: SessionTurn) -> some View {
        let isSelected = turn.id == (selectedTurn?.id)
        let isLive = isLive(turnID: turn.id)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Turn \(turn.index)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .monospaced()
                    .foregroundStyle(isSelected ? Theme.accent : Theme.primary)
                if isLive {
                    Circle()
                        .fill(Theme.warning)
                        .frame(width: 5, height: 5)
                        .help("Current turn — streaming now")
                }
                Spacer()
                Text("\(turn.toolCount)")
                    .font(.system(size: 9, design: .monospaced))
                    .monospaced()
                    .foregroundStyle(Theme.tertiary)
                if turn.toolsOnly {
                    Image(systemName: "square.dashed")
                        .font(.system(size: 8))
                        .foregroundStyle(Theme.tertiary)
                        .help("Tool calls only — full depth wasn't recorded for this turn")
                }
            }
            Text(turn.title)
                .font(.caption2)
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Theme.accent.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
        .onTapGesture { selectedTurnID = turn.id }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 36))
                .foregroundStyle(Theme.tertiary)
            Text("No activity in this session")
                .font(.headline)
                .foregroundStyle(Theme.secondary)
            Text("Tool calls and subagent activity appear here once the agent works a turn.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
