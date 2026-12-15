// swiftlint:disable file_length type_body_length
// Legacy giant — split tracked as debt; do not add to this file.
import SwiftUI

#if os(macOS)
import AppKit
#endif

// MARK: - ThoughtGraphView

/// Interactive time-plot ("flamechart") of the live agent react loop.
///
/// The graph reads as a timeline: horizontal position is WHEN a step happened,
/// bar width is HOW LONG it took, and each actor (the main loop + every spawned
/// subagent) owns its own horizontal lane, stacked top→down by spawn order.
///
/// ## Architecture
/// - **Layout**: `ThoughtGraphLayoutEngine` (time on x, lanes on y, width ∝
///   duration). See that file for the scale.
/// - **Rendering**: bars are drawn directly in a SwiftUI `Canvas` (rounded
///   rects + inline labels) — no per-node image snapshots. Reasoning beats are
///   durationless diamonds. Running bars grow rightward to "now" each frame.
/// - **Motion**: a 30 Hz tick advances the clock so running bars extend and
///   pulse; new bars fade in; the follow-cam tails the newest activity
///   horizontally while streaming until the user pans.
/// - **Camera**: pan + zoom; macOS `GraphMouseInterceptor`, iOS drag + pinch.
internal struct ThoughtGraphView: View {

    // MARK: - Observed State

    @ObservedObject internal var engine: ThoughtGraphLayoutEngine

    /// All nodes currently in the graph — changed externally as new
    /// tool/reasoning/subagent events arrive.
    internal let nodes: [ThoughtGraphNode]

    /// Context-compaction folds for this turn, drawn as full-height rules
    /// across the flamechart at the moment each fold happened.
    internal let compactions: [CompactionMarker]

    /// Whether the conversation turn is still streaming.
    internal let isStreaming: Bool

    /// Whether the local reasoning model is actively summarizing right now —
    /// drives the "thinking…" heartbeat in the header.
    internal let isThinking: Bool

    /// Invoked with a tool-call ID when the user taps "Jump to tool in chat".
    internal var onJumpToTool: ((String) -> Void)?

    /// Invoked when the user taps the expand affordance — the host takes the
    /// graph true-fullscreen. nil hides the expand button (e.g. when already
    /// presented fullscreen).
    internal var onExpand: (() -> Void)?

    /// Live cost/token rollup for the current turn. nil hides the chip.
    internal var usageSummary: String?

    /// Optional shared selection — when provided (e.g. the file-tree pane
    /// cross-highlights with the graph), selection reads/writes route through
    /// it; when nil the graph owns selection in its own @State.
    private let externalSelection: Binding<String?>?

    // MARK: - Derived Node Data (computed once per view update)

    private let nodeIndex: [String: ThoughtGraphNode]
    private let runningCount: Int
    /// Deterministically-detected external entities >1 bar touches (K8s pods,
    /// URLs, hosts…), drawn as shapes with edges to their bars.
    private let sharedEntities: [SharedEntity]
    /// Reasoning-beat ↔ tool-call concept links (shared salient token), drawn
    /// as faint edges connecting the thinking to the tools it's about.
    private let conceptLinks: [ConceptLink]

    internal init(
        engine: ThoughtGraphLayoutEngine,
        nodes: [ThoughtGraphNode],
        compactions: [CompactionMarker] = [],
        isStreaming: Bool,
        isThinking: Bool = false,
        usageSummary: String? = nil,
        selection: Binding<String?>? = nil,
        onJumpToTool: ((String) -> Void)? = nil,
        onExpand: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.nodes = nodes
        self.compactions = compactions
        self.isStreaming = isStreaming
        self.isThinking = isThinking
        self.usageSummary = usageSummary
        self.externalSelection = selection
        self.onJumpToTool = onJumpToTool
        self.onExpand = onExpand
        self.nodeIndex = Dictionary(
            nodes.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        self.runningCount = nodes.filter { $0.status == .running }.count
        self.sharedEntities = SharedEntityExtractor.extract(from: nodes)
        self.conceptLinks = ConceptLinker.link(nodes: nodes)
    }

    // MARK: - Local State

    @State private var panOffset: CGSize = .zero
    /// Horizontal scale — the TIME axis. Fits the whole turn's duration into the
    /// viewport width (a long turn compresses to fit; it never scrolls sideways).
    @State private var zoom: CGFloat = 1.0
    /// Vertical scale — the LANE axis, fit INDEPENDENTLY of `zoom`. Lanes fill the
    /// viewport height and rescale as lanes are added, exactly mirroring how the
    /// time axis fills the width. Without this the graph used one uniform scale,
    /// so a wide turn with few lanes shrank to a thin band with dead space above
    /// and below. Kept separate so bars grow thick to fill height when there are
    /// few of them, and pack tighter as more arrive.
    @State private var zoomY: CGFloat = 1.0
    @State private var internalSelectedNodeID: String?

    /// Selection proxy: the shared binding when present, else internal state.
    private var selectedNodeID: String? {
        get { externalSelection?.wrappedValue ?? internalSelectedNodeID }
        nonmutating set {
            if let externalSelection { externalSelection.wrappedValue = newValue }
            else { internalSelectedNodeID = newValue }
        }
    }
    @State private var hoveredNodeID: String?
    @State private var collapsedAgentIDs: Set<String> = []

    /// Set once we've framed the graph to fit, so we don't re-fit (and fight
    /// the user's manual zoom/pan) on every layout pass. Reset when the graph
    /// identity changes (a different turn/session loads).
    @State private var hasFitted: Bool = false

    /// Whether the color legend is expanded. Defaults collapsed: the legend is a
    /// one-time "what do the colors mean" reference, not something you watch —
    /// so the graph opens as just the growing shape, and the legend is a tap
    /// away. Persisted app-wide so it reopens the way it was left.
    @AppStorage("thoughtGraphLegendExpanded") private var legendExpanded = false

    /// True once the user manually zooms/pans — suppresses auto-refit so we
    /// never yank the camera out from under them.
    @State private var hasUserAdjustedCamera: Bool = false

    // ── Motion state (advanced by the 30Hz tick) ──
    @State private var nodeAppearTimes: [String: TimeInterval] = [:]
    @State private var now: TimeInterval = Date.now.timeIntervalSinceReferenceDate

    // ── Mouse interaction (macOS) ──
    #if os(macOS)
    @State private var mouseState = MouseState.idle
    @State private var dragStartPan: CGSize = .zero
    @State private var dragStartPoint: CGPoint = .zero
    private enum MouseState { case idle, deciding, panning }
    #endif

    // ── Pinch (iOS / shared) ──
    @State private var lastPinchScale: CGFloat = 1.0

    // ── Canvas size (set once from GeometryReader) ──
    @State private var canvasSize: CGSize = .zero

    // MARK: - Constants

    private static let appearDuration: TimeInterval = 0.3
    /// Screen-space origin of world (0,0) under FULL chrome: room for the
    /// header + time axis on top, and lane titles on the left.
    private static let fullTopMargin: CGFloat = 96
    private static let fullLeftMargin: CGFloat = 118
    /// Widget chrome has no header bar — just the time ruler on top and a
    /// slim gutter on the left, so the plot actually fills the small box
    /// instead of leaving an empty quadrant where the big margins were.
    private static let widgetTopMargin: CGFloat = 22
    private static let widgetLeftMargin: CGFloat = 8
    /// Below this zoom, bar labels are dropped (bars stay, just quieter).
    private static let labelZoomThreshold: CGFloat = 0.5
    /// While following, keep the newest activity this far across the viewport.
    private static let followAnchorX: CGFloat = 0.72
    /// Zoom range. The lower bound is intentionally tiny so `fitToView` can
    /// frame a long turn onto ONE screen — a wide flamechart must compress to
    /// fit, never force horizontal panning to traverse it. Manual zoom shares
    /// the same range so the user can always zoom back out to the fitted whole.
    private static let minZoom: CGFloat = 0.05
    private static let maxZoom: CGFloat = 4.0
    /// Upper bound for the independent vertical (lane) scale. Larger than
    /// `maxZoom` because a turn with a single lane must be able to grow that one
    /// lane tall enough to fill the whole viewport height — the time axis never
    /// needs to zoom that far, but the lane axis does when there are few lanes.
    private static let maxZoomY: CGFloat = 24.0

    // MARK: - Chrome level (widget vs fullscreen)

    /// A surface that can be EXPANDED (`onExpand != nil`) is a pre-expansion
    /// WIDGET: compact margins, no header bar, no zoom controls — the host
    /// already shows the turn's metrics, and the graph simply fills its box.
    /// A fullscreen surface (`onExpand == nil`, already expanded) gets the
    /// full chrome: header bar, zoom controls, hover previews.
    private var isWidget: Bool { onExpand != nil }

    private var topMargin: CGFloat { isWidget ? Self.widgetTopMargin : Self.fullTopMargin }
    private var leftMargin: CGFloat { isWidget ? Self.widgetLeftMargin : Self.fullLeftMargin }

    // MARK: - Visible Nodes

    /// Nodes after collapse filtering — what actually lays out. Reasoning beats
    /// always render (the thoughts are the point of the graph); only collapsed
    /// subagent loops are hidden.
    private var visibleNodes: [ThoughtGraphNode] {
        nodes.filter { node in
            if let owner = node.ownerAgentID, collapsedAgentIDs.contains(owner) { return false }
            return true
        }
    }

    /// Loop-step counts per agent, for collapsed badges and the detail panel.
    private var stepCountByAgentID: [String: Int] {
        nodes.reduce(into: [:]) { counts, node in
            if let owner = node.ownerAgentID { counts[owner, default: 0] += 1 }
        }
    }

    /// Layout trigger key — the complete geometry input, so timing, role,
    /// ownership and parent updates invalidate layout even at the same count.
    private var layoutKey: [ThoughtGraphNode] { visibleNodes.map(\.layoutInput) }

    // MARK: - Body

    internal var body: some View {
        GeometryReader { _ in
            HStack(spacing: 0) {
                ZStack {
                    Theme.background
                        .ignoresSafeArea()

                    graphCanvas

                    if visibleNodes.isEmpty {
                        emptyState
                    }

                    #if os(macOS)
                    GraphMouseInterceptor(
                        onMouseDown: { pt in handleMouseDown(at: pt) },
                        onMouseDragged: { pt in handleMouseDragged(to: pt) },
                        onMouseUp: { pt in handleMouseUp(at: pt) },
                        // Scroll wheel disabled: the graph fits its panel by
                        // default. Double-tap reframes; zoom controls zoom.
                        // Two-finger scroll would fight the fit-to-window model
                        // (the graph expands to fill whatever window it's in).
                        onScrollWheel: nil,
                        onMouseMoved: { pt in
                            if mouseState == .idle {
                                hoveredNodeID = hitTest(point: pt)
                            }
                        },
                        onMouseExited: {
                            hoveredNodeID = nil
                        }
                    )
                    #endif
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // ── Detail popover (right panel) ──
                if let selID = selectedNodeID,
                   let node = nodeIndex[selID] {
                    detailPopover(node: node)
                        .frame(width: 280)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .background(Theme.background)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        // ── iOS gestures ──
        #if !os(macOS)
        .gesture(iosDragGesture)
        .gesture(
            MagnificationGesture()
                .onChanged { value in
                    // Pinch-zoom is fullscreen chrome — a pre-expansion widget
                    // fits itself, so a pinch here does nothing.
                    guard !isWidget else { return }
                    let targetZoom = lastPinchScale * value
                    let clamped = max(Self.minZoom, min(Self.maxZoom, targetZoom))
                    let oldZoom = zoom
                    guard abs(clamped - oldZoom) > 0.001 else { return }
                    let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                    zoomAtPoint(factor: clamped / oldZoom, around: c)
                }
                .onEnded { _ in
                    lastPinchScale = zoom
                }
        )
        #endif

        // ── Header overlay (fullscreen chrome only — a pre-expansion widget
        // leaves the metrics to its host) ──
        .overlay(alignment: .top) {
            if !isWidget { headerBar }
        }

        // ── Controls overlay (fullscreen only — a widget just fills its box;
        // zooming a fitted widget has no merit) ──
        .overlay(alignment: .bottomTrailing) {
            if !isWidget { zoomControls }
        }

        // ── Hover preview (fullscreen, macOS): peek a node's status/context
        // on hover instead of committing a click ──
        #if os(macOS)
        .overlay(alignment: .topTrailing) {
            if !isWidget, selectedNodeID == nil,
               let hoverID = hoveredNodeID, let node = nodeIndex[hoverID] {
                hoverPreview(node: node)
            }
        }
        #endif

        // ── Expand affordance (top-trailing, clear of the header chrome) ──
        .overlay(alignment: .topTrailing) {
            if let onExpand {
                expandButton(action: onExpand)
            }
        }

        // ── Fit pill (re-engage auto-fit after the user pans/zooms) ──
        .overlay(alignment: .bottomLeading) {
            if hasUserAdjustedCamera && isStreaming {
                followPill
            }
        }

        // Hover changes fade the preview card (and the bar's hover stroke).
        .animation(.easeOut(duration: 0.12), value: hoveredNodeID)

        // ── Double-tap reset (macOS) ──
        #if os(macOS)
        .onTapGesture(count: 2) {
            // Double-tap reframes the whole graph — the quick global overview.
            hasUserAdjustedCamera = false
            fitToView(animated: true)
        }
        #endif

        .onAppear {
            engine.layout(nodes: visibleNodes, now: Date())
            seedAppearTimes(animated: false)
            fitIfNeeded(animated: false)
        }
        .onChange(of: layoutKey) { _, _ in
            engine.layout(nodes: visibleNodes, now: Date())
            seedAppearTimes(animated: true)
            // Layout changed (new nodes, filter toggle, collapse) — reframe
            // unless the user has taken manual control of the camera.
            if !hasUserAdjustedCamera { hasFitted = false }
            fitIfNeeded(animated: true)
        }
        // When the graph panel opens (or a turn is selected) it may have zero
        // nodes initially, then nodes arrive. Re-fit once nodes land so the
        // graph fills its panel rather than sitting at an arbitrary zoom.
        .onChange(of: nodes.count) { old, new in
            guard new > 0, !hasUserAdjustedCamera else { return }
            hasFitted = false
            fitIfNeeded(animated: old == 0)
        }
        // When a turn ENDS (streaming true→false) the running bars stop growing
        // and settle to their final widths — but the node count doesn't change,
        // so neither `layoutKey` nor `nodes.count` fires, and `advanceMotion`'s
        // live re-fit is gated on `isStreaming` and just stopped. Without this
        // the graph keeps whatever zoom the last live frame left, so a long
        // settled turn overflows its box: the widget shows only the metrics
        // chips (flamechart scrolled off) and expand runs off-screen. Reframe
        // the whole settled turn here so it's always contained start→finish.
        .onChange(of: isStreaming) { _, nowStreaming in
            guard !nowStreaming, !hasUserAdjustedCamera else { return }
            engine.layout(nodes: visibleNodes, now: Date())
            hasFitted = false
            fitToView(animated: true)
        }

        // ── 30Hz motion tick: grow running bars, pulse, follow-cam ──
        .onReceive(
            Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()
        ) { tick in
            advanceMotion(to: tick.timeIntervalSinceReferenceDate)
        }
    }

    // MARK: - Motion

    /// Register appear times for newly-seen nodes so they fade in.
    private func seedAppearTimes(animated: Bool) {
        let t = Date.now.timeIntervalSinceReferenceDate
        for layout in engine.layouts where nodeAppearTimes[layout.nodeID] == nil {
            nodeAppearTimes[layout.nodeID] = animated ? t : t - Self.appearDuration
        }
    }

    /// One 30Hz frame: advance the clock (running bars grow + pulse) and keep
    /// the WHOLE graph framed as it grows — the graph fills its box instead of
    /// scrolling off the right edge, so you never have to pan to follow live
    /// activity. Manual zoom/pan opts out (hasUserAdjustedCamera).
    private func advanceMotion(to t: TimeInterval) {
        let appearing = nodeAppearTimes.values.contains { t - $0 < Self.appearDuration }
        // Running bars are recomputed from `now` at draw time, so we only need
        // frames while something is live or animating in.
        let needsFrame = runningCount > 0 || appearing
        guard needsFrame else { return }
        now = t

        // Re-fit continuously while anything is growing so the turn always
        // fills the panel width. Gated on the frames THIS function decided to
        // produce (`needsFrame` above), NOT on the host's `isStreaming` flag:
        // running bars grow toward `now` at draw time regardless of what the
        // host believes, so any wiring mismatch — the canvas's Turns mode
        // passed `isStreaming: false` for the live turn — meant growth without
        // refit, and the flamechart crawled off the widget's right edge
        // instead of shrinking to fit ("I need to see it fill in the box and
        // shrink with it while fitting"). Cheap: pure arithmetic on the
        // laid-out bounds, no relayout. Skipped once the user takes manual
        // control of the camera.
        guard !hasUserAdjustedCamera, canvasSize.width > 0 else { return }
        fitToView(animated: false)
    }

    /// The graph's used width RIGHT NOW, including running bars that have grown
    /// past their laid-out width toward the live clock. Fitting to this (rather
    /// than the settled `engine.totalSize.width`) keeps the live edge on-screen
    /// as a bar extends, so the graph compresses to fit instead of overflowing.
    private func liveContentWidth() -> CGFloat {
        let nowDate = Date()
        let liveMax = engine.layouts.map { layout -> Double in
            guard let node = nodeIndex[layout.nodeID] else { return layout.x + layout.width }
            return layout.x + engine.liveWidth(for: node, laidOut: layout.width, now: nowDate)
        }.max() ?? 0
        return max(engine.totalSize.width, CGFloat(liveMax))
    }

    // MARK: - World → Screen Projection

    /// Project a world x (time axis) to a screen x. The time axis uses `zoom`.
    private func screenX(_ worldX: CGFloat) -> CGFloat {
        worldX * zoom + leftMargin + panOffset.width
    }

    /// Project a world y (lane axis) to a screen y. The lane axis uses `zoomY`,
    /// which fits height independently of the time axis so lanes fill the box.
    private func screenY(_ worldY: CGFloat) -> CGFloat {
        worldY * zoomY + topMargin + panOffset.height
    }

    /// Project a world point to screen space (x through the time scale, y through
    /// the independent lane scale).
    private func screenPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: screenX(p.x), y: screenY(p.y))
    }

    // MARK: - Graph Canvas

    @ViewBuilder
    private var graphCanvas: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let selectedID = selectedNodeID
                let pulse = 0.7 + 0.3 * sin(now * (2 * .pi / 1.2))
                let lineage = lineageIDs(for: selectedID)
                let showLabels = zoom >= Self.labelZoomThreshold
                let nowDate = Date()

                // ── 0. Time axis (screen space, top) ──
                drawTimeAxis(context: context, size: size)

                // Pristine screen-space context for overlays that must NOT
                // scale with zoom — reasoning labels stay legible even when a
                // long turn is fitted to one screen at a tiny zoom, where
                // world-space text would shrink to nothing.
                let screenContext = context

                // Everything below is drawn directly in SCREEN space via the
                // `screenX`/`screenY` projection, which scales the x (time) and
                // y (lane) axes INDEPENDENTLY. Doing the projection per-point (as
                // opposed to a single scaled `GraphicsContext`) is what lets bar
                // heights fill the viewport while fonts, stroke widths, corner
                // radii, and diamonds stay a fixed size instead of stretching.

                // ── 1. Lane bands (height fills viewport) + titles (fixed) ──
                drawLanes(context: screenContext, showLabels: showLabels)

                // ── 2. Spawn edges (screen space, projected per-axis) ──
                for edge in engine.edges {
                    drawSpawnEdge(edge, context: screenContext, lineage: lineage, selectedID: selectedID)
                }

                // ── 2b. Concept links (reasoning ↔ tools, under the bars) ──
                drawConceptLinks(context: screenContext, selectedID: selectedID)

                // ── 3. Bars (rects fill height) + labels/diamonds (fixed size) ──
                for layout in engine.layouts {
                    guard let node = nodeIndex[layout.nodeID] else { continue }
                    drawBar(
                        node: node, layout: layout, context: screenContext,
                        pulse: pulse, showLabel: showLabels,
                        lineage: lineage, selectedID: selectedID, now: nowDate
                    )
                }

                // ── 4. Shared-entity shapes + edges (deterministic overlay) ──
                drawSharedEntities(context: screenContext, selectedID: selectedID)

                // ── 5. Context-compaction folds (screen space, full height) ──
                drawCompactionFolds(context: screenContext, size: size)

                // ── 6. Reasoning-beat labels (screen space, fixed size) ──
                drawReasoningLabels(context: screenContext, size: size, selectedID: selectedID)
            }
            .onAppear { canvasSize = geo.size; fitIfNeeded(animated: false) }
            .onChange(of: geo.size) { _, newSize in
                canvasSize = newSize
                // Re-fit on every size change unless the user has taken manual
                // control of the camera — this keeps the graph filling its panel
                // on window resize without fighting a user-chosen zoom/pan.
                if !hasUserAdjustedCamera { hasFitted = false }
                fitIfNeeded(animated: false)
            }
        }
    }

    // MARK: - Canvas Draw Helpers

    /// Elapsed-time ruler across the top: faint vertical gridlines + "Ns"
    /// labels at nice intervals, positioned by the same time→x scale as bars.
    private func drawTimeAxis(context: GraphicsContext, size: CGSize) {
        let pps = ThoughtGraphLayoutEngine.pixelsPerSecond * zoom
        guard pps > 0 else { return }

        // Pick a tick interval that keeps labels ~70pt apart on screen.
        let candidates: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let interval = candidates.first { $0 * pps >= 70 } ?? 600

        let originX = leftMargin + panOffset.width
            + ThoughtGraphLayoutEngine.leftGutter * zoom
        var second = 0.0
        var gridlines = Path()
        while true {
            let x = originX + second * pps
            if x > size.width { break }
            if x >= leftMargin - 1 {
                gridlines.move(to: CGPoint(x: x, y: topMargin - 8))
                gridlines.addLine(to: CGPoint(x: x, y: size.height))
                context.draw(
                    Text(tickLabel(second))
                        .font(.system(size: 9, design: .monospaced))
                        .monospaced()
                        .foregroundColor(Theme.tertiary),
                    at: CGPoint(x: x + 3, y: topMargin - 14),
                    anchor: .leading
                )
            }
            second += interval
        }
        context.stroke(gridlines, with: .color(Theme.primary.opacity(0.05)), lineWidth: 1)
    }

    private func tickLabel(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(seconds))s" }
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return s == 0 ? "\(m)m" : "\(m)m\(s)s"
    }

    /// Full-width horizontal band behind each lane, tinted by actor, with the
    /// lane title pinned at the left. Bands are drawn in SCREEN space (rather
    /// than the zoom-scaled world) so their height tracks the independent
    /// vertical scale `zoomY` — growing to fill the viewport when there are few
    /// lanes — while the corner radius and title font stay fixed instead of
    /// stretching into ovals/tall text under the asymmetric scale.
    private func drawLanes(context: GraphicsContext, showLabels: Bool) {
        let screen = context
        let totalWidth = engine.totalSize.width

        for lane in engine.lanes {
            // Band height is the lane's packed height (grows with parallel
            // sub-rows), not a fixed constant — projected through `zoomY`.
            let minXWorld = -ThoughtGraphLayoutEngine.leftGutter
            let rect = CGRect(
                x: screenX(minXWorld),
                y: screenY(lane.y - lane.height / 2),
                width: totalWidth * zoom,
                height: lane.height * zoomY
            )
            let band = Path(roundedRect: rect, cornerRadius: 10)
            let tint = lane.isAgent ? Theme.agentAccent : Theme.accent
            screen.fill(band, with: .color(tint.opacity(lane.isAgent ? 0.05 : 0.035)))

            guard showLabels else { continue }
            screen.draw(
                Text(lane.title)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .monospaced()
                    .foregroundColor(tint.opacity(0.8)),
                at: CGPoint(x: rect.minX + 6, y: rect.minY + 9),
                anchor: .leading
            )
        }
    }

    /// A spawn edge: the delegating tool bar's right edge arcing down into the
    /// subagent lane's first bar.
    private func drawSpawnEdge(
        _ edge: ThoughtGraphEdge,
        context: GraphicsContext,
        lineage: Set<String>?,
        selectedID: String?
    ) {
        guard let pts = engine.edgeControlPoints(from: edge.from, to: edge.to) else { return }
        // Screen space (fixed stroke width; endpoints projected per-axis) so the
        // edge tracks the bars without its line thickness stretching vertically.
        var path = Path()
        path.move(to: screenPoint(pts.start))
        path.addQuadCurve(to: screenPoint(pts.end), control: screenPoint(pts.control))

        let onLineage: Bool
        if let lineage {
            onLineage = lineage.contains(edge.from) && lineage.contains(edge.to)
        } else {
            onLineage = true
        }
        let opacity: CGFloat = onLineage ? (selectedID == nil ? 0.5 : 0.8) : 0.08
        context.stroke(
            path,
            with: .color(Theme.agentAccent.opacity(opacity)),
            style: StrokeStyle(lineWidth: 2, lineCap: .round)
        )
    }

    /// One node: a duration bar (tool/agent) or a diamond marker (reasoning).
    ///
    /// Drawn in SCREEN space (via `screenX`/`screenY`) rather than the scaled
    /// world context: the bar's WIDTH follows the time scale (`zoom`) and its
    /// HEIGHT follows the independent lane scale (`zoomY`), so bars grow thick to
    /// fill the viewport when there are few lanes and pack tighter as more
    /// arrive — but the corner radius, stroke widths, label font, and reasoning
    /// diamond stay a fixed size instead of stretching into ovals/tall glyphs
    /// under the asymmetric scale.
    private func drawBar(
        node: ThoughtGraphNode,
        layout: ThoughtGraphLayout,
        context: GraphicsContext,
        pulse: Double,
        showLabel: Bool,
        lineage: Set<String>?,
        selectedID: String?,
        now: Date
    ) {
        let screen = context
        let onLineage = lineage?.contains(node.id) ?? true
        let born = nodeAppearTimes[node.id] ?? self.now
        let appear = min(1, max(0, (self.now - born) / Self.appearDuration))

        var ctx = screen
        ctx.opacity = (onLineage ? 1 : 0.2) * appear
        if node.status == .running { ctx.opacity *= pulse }

        let isSelected = selectedID == node.id
        let isHovered = hoveredNodeID == node.id
        let color = node.category.color

        // Reasoning beats: a diamond marker anchoring the moment in time. Fixed
        // size (screen space) so it never stretches; its text label is drawn
        // separately in `drawReasoningLabels`.
        if node.category == .reasoning {
            let s = ThoughtGraphLayoutEngine.markerSize
            let c = CGPoint(x: screenX(layout.x + s / 2), y: screenY(layout.y))
            var diamond = Path()
            diamond.move(to: CGPoint(x: c.x, y: c.y - s / 2))
            diamond.addLine(to: CGPoint(x: c.x + s / 2, y: c.y))
            diamond.addLine(to: CGPoint(x: c.x, y: c.y + s / 2))
            diamond.addLine(to: CGPoint(x: c.x - s / 2, y: c.y))
            diamond.closeSubpath()
            ctx.fill(diamond, with: .color(color.opacity(0.9)))
            if isSelected || isHovered {
                ctx.stroke(diamond, with: .color(Theme.primary.opacity(0.9)), lineWidth: 1.5)
            }
            return
        }

        let width = engine.liveWidth(for: node, laidOut: layout.width, now: now)
        let h = ThoughtGraphLayoutEngine.barHeight
        // Width tracks the time scale, height tracks the lane scale.
        let rect = CGRect(
            x: screenX(layout.x),
            y: screenY(layout.y - h / 2),
            width: max(width * zoom, ThoughtGraphLayoutEngine.minBarWidth),
            height: h * zoomY
        )
        let shape = Path(roundedRect: rect, cornerRadius: 6)

        // Fill: agents get a stronger tint; running bars a subtle sheen.
        ctx.fill(shape, with: .color(color.opacity(node.isAgent ? 0.9 : 0.72)))
        if node.isAgent {
            ctx.stroke(shape, with: .color(Theme.agentAccent), lineWidth: 1)
        }

        // Status affordances.
        if node.status == .error {
            ctx.stroke(shape, with: .color(.red), lineWidth: 2)
        }
        if isSelected {
            ctx.stroke(
                Path(roundedRect: rect.insetBy(dx: -2.5, dy: -2.5), cornerRadius: 8),
                with: .color(Theme.primary.opacity(0.9)), lineWidth: 1.5
            )
        } else if isHovered {
            ctx.stroke(shape, with: .color(Theme.primary.opacity(0.5)), lineWidth: 1)
        }

        // Inline label, clipped to the bar when there's room (screen-space width).
        guard showLabel, rect.width >= 34 else { return }
        let label = node.isAgent ? "◆ \(node.name)" : node.name
        var labelCtx = ctx
        labelCtx.clip(to: shape)
        labelCtx.draw(
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.95)),
            at: CGPoint(x: rect.minX + 6, y: rect.midY),
            anchor: .leading
        )
    }

    /// Context-compaction folds: a full-height vertical rule across every lane
    /// at the moment the agent compacted its context. Drawn in SCREEN space
    /// (fixed width, legible at any zoom) and positioned by the SAME time→x
    /// scale as the time axis — `timeOrigin` + `pixelsPerSecond * zoom` — so a
    /// fold sits under the same tick as the bars it falls between. A compaction
    /// reshapes the whole turn's context, not one actor's step, which is why it
    /// spans all lanes rather than living in a lane like a node.
    ///
    /// Honest by construction: markers come only from real gateway signals (a
    /// live `/compress` or the `usage.compressions` counter delta) — see
    /// `CompactionMarker`. When the turn has no real timestamps (`timeOrigin`
    /// nil, e.g. a history snapshot) a fold can't be placed in time, so it's
    /// skipped rather than faked.
    private func drawCompactionFolds(context: GraphicsContext, size: CGSize) {
        guard !compactions.isEmpty, let t0 = engine.timeOrigin else { return }
        let pps = ThoughtGraphLayoutEngine.pixelsPerSecond * zoom
        let originX = leftMargin + panOffset.width
            + ThoughtGraphLayoutEngine.leftGutter * zoom
        let top = topMargin - 8

        for marker in compactions {
            let x = originX + marker.at.timeIntervalSince(t0) * pps
            // Cull folds off the plot (left of the lane titles or past the edge).
            guard x >= leftMargin - 1, x <= size.width + 1 else { continue }

            var rule = Path()
            rule.move(to: CGPoint(x: x, y: top))
            rule.addLine(to: CGPoint(x: x, y: size.height))

            let color = Theme.graphCompaction
            // A manual /compress is a deliberate user act — draw it solid and a
            // touch bolder than an automatic fold the agent did on its own
            // (dashed, quieter) so the two read as distinct at a glance.
            let solid = marker.trigger == .manual
            context.stroke(
                rule,
                with: .color(color.opacity(solid ? 0.7 : 0.5)),
                style: StrokeStyle(
                    lineWidth: solid ? 1.6 : 1.2,
                    lineCap: .round,
                    dash: solid ? [] : [5, 4]
                )
            )

            // A short tab near the top so the fold reads as a labeled event,
            // not a stray gridline. The "⟳" mirrors the glyph the gateway
            // prints when it compacts. Flip the anchor near the right edge so
            // the label never runs off-screen.
            let label = marker.detail ?? "context compacted"
            let nearRight = x > size.width - 96
            context.draw(
                Text("⟳ \(label)")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(color),
                at: CGPoint(x: nearRight ? x - 4 : x + 4, y: top + 6),
                anchor: nearRight ? .trailing : .leading
            )
        }
    }

    /// Reasoning-beat labels, drawn in SCREEN space (not the zoom-scaled world)
    /// so the gist of each thought stays legible however far the turn is zoomed
    /// out — the whole point of the change: a beat used to be an unreadable
    /// diamond wedged between two bars. The diamond itself is still drawn in
    /// `drawBar` (world space, so it tracks its moment on the time axis); here
    /// we only place the text beside its projected screen position.
    ///
    /// Beats are visited left→right and a label is skipped when it would collide
    /// with the previous one on the same row — so a dense thinking burst reads
    /// as a few legible chips instead of an illegible pile. Selecting/hovering a
    /// beat always draws its label (bypassing the declutter) so you can always
    /// read the one you're pointing at.
    private func drawReasoningLabels(context: GraphicsContext, size: CGSize, selectedID: String?) {
        let s = ThoughtGraphLayoutEngine.markerSize

        // Track the right edge of the last drawn label per row (rounded world-y)
        // so we can skip labels that would overlap the previous one.
        var lastLabelRightByRow: [Int: CGFloat] = [:]
        let approxCharWidth: CGFloat = 5.4   // ~9pt medium

        for layout in engine.reasoningLayouts {
            guard let node = nodeIndex[layout.nodeID], node.category == .reasoning,
                  let label = reasoningLabel(node), !label.isEmpty else { continue }

            let diamondCenterWorldX = layout.x + s / 2
            let labelWorldX = diamondCenterWorldX + s / 2 + 4
            let sx = screenX(labelWorldX)
            let sy = screenY(layout.y)

            // Cull off-screen (above the axis band or beyond the viewport).
            guard sy > topMargin - 10, sy < size.height + 10,
                  sx < size.width else { continue }

            let isSelected = selectedID == node.id
            let isHovered = hoveredNodeID == node.id
            let row = Int((layout.y / ThoughtGraphLayoutEngine.subRowPitch).rounded())
            let estWidth = CGFloat(label.count) * approxCharWidth

            if !isSelected && !isHovered {
                if let lastRight = lastLabelRightByRow[row], sx < lastRight + 6 { continue }
            }
            lastLabelRightByRow[row] = sx + estWidth

            let color = ThoughtGraphLayoutEngine.ToolCategory.reasoning.color
            context.draw(
                Text(label)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(color.opacity(isSelected || isHovered ? 1 : 0.85)),
                at: CGPoint(x: max(sx, leftMargin), y: sy),
                anchor: .leading
            )
        }
    }

    /// Short label for a reasoning beat, drawn beside its diamond. Prefers the
    /// beat's `context` (the extracted decision label), falling back to the
    /// first line of its summary; capped so it stays a glanceable chip.
    private func reasoningLabel(_ node: ThoughtGraphNode) -> String? {
        let raw = node.context ?? node.summary?.components(separatedBy: "\n").first
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text.count > 40 ? String(text.prefix(40)) + "…" : text
    }

    // MARK: - Concept links (reasoning ↔ tools)

    /// Faint curved edges connecting each reasoning beat's diamond to the tool
    /// bars that share a salient concept with it — so the thinking visibly ties
    /// to the tools it's about. Quiet by default; a link brightens when either
    /// of its endpoints is selected, so selecting a beat lights up the tools it
    /// reasoned about (and vice-versa).
    private func drawConceptLinks(context: GraphicsContext, selectedID: String?) {
        guard !conceptLinks.isEmpty else { return }
        for link in conceptLinks {
            guard let beat = engine.layout(for: link.reasoningID),
                  let tool = engine.layout(for: link.toolID) else { continue }
            let related = selectedID == link.reasoningID || selectedID == link.toolID
            // Beat diamond right vertex → tool bar left edge center (projected
            // to screen so the curve tracks the bars without stretching).
            let from = screenPoint(CGPoint(x: beat.x + ThoughtGraphLayoutEngine.markerSize, y: beat.y))
            let to = screenPoint(CGPoint(x: tool.x, y: tool.y))
            var path = Path()
            path.move(to: from)
            let midX = (from.x + to.x) / 2
            path.addCurve(to: to,
                          control1: CGPoint(x: midX, y: from.y),
                          control2: CGPoint(x: midX, y: to.y))
            context.stroke(
                path,
                with: .color(Theme.graphReasoning.opacity(related ? 0.65 : 0.18)),
                style: StrokeStyle(lineWidth: related ? 1.4 : 0.8, lineCap: .round, dash: [2, 4])
            )
        }
    }

    // MARK: - Shared entities (deterministic overlay)

    /// Draw each detected shared entity as a labeled pill in a row BELOW the
    /// lanes, with a curved edge from the pill up to the bottom-center of every
    /// bar that touched it — so several tool calls hitting the same pod/URL/host
    /// read as spokes into one node. Purely deterministic (SharedEntityExtractor);
    /// nothing is inferred.
    private func drawSharedEntities(context: GraphicsContext, selectedID: String?) {
        guard !sharedEntities.isEmpty else { return }
        // Screen space: the pill row sits just below the (now taller) lane band
        // stack, and each pill keeps a fixed size instead of scaling with zoom.
        let rowY = screenY(engine.totalSize.height + 28)   // below the last lane band
        let pillW: CGFloat = 150
        let pillH: CGFloat = 22
        let spacing: CGFloat = 12
        // Lay pills left→right, centered under the graph's used screen width.
        let totalW = CGFloat(sharedEntities.count) * pillW + CGFloat(max(0, sharedEntities.count - 1)) * spacing
        let graphScreenWidth = engine.totalSize.width * zoom
        var cursorX = max(screenX(ThoughtGraphLayoutEngine.leftGutter),
                          screenX(0) + (graphScreenWidth - totalW) / 2)

        for entity in sharedEntities {
            let pillRect = CGRect(x: cursorX, y: rowY, width: pillW, height: pillH)
            let anyTouchSelected = selectedID.map { entity.nodeIDs.contains($0) } ?? false
            let highlight = anyTouchSelected

            // Edges from each touching bar's bottom-center down to the pill top.
            for nodeID in entity.nodeIDs {
                guard let bar = engine.layout(for: nodeID) else { continue }
                let from = screenPoint(CGPoint(x: bar.x + bar.width / 2,
                                               y: bar.y + ThoughtGraphLayoutEngine.barHeight / 2))
                let to = CGPoint(x: pillRect.midX, y: pillRect.minY)
                var path = Path()
                path.move(to: from)
                let midY = (from.y + to.y) / 2
                path.addCurve(to: to,
                              control1: CGPoint(x: from.x, y: midY),
                              control2: CGPoint(x: to.x, y: midY))
                context.stroke(
                    path,
                    with: .color(Theme.graphOther.opacity(highlight ? 0.7 : 0.28)),
                    style: StrokeStyle(lineWidth: highlight ? 1.6 : 1, lineCap: .round, dash: [3, 3])
                )
            }

            // The pill.
            let shape = Path(roundedRect: pillRect, cornerRadius: 6)
            context.fill(shape, with: .color(Theme.surface))
            context.stroke(shape, with: .color(highlight ? Theme.accent : Theme.border), lineWidth: highlight ? 1.5 : 0.75)
            context.draw(
                Text("\(Image(systemName: entity.kind.icon))  \(entity.displayLabel)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(highlight ? Theme.primary : Theme.secondary),
                at: CGPoint(x: pillRect.midX, y: pillRect.midY),
                anchor: .center
            )
            cursorX += pillW + spacing
        }
    }

    // MARK: - Lineage

    /// IDs on the ancestor path from the selected node back through spawn
    /// edges. nil when nothing is selected.
    private func lineageIDs(for selectedID: String?) -> Set<String>? {
        guard let selectedID else { return nil }
        var parentByChild: [String: String] = [:]
        for edge in engine.edges {
            parentByChild[edge.to] = edge.from
        }
        var path: Set<String> = [selectedID]
        var cursor = selectedID
        while let parent = parentByChild[cursor], !path.contains(parent) {
            path.insert(parent)
            cursor = parent
        }
        return path
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: isStreaming
                  ? "arrow.triangle.2.circlepath"
                  : "chart.bar.xaxis")
                .font(.system(size: 36))
                .foregroundStyle(Theme.tertiary)

            Text(isStreaming ? "Waiting for agent..." : "No activity yet")
                .font(.headline)
                .foregroundStyle(Theme.secondary)

            if isStreaming {
                Text("Tool calls will appear here as the agent works")
                    .font(.caption)
                    .foregroundStyle(Theme.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("Activity")
                    .font(.headline)
                    .foregroundStyle(Theme.primary)
                    .accessibilityAddTraits(.isHeader)

                if isStreaming {
                    Circle()
                        .fill(Theme.warning)
                        .frame(width: 7, height: 7)
                        .overlay(
                            Circle()
                                .stroke(Theme.warning.opacity(0.5), lineWidth: 3)
                                .scaleEffect(1.8)
                                .opacity(0.5)
                        )
                    Text("streaming")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(Theme.success)
                    Text("complete")
                        .font(.caption)
                        .foregroundStyle(Theme.success)
                }

                if isThinking {
                    Image(systemName: "brain")
                        .font(.caption2)
                        .foregroundStyle(Theme.agentAccent)
                        .symbolEffect(.pulse, options: .repeating)
                    Text("thinking…")
                        .font(.caption2)
                        .foregroundStyle(Theme.agentAccent)
                }

                if runningCount > 0 {
                    Text("\(runningCount) running")
                        .font(.caption2)
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.surface, in: Capsule())
                }

                if engine.lanes.count > 1 {
                    Text("\(engine.lanes.count - 1) subagents")
                        .font(.caption2)
                        .foregroundStyle(Theme.agentAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.agentAccent.opacity(0.12), in: Capsule())
                }

                if let usageSummary {
                    Text(usageSummary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.surface, in: Capsule())
                        .help("Session token usage")
                }

                Spacer()

                // Legend disclosure — collapsed by default so the header is just
                // the status line and the graph is the star.
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { legendExpanded.toggle() }
                } label: {
                    Image(systemName: legendExpanded ? "list.bullet.circle.fill" : "list.bullet.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(legendExpanded ? Theme.accent : Theme.tertiary)
                }
                .buttonStyle(.plain)
                .help(legendExpanded ? "Hide legend" : "Show legend")
            }

            // Legend — hidden by default, revealed by the disclosure button.
            if legendExpanded {
                HStack(spacing: 12) {
                    legendItem(icon: "arrow.triangle.2.circlepath", color: Theme.warning, label: "running")
                    legendItem(icon: "checkmark.circle.fill", color: Theme.success, label: "completed")
                    legendItem(icon: "xmark.circle.fill", color: Color.red, label: "error")
                    legendItem(icon: "brain", color: Theme.agentAccent, label: "subagent")
                    legendItem(icon: "diamond.fill", color: Theme.graphReasoning, label: "thought")
                    if !compactions.isEmpty {
                        legendItem(icon: "arrow.triangle.2.circlepath.circle", color: Theme.graphCompaction, label: "compacted")
                    }
                    Text("← width = duration →")
                        .font(.caption2)
                        .foregroundStyle(Theme.tertiary)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func legendItem(icon: String, color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.secondary)
        }
    }

    // MARK: - Follow Pill

    private var followPill: some View {
        Button {
            hasUserAdjustedCamera = false
            fitToView(animated: true)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                Text("Fit")
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.warning, in: Capsule())
            .shadow(color: Theme.warning.opacity(0.4), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .padding(16)
        .transition(.scale.combined(with: .opacity))
    }

    // MARK: - Zoom Controls

    private var zoomControls: some View {
        HStack(spacing: 6) {
            Button {
                let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                withAnimation(.easeOut(duration: 0.22)) {
                    zoomAtPoint(factor: 0.8, around: c)
                }
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)

            Text("\(Int(zoom * 100))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.secondary)
                .frame(minWidth: 32)

            Button {
                let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                withAnimation(.easeOut(duration: 0.22)) {
                    zoomAtPoint(factor: 1.25, around: c)
                }
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)

            Button {
                // Fit the whole graph back into view — the global overview.
                hasUserAdjustedCamera = false
                fitToView(animated: true)
            } label: {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("Fit graph to view")
        }
        .foregroundStyle(Theme.secondary)
        .padding(10)
        .background(
            Theme.surface.opacity(0.82),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .padding(12)
    }

    // MARK: - Expand Button

    /// Take the graph true-fullscreen. Sits top-trailing, below the header
    /// chrome, mirroring the artifact canvas's expand affordance.
    private func expandButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .padding(8)
                .background(Theme.surface.opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.borderless)
        .help("Expand to fullscreen")
        // Full chrome: clear the header material (~64pt tall) hugging the top
        // edge. A widget has no header, so sit near the top.
        .padding(.top, isWidget ? 12 : 64)
        .padding(.trailing, 12)
    }

    // MARK: - Hover Preview

    /// Lightweight peek at a node on HOVER — name, status, duration, and its
    /// context (or the reasoning gist) — so the expanded graph explains itself
    /// without a click. Click still pins the full detail popover; the preview
    /// is suppressed while one is open (they'd overlap on the trailing edge).
    private func hoverPreview(node: ThoughtGraphNode) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                statusBadge(for: node.status)
                Text(node.isAgent ? "◆ \(node.name)" : node.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                Text(node.status.displayName.lowercased())
                    .font(.caption2)
                    .foregroundStyle(statusColor(for: node.status))
                if let dur = node.durationSeconds {
                    Text("· \(DurationFormatter.short(dur))")
                        .font(.caption2)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            if let gist = node.context ?? node.summary, !gist.isEmpty {
                Text(gist)
                    .font(.caption2)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: 260, alignment: .leading)
        .background(Theme.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Theme.border, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        // Clear the header material, mirroring the expand affordance's offset.
        .padding(.top, 64)
        .padding(.trailing, 12)
        // Pure preview: never intercepts the mouse, so hover tracks through it.
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: - Detail Popover

    @ViewBuilder
    private func detailPopover(node: ThoughtGraphNode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── Header ──
            HStack {
                ThoughtGraphNodeView(
                    node: node,
                    layout: ThoughtGraphLayout(
                        nodeID: node.id, x: 0, y: 0,
                        width: ThoughtGraphLayoutEngine.nodeSize.width,
                        height: ThoughtGraphLayoutEngine.nodeSize.height
                    ),
                    isSelected: false, isHovered: false,
                    collapsedStepCount: nil
                )
                .frame(width: ThoughtGraphLayoutEngine.nodeSize.width,
                       height: ThoughtGraphLayoutEngine.nodeSize.height)
                .scaleEffect(0.9)

                Spacer()

                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        selectedNodeID = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(.top, 14)
            .padding(.horizontal, 14)

            Divider()
                .padding(.vertical, 10)
                .padding(.horizontal, 14)

            // ── Status ──
            HStack(spacing: 6) {
                statusBadge(for: node.status)
                Text(node.status.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.primary)
                if let dur = node.durationSeconds {
                    Text("· \(DurationFormatter.short(dur))")
                        .font(.caption)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .padding(.horizontal, 14)

            // ── Context / agent goal ──
            if let ctx = node.context {
                VStack(alignment: .leading, spacing: 4) {
                    Text(node.isAgent ? "Goal" : "Context")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 12)
                    Text(ctx)
                        .font(.caption)
                        .foregroundStyle(Theme.primary)
                        .lineLimit(6)
                }
                .padding(.horizontal, 14)
            }

            // ── Agent details ──
            if node.isAgent {
                agentDetailSections(node: node)
            }

            // ── Summary ──
            if let sum = node.summary {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Summary")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 12)
                    Text(sum)
                        .font(.caption)
                        .foregroundStyle(Theme.primary)
                        .lineLimit(8)
                }
                .padding(.horizontal, 14)
            }

            Spacer()

            // ── Actions ──
            VStack(alignment: .leading, spacing: 8) {
                if node.isAgent, let agentID = node.agentID {
                    Button {
                        withAnimation(.easeOut(duration: 0.25)) {
                            if collapsedAgentIDs.contains(agentID) {
                                collapsedAgentIDs.remove(agentID)
                            } else {
                                collapsedAgentIDs.insert(agentID)
                            }
                        }
                    } label: {
                        let collapsed = collapsedAgentIDs.contains(agentID)
                        let steps = stepCountByAgentID[agentID] ?? 0
                        Label(
                            collapsed ? "Expand loop (\(steps) steps)" : "Collapse loop",
                            systemImage: collapsed
                                ? "chevron.down.circle" : "chevron.up.circle"
                        )
                        .font(.subheadline.weight(.medium))
                    }
                    .portalButton(tint: Theme.agentAccent)
                }

                if let onJumpToTool, node.category != .reasoning, !node.isAgent, node.ownerAgentID == nil {
                    Button {
                        onJumpToTool(node.id)
                    } label: {
                        Label("Jump to tool in chat", systemImage: "arrow.turn.up.right")
                            .font(.subheadline.weight(.medium))
                    }
                    .portalButton(prominent: true, tint: Theme.accent)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
        .ignoresSafeArea(.container, edges: .vertical)
    }

    /// Subagent-specific detail sections: model, loop stats, live thinking.
    @ViewBuilder
    private func agentDetailSections(node: ThoughtGraphNode) -> some View {
        let loopSteps = stepCountByAgentID[node.agentID ?? ""] ?? 0

        VStack(alignment: .leading, spacing: 4) {
            Text("Agent")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.secondary)
                .padding(.top, 12)

            HStack(spacing: 10) {
                if let model = node.modelName, !model.isEmpty {
                    Label(model, systemImage: "cpu")
                        .font(.caption2.monospaced())
                        .foregroundStyle(Theme.agentAccent)
                        .lineLimit(1)
                }
                Label("\(loopSteps) steps", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption2)
                    .foregroundStyle(Theme.secondary)
            }

            if node.costUSD != nil || node.totalTokens != nil {
                HStack(spacing: 10) {
                    if let cost = node.costUSD {
                        Label(String(format: "$%.4f", cost), systemImage: "dollarsign.circle")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.secondary)
                    }
                    if let tokens = node.totalTokens {
                        Label("\(tokens) tok", systemImage: "number.circle")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 14)

        if let thinking = node.agentThinking, !thinking.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text("Thinking")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.secondary)
                    if node.status == .running {
                        Circle()
                            .fill(Theme.agentAccent)
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.top, 12)

                ScrollViewReader { proxy in
                    ScrollView {
                        Text(thinking)
                            .font(.system(size: 10, design: .monospaced))
                            .monospaced()
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("thinking-tail")
                    }
                    .frame(maxHeight: 140)
                    .onAppear { proxy.scrollTo("thinking-tail", anchor: .bottom) }
                    .onChange(of: thinking) { _, _ in
                        proxy.scrollTo("thinking-tail", anchor: .bottom)
                    }
                }
                .padding(8)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(.horizontal, 14)
        }
    }

    private func statusBadge(for status: ThoughtNodeStatus) -> some View {
        Circle()
            .fill(statusColor(for: status))
            .frame(width: 8, height: 8)
    }

    private func statusColor(for status: ThoughtNodeStatus) -> Color {
        switch status {
        case .running:  return Theme.warning
        case .completed: return Theme.success
        case .error:     return .red
        }
    }

    // MARK: - Hit Testing

    /// Convert a point in view-space to a node ID, if any. Bars are
    /// left-anchored; markers are centered diamonds.
    private func hitTest(point: CGPoint) -> String? {
        let nowDate = Date()

        // Reverse order so topmost-drawn (later) bars win overlaps. Geometry
        // MUST mirror `drawBar`: reasoning markers are a FIXED size (screen),
        // bars stretch width by `zoom` and height by `zoomY`.
        for layout in engine.layouts.reversed() {
            guard let node = nodeIndex[layout.nodeID] else { continue }
            let rect: CGRect
            if node.category == .reasoning {
                let s = ThoughtGraphLayoutEngine.markerSize
                let cx = screenX(layout.x + s / 2)
                let cy = screenY(layout.y)
                rect = CGRect(x: cx - s / 2, y: cy - s / 2, width: s, height: s)
            } else {
                let w = engine.liveWidth(for: node, laidOut: layout.width, now: nowDate)
                let h = ThoughtGraphLayoutEngine.barHeight
                let sx = screenX(layout.x)
                let sy = screenY(layout.y - h / 2)
                // Pad narrow bars for a usable touch target.
                let drawnW = max(w * zoom, 10)
                rect = CGRect(x: sx, y: sy, width: drawnW, height: h * zoomY)
            }
            if rect.insetBy(dx: -3, dy: -3).contains(point) {
                return layout.nodeID
            }
        }
        return nil
    }

    // MARK: - Zoom

    /// Frame the ENTIRE graph in the viewport — the global overview. Computes
    /// the zoom that fits the laid-out bounds (clamped to the zoom range) and
    /// centers it, so the graph opens whole instead of anchored top-left and
    /// running off-screen. Disengages follow so the fit isn't immediately
    /// yanked away by the camera.
    private func fitToView(animated: Bool) {
        var world = engine.totalSize
        // Use the LIVE width (includes running bars grown toward `now`) so a
        // still-extending turn stays fully framed as it grows, not just the
        // settled layout width.
        world.width = liveContentWidth()
        // Reserve room for the shared-entity pill row drawn below the lanes so
        // fit-to-view frames it too instead of clipping it off the bottom.
        if !sharedEntities.isEmpty { world.height += 58 }
        guard world.width > 1, world.height > 1,
              canvasSize.width > 1, canvasSize.height > 1 else { return }

        // Available plot area inside the chrome margins, with a little padding.
        let padding: CGFloat = 24
        let availW = max(1, canvasSize.width - leftMargin - padding)
        let availH = max(1, canvasSize.height - topMargin - padding)

        // Fit the two axes INDEPENDENTLY. X (time) fills the width; Y (lanes)
        // fills the height. This is the whole point: with one uniform scale the
        // wide time axis won and the lanes collapsed into a thin band with dead
        // space above/below. Now the lanes grow to fill height when there are
        // few of them and pack tighter as more arrive — the same fill-the-box
        // behaviour the time axis already has.
        let targetZoom = max(Self.minZoom, min(Self.maxZoom, availW / world.width))
        let targetZoomY = max(Self.minZoom, min(Self.maxZoomY, availH / world.height))

        // Center the scaled world in the available area (world origin sits at
        // leftMargin/topMargin, then panOffset shifts from there).
        let scaledW = world.width * targetZoom
        let scaledH = world.height * targetZoomY
        let targetPan = CGSize(
            width: max(0, (availW - scaledW) / 2),
            height: max(0, (availH - scaledH) / 2)
        )

        if animated {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                zoom = targetZoom
                zoomY = targetZoomY
                panOffset = targetPan
            }
        } else {
            zoom = targetZoom
            zoomY = targetZoomY
            panOffset = targetPan
        }
    }

    /// Fit exactly once per graph, when the canvas size is known. Onappear can
    /// fire before GeometryReader reports a size, so `canvasSize` becoming
    /// valid also calls this.
    private func fitIfNeeded(animated: Bool) {
        guard !hasFitted, canvasSize.width > 1, engine.totalSize.width > 1 else { return }
        hasFitted = true
        fitToView(animated: animated)
    }

    private func zoomAtPoint(factor: CGFloat, around point: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        hasUserAdjustedCamera = true
        let oldZoom = zoom
        let newZoom = max(Self.minZoom, min(Self.maxZoom, oldZoom * factor))
        guard newZoom != oldZoom else { return }
        // Manual zoom scales BOTH axes by the same factor so the fitted aspect
        // ratio is preserved — the user zooms into the picture they see, they
        // don't re-fit the height. `zoomY` uses its own (larger) clamp.
        let appliedFactor = newZoom / oldZoom
        let newZoomY = max(Self.minZoom, min(Self.maxZoomY, zoomY * appliedFactor))
        // Keep the point under the cursor stable across the zoom (per axis).
        panOffset.width += (point.x - leftMargin - panOffset.width)
            * (1 - newZoom / oldZoom)
        panOffset.height += (point.y - topMargin - panOffset.height)
            * (1 - newZoomY / zoomY)
        zoom = newZoom
        zoomY = newZoomY
    }

    // MARK: - Mouse Handlers (macOS)

    #if os(macOS)
    private func handleMouseDown(at pt: CGPoint) {
        mouseState = .deciding
        dragStartPan = panOffset
        dragStartPoint = pt
    }

    private func handleMouseDragged(to pt: CGPoint) {
        let dx = pt.x - dragStartPoint.x
        let dy = pt.y - dragStartPoint.y
        let dist = hypot(dx, dy)

        switch mouseState {
        case .deciding:
            if dist > 5 {
                mouseState = .panning
                hasUserAdjustedCamera = true
            }
        case .panning:
            panOffset = CGSize(
                width: dragStartPan.width + dx,
                height: dragStartPan.height + dy
            )
        case .idle:
            break
        }
    }

    private func handleMouseUp(at pt: CGPoint) {
        if mouseState == .deciding {
            // It's a tap — select node if hit
            if let nodeID = hitTest(point: dragStartPoint) {
                withAnimation(.easeOut(duration: 0.2)) {
                    selectedNodeID = (selectedNodeID == nodeID) ? nil : nodeID
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    selectedNodeID = nil
                }
            }
        }
        mouseState = .idle
    }
    #endif

    // MARK: - iOS Drag Gesture

    #if !os(macOS)
    @State private var iosMouseState = IosMouseState.idle
    @State private var iosDragStartPan: CGSize = .zero
    @State private var iosDragStartPoint: CGPoint = .zero

    private enum IosMouseState { case idle, deciding, panning }

    private var iosDragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .local)
            .onChanged { value in
                switch iosMouseState {
                case .idle:
                    iosMouseState = .deciding
                    iosDragStartPan = panOffset
                    iosDragStartPoint = value.startLocation
                case .deciding:
                    let dist = hypot(value.translation.width, value.translation.height)
                    if dist > 5 {
                        iosMouseState = .panning
                        hasUserAdjustedCamera = true
                    }
                case .panning:
                    panOffset = CGSize(
                        width: iosDragStartPan.width + value.translation.width,
                        height: iosDragStartPan.height + value.translation.height
                    )
                }
            }
            .onEnded { value in
                if iosMouseState == .deciding {
                    // Tap
                    if let nodeID = hitTest(point: value.startLocation) {
                        withAnimation(.easeOut(duration: 0.2)) {
                            selectedNodeID = (selectedNodeID == nodeID) ? nil : nodeID
                        }
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) {
                            selectedNodeID = nil
                        }
                    }
                }
                iosMouseState = .idle
            }
    }
    #endif
}

// MARK: - Status Display Name

private extension ThoughtNodeStatus {
    var displayName: String {
        switch self {
        case .running:  return "Running"
        case .completed: return "Completed"
        case .error:     return "Error"
        }
    }
}

// MARK: - Previews

#if DEBUG
internal struct ThoughtGraphViewPreviews: PreviewProvider {
    @MainActor
    internal static var previews: some View {
        let engine = ThoughtGraphLayoutEngine()
        let sampleNodes = makeSampleNodes()
        engine.layout(nodes: sampleNodes, now: Date())

        return ThoughtGraphView(
            engine: engine,
            nodes: sampleNodes,
            compactions: [
                CompactionMarker(
                    id: "c1",
                    at: Date(timeIntervalSinceNow: -48),
                    trigger: .automatic,
                    detail: "context compacted"
                )
            ],
            isStreaming: true
        )
        .frame(width: 900, height: 700)
        .preferredColorScheme(.dark)
    }

    @MainActor
    internal static func makeSampleNodes() -> [ThoughtGraphNode] {
        let t0 = Date(timeIntervalSinceNow: -60)
        func at(_ offset: TimeInterval) -> Date { t0.addingTimeInterval(offset) }

        let r1 = ThoughtGraphNode(
            id: "r1", name: "reasoning",
            context: "Locate the layout engine",
            summary: "Need to find where DAG layout happens before changing it.",
            isComplete: true, startedAt: at(0)
        )
        let n1 = ThoughtGraphNode(
            id: "t1", name: "search_files",
            context: "Searching for DAG layout code...",
            isComplete: true, durationSeconds: 0.82, startedAt: at(2)
        )
        let n2 = ThoughtGraphNode(
            id: "t2", name: "read_file",
            context: "Reading ThoughtGraphLayoutEngine.swift",
            summary: "320 lines, 12 KB",
            isComplete: true, durationSeconds: 0.34, startedAt: at(5)
        )
        let n3 = ThoughtGraphNode(
            id: "t3", name: "delegate_task",
            context: "Delegating reconnect audit",
            isComplete: true, durationSeconds: 1.1, startedAt: at(8)
        )
        let a1 = ThoughtGraphNode(
            id: "agent-s1", name: "agent",
            context: "Audit gateway reconnect handling for races",
            isComplete: false, startedAt: at(9),
            agentID: "s1", modelName: "claude-sonnet-5",
            agentThinking: "Scanning GatewayClient.receiveLoop for unguarded state transitions..."
        )
        let a1t1 = ThoughtGraphNode(
            id: "agent-s1-t1", name: "grep",
            context: "receiveLoop|reconnect",
            isComplete: true, durationSeconds: 0.5, startedAt: at(11), ownerAgentID: "s1"
        )
        let a1t2 = ThoughtGraphNode(
            id: "agent-s1-t2", name: "read_file",
            context: "GatewayClient.swift",
            isComplete: false, startedAt: at(14), ownerAgentID: "s1"
        )
        let n4 = ThoughtGraphNode(
            id: "t4", name: "write_file",
            context: "Creating ThoughtGraphView.swift...",
            isComplete: false, startedAt: at(16)
        )
        // Explicit spawn lineage for the preview
        var agent = a1
        agent.parentIDs = ["t3"]
        return [r1, n1, n2, n3, agent, a1t1, a1t2, n4]
    }
}
#endif
