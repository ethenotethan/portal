import CoreGraphics
import Foundation
import Testing
@testable import Portal

@MainActor
@Suite("Cron graph view model — selection & zoom")
internal struct CronGraphViewModelTests {

    private func seededVM() -> CronGraphViewModel {
        let vm = CronGraphViewModel()
        vm.simNodes = [
            CronGraphViewModel.SimNode(id: "job-a", position: .zero, kind: "cron", type: "cron", label: "A"),
            CronGraphViewModel.SimNode(id: "wiki-raw", position: .zero, kind: "artifact", type: "snapshot", label: "wiki raw"),
            CronGraphViewModel.SimNode(id: "job-b", position: .zero, kind: "cron", type: "cron", label: "B"),
        ]
        return vm
    }

    @Test("expanded legend occupies at most one eighth of a large graph")
    internal func expandedLegendStaysWithinOneEighthOfLargeGraph() {
        let graphSize = CGSize(width: 1_200, height: 800)

        let legendSize = CronGraphLegendLayout.expandedSize(in: graphSize)

        #expect(legendSize == CGSize(width: 300, height: 400))
        #expect(legendSize.width * legendSize.height <= graphSize.width * graphSize.height / 8)
    }

    @Test("runtime legend reserves the page-intent session toggle footprint")
    internal func runtimeLegendClearsPageIntentToggle() {
        let pageIntentWidth = PageIntentDockButton.reservedWidth
        let graphTrailingEdge: CGFloat = 1_000
        let legendTrailingEdge = graphTrailingEdge
            - CronGraphLegendLayout.trailingPadding(reserving: pageIntentWidth)
        let pageIntentLeadingEdge = graphTrailingEdge - pageIntentWidth

        #expect(legendTrailingEdge < pageIntentLeadingEdge)
    }

    // MARK: - selectNode(withID:)

    @Test("selectNode(withID:) selects the node carrying that id")
    internal func selectByIDSelectsMatchingNode() {
        let vm = seededVM()
        vm.selectNode(withID: "wiki-raw")
        #expect(vm.selectedNodeIndex == 1)
    }

    @Test("selectNode(withID:) with an unknown id is a no-op")
    internal func selectByUnknownIDIsNoOp() {
        let vm = seededVM()
        vm.selectedNodeIndex = 0
        vm.selectNode(withID: "does-not-exist")
        #expect(vm.selectedNodeIndex == 0)

        vm.selectedNodeIndex = nil
        vm.selectNode(withID: "still-nope")
        #expect(vm.selectedNodeIndex == nil)
    }

    // MARK: - glyph(forKind:)

    @Test("each node kind maps to its own silhouette; unknown kinds fall back to a circle")
    internal func glyphMapsKindToShape() {
        let vm = CronGraphViewModel()
        #expect(vm.glyph(forKind: "cron") == .circle)
        #expect(vm.glyph(forKind: "source") == .triangle)
        #expect(vm.glyph(forKind: "artifact") == .cylinder)
        #expect(vm.glyph(forKind: "sink") == .diamond)
        #expect(vm.glyph(forKind: "service") == .roundedSquare)
        // Every real kind is distinct, so shape alone delineates them.
        let shapes: [CronGraphViewModel.NodeGlyph] = ["cron", "source", "artifact", "sink", "service"].map { vm.glyph(forKind: $0) }
        #expect(Set(shapes).count == 5)
        // An unrecognized kind still draws something rather than vanishing.
        #expect(vm.glyph(forKind: "mystery") == .circle)
    }

    @Test("service is a first-class kind: distinct color, its own legend row")
    internal func serviceIsFirstClassKind() {
        let vm = CronGraphViewModel()
        // A service has a hue of its own, not the gray unknown-kind fallback.
        #expect(vm.color(forKind: "service") != vm.color(forKind: "mystery"))
        #expect(vm.color(forKind: "service") != vm.color(forKind: "cron"))
        // The legend key teaches the service kind alongside the others.
        #expect(CronGraphViewModel.legend.contains { $0.kind == "service" && $0.label == "Service" })
    }

    @Test("a service node carries its markdown description through the graph projection")
    internal func serviceDescriptionSurvivesOnNode() {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                CronGraphNode(id: "docker:abc123", kind: "service", type: "service",
                              label: "Dashboard", description: "# Dash\nReads analytics.",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
            ],
            edges: []
        ))
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.setupSimulation()
        vm.selectNode(withID: "docker:abc123")
        #expect(vm.selectedNode?.kind == "service")
        #expect(vm.selectedNode?.description == "# Dash\nReads analytics.")
    }

    // MARK: - effectiveGraph / collapse

    private func groupedVM() -> CronGraphViewModel {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                CronGraphNode(id: "job", kind: "cron", type: "cron", label: "job", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
                CronGraphNode(id: "wiki:a", kind: "artifact", type: "wiki", label: "a", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
                CronGraphNode(id: "wiki:b", kind: "artifact", type: "wiki", label: "b", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
            ],
            edges: [
                CronGraphEdge(source: "job", target: "wiki:a", type: "writes"),
                CronGraphEdge(source: "job", target: "wiki:b", type: "writes"),
            ]
        ))
        return vm
    }

    @Test("collapsing a scheme folds its members into one super-node and reroutes edges")
    internal func collapseFoldsMembersAndReroutesEdges() {
        let vm = groupedVM()
        #expect(vm.effectiveGraph().nodes.count == 3) // uncollapsed: raw graph

        vm.toggleGroupCollapsed("wiki")
        let effective = vm.effectiveGraph()
        // job + one wiki super-node = 2 nodes; the two members are gone.
        #expect(effective.nodes.count == 2)
        #expect(effective.nodes.contains { $0.id == "group:wiki" && $0.kind == "group" })
        #expect(!effective.nodes.contains { $0.id == "wiki:a" })
        // Both write edges rerouted to the super-node and deduped into one.
        #expect(effective.edges.count == 1)
        #expect(effective.edges.first?.target == "group:wiki")
    }

    @Test("the first graph projection starts every resource cluster collapsed")
    internal func firstProjectionCollapsesResourceClusters() {
        let vm = groupedVM()
        vm.canvasSize = CGSize(width: 600, height: 400)

        vm.setupSimulation()

        #expect(vm.collapsedGroups == ["wiki"])
        #expect(vm.simNodes.contains { $0.id == "group:wiki" })
        #expect(!vm.simNodes.contains { $0.id == "wiki:a" || $0.id == "wiki:b" })
    }

    @Test("toggling the same scheme twice restores the original graph")
    internal func collapseRoundTrips() {
        let vm = groupedVM()
        vm.toggleGroupCollapsed("wiki")
        #expect(vm.isGroupCollapsed("wiki"))
        vm.toggleGroupCollapsed("wiki")
        #expect(!vm.isGroupCollapsed("wiki"))
        #expect(vm.effectiveGraph().nodes.count == 3)
    }

    // MARK: - categoryHulls

    private func cron(_ id: String, _ label: String) -> CronGraphNode {
        CronGraphNode(id: id, kind: "cron", type: "cron", label: label, description: "",
                      schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil)
    }

    @Test("cron category hulls group jobs by top-level folder, keeping only ≥2-member folders")
    internal func categoryHullsGroupByFolder() {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                cron("a", "life/training/run"),
                cron("b", "life/reading"),
                cron("c", "work/standup"),
                CronGraphNode(id: "wiki:x", kind: "artifact", type: "wiki", label: "x", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
            ],
            edges: []
        ))
        let hulls = vm.categoryHulls
        // `life` has two jobs; `work` has one (dropped); resources never form a category hull.
        #expect(hulls.count == 1)
        #expect(hulls.first?.key == "life")
        #expect(hulls.first?.memberIDs.sorted() == ["a", "b"])
        #expect(!hulls.contains { $0.key == "wiki" || $0.key == "work" })
    }

    // MARK: - displayLabel

    /// Four jobs filed under `projection` plus one lone `work` job — the shape of
    /// the real graph, where one folder earns a hull and another doesn't.
    private func projectionVM() -> CronGraphViewModel {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                cron("a", "projection / x402 wiki projection"),
                cron("b", "projection / refresh dashboard matviews"),
                cron("c", "projection/mpp/wiki projection"),
                cron("d", "work/standup"),
                CronGraphNode(id: "wiki:x", kind: "artifact", type: "wiki", label: "projection/x",
                              description: "", schedule: nil, enabled: true, usesLLM: false,
                              lastStatus: nil, deliver: nil),
            ],
            edges: []
        ))
        return vm
    }

    @Test("a hulled cron drops the folder the hull already spells out")
    internal func labelDropsHulledFolder() {
        // The canvas draws `PROJECTION` above the hull, so the node label saying
        // it again pushes the identifying half of the name off screen.
        let vm = projectionVM()
        #expect(vm.displayLabel(forKind: "cron", label: "projection / x402 wiki projection")
                == "x402 wiki projection")
        #expect(vm.displayLabel(forKind: "cron", label: "projection / refresh dashboard matviews")
                == "refresh dashboard matviews")
    }

    @Test("levels below the hull's folder survive")
    internal func labelKeepsDeeperLevels() {
        // Only the top folder is on screen, so `mpp` has nowhere else to appear.
        let vm = projectionVM()
        #expect(vm.displayLabel(forKind: "cron", label: "projection/mpp/wiki projection")
                == "mpp/wiki projection")
    }

    @Test("a cron with no hull keeps its full name")
    internal func labelKeepsUnhulledName() {
        // `work` has a single job, so `categoryHulls` draws nothing over it and the
        // label is the only place its category appears — stripping would lose it.
        let vm = projectionVM()
        #expect(vm.displayLabel(forKind: "cron", label: "work/standup") == "work/standup")
    }

    @Test("only cron labels are shortened")
    internal func labelLeavesResourcesAlone() {
        // A ref's label is a path in the *store*, not a cron category, and it
        // collides with a folder name by coincidence. Kind decides, not the text.
        let vm = projectionVM()
        #expect(vm.displayLabel(forKind: "artifact", label: "projection/x") == "projection/x")
    }

    @Test("the shortened labels agree with the hulls actually drawn")
    internal func labelAgreesWithHulls() {
        // The guard against drift: whatever folder the hull label prints is exactly
        // what the node labels beneath it stop printing.
        let vm = projectionVM()
        #expect(vm.hulledCategoryFolders == Set(vm.categoryHulls.map(\.key)))
        #expect(vm.hulledCategoryFolders == ["projection"])
    }

    @Test("reloading a graph without a folder stops shortening its jobs")
    internal func labelFollowsGraphReload() {
        // `hulledCategoryFolders` is cached off the graph, so a reload that leaves
        // one job in a folder must give its full name back rather than keep
        // stripping from a stale set.
        let vm = projectionVM()
        vm.setGraphForTesting(CronGraph(nodes: [cron("a", "projection / x402 wiki projection")],
                                        edges: []))
        #expect(vm.hulledCategoryFolders.isEmpty)
        #expect(vm.displayLabel(forKind: "cron", label: "projection / x402 wiki projection")
                == "projection / x402 wiki projection")
    }

    // MARK: - edgeLegend

    @Test("edge legend lists present types in dataflow order and folds side-effects into Delivers")
    internal func edgeLegendOrdersAndFolds() {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                cron("job", "job"),
                CronGraphNode(id: "wiki:a", kind: "artifact", type: "wiki", label: "a", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
                CronGraphNode(id: "telegram:x", kind: "sink", type: "telegram", label: "x", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
                CronGraphNode(id: "src:y", kind: "source", type: "src", label: "y", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
            ],
            edges: [
                CronGraphEdge(source: "src:y", target: "job", type: "reads"),
                CronGraphEdge(source: "job", target: "wiki:a", type: "writes"),
                CronGraphEdge(source: "job", target: "telegram:x", type: "notify"),
            ]
        ))
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.setupSimulation()
        let legend = vm.edgeLegend
        // reads → writes → (feeds absent) → the non-structural `notify` folds into one Delivers row.
        #expect(legend.map(\.type) == ["reads", "writes", "deliver"])
        #expect(legend.map(\.label) == ["Reads", "Writes", "Delivers"])
    }

    @Test("hosts is a structural containment edge, not a delivery")
    internal func hostsEdgeIsStructuralAndDistinct() {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                cron("job", "job"),
                CronGraphNode(id: "postgres:app.events", kind: "artifact", type: "postgres",
                              label: "events", description: "", schedule: nil, enabled: true,
                              usesLLM: false, lastStatus: nil, deliver: nil),
                CronGraphNode(id: "docker:abc123", kind: "service", type: "service",
                              label: "Postgres", description: "the store", schedule: nil,
                              enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
            ],
            edges: [
                CronGraphEdge(source: "job", target: "postgres:app.events", type: "writes"),
                // The container RUNS the table the cron writes — containment.
                CronGraphEdge(source: "docker:abc123", target: "postgres:app.events", type: "hosts"),
            ]
        ))
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.setupSimulation()

        // `hosts` must appear as its own legend row, NOT folded into "Delivers".
        let legend = vm.edgeLegend
        #expect(legend.map(\.type) == ["writes", "hosts"])
        #expect(legend.map(\.label) == ["Writes", "Hosts"])

        // It must be tinted as infrastructure, distinct from both dataflow and sink.
        #expect(vm.edgeColor(forType: "hosts") != vm.edgeColor(forType: "writes"))
        #expect(vm.edgeColor(forType: "hosts") != vm.edgeColor(forType: "notify"))

        // And it must be drawn as containment (dashed, no arrowhead).
        #expect(vm.edgeIsContainment("hosts"))
        for flow in ["reads", "writes", "feeds", "notify"] {
            #expect(!vm.edgeIsContainment(flow))
        }
    }

    @Test("maintains is a structural edge in the artifact hue, listed between Writes and Feeds")
    internal func maintainsEdgeIsStructuralAndArtifactTinted() {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                cron("job", "job"),
                cron("downstream", "downstream"),
                CronGraphNode(id: "artifact:bkk", kind: "artifact", type: "artifact", label: "Bangkok",
                              description: "", schedule: nil, enabled: true, usesLLM: false,
                              lastStatus: nil, deliver: nil, artifactID: "bkk", artifactKind: "map",
                              rev: 3, updatedAt: nil, updatedBy: "cron:job", maintainers: ["cron:job"]),
                CronGraphNode(id: "telegram:x", kind: "sink", type: "telegram", label: "x", description: "",
                              schedule: nil, enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
            ],
            edges: [
                CronGraphEdge(source: "job", target: "artifact:bkk", type: "writes"),
                CronGraphEdge(source: "job", target: "artifact:bkk", type: "maintains"),
                CronGraphEdge(source: "job", target: "downstream", type: "feeds"),
                CronGraphEdge(source: "job", target: "telegram:x", type: "notify"),
            ]
        ))
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.setupSimulation()

        // Its own legend row in dataflow order — never folded into "Delivers".
        let legend = vm.edgeLegend
        #expect(legend.map(\.type) == ["writes", "maintains", "feeds", "deliver"])
        #expect(legend.map(\.label) == ["Writes", "Maintains", "Feeds", "Delivers"])
        #expect(CronGraphViewModel.structuralEdgeLegend.map(\.type) == ["reads", "writes", "maintains", "feeds", "hosts"])

        // "Who tends this artifact" reads in artifact orange, distinct from dataflow violet and the sink tint.
        #expect(vm.edgeColor(forType: "maintains") == vm.color(forKind: "artifact"))
        #expect(vm.edgeColor(forType: "maintains") != vm.edgeColor(forType: "writes"))
        #expect(vm.edgeColor(forType: "maintains") != vm.edgeColor(forType: "notify"))
        // Data does move along it, so it keeps its arrowhead.
        #expect(!vm.edgeIsContainment("maintains"))
    }

    @Test("a maintains-only graph does not show a Delivers row")
    internal func maintainsAloneIsNotADelivery() {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                cron("job", "job"),
                CronGraphNode(id: "artifact:bkk", kind: "artifact", type: "artifact", label: "Bangkok",
                              description: "", schedule: nil, enabled: true, usesLLM: false,
                              lastStatus: nil, deliver: nil, artifactID: "bkk"),
            ],
            edges: [CronGraphEdge(source: "job", target: "artifact:bkk", type: "maintains")]
        ))
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.setupSimulation()
        #expect(vm.edgeLegend.map(\.type) == ["maintains"])
    }

    @Test("SPO relationships render as relationships rather than deliveries")
    internal func relationshipEdgesAreDistinctFromDeliveries() {
        let vm = CronGraphViewModel()
        vm.setGraphForTesting(CronGraph(
            nodes: [
                CronGraphNode(id: "nomad:gateway", kind: "service", type: "service",
                              label: "Gateway", description: "dispatches reviews", schedule: nil,
                              enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
                CronGraphNode(id: "runtime:docker", kind: "object", type: "runtime",
                              label: "docker", description: "", schedule: nil,
                              enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
                CronGraphNode(id: "github:review", kind: "sink", type: "github",
                              label: "review", description: "", schedule: nil,
                              enabled: true, usesLLM: false, lastStatus: nil, deliver: nil),
            ],
            edges: [
                CronGraphEdge(source: "nomad:gateway", target: "runtime:docker",
                              type: "runs_in", edgeClass: "relationship"),
                CronGraphEdge(source: "nomad:gateway", target: "github:review", type: "github"),
            ]
        ))
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.setupSimulation()

        #expect(vm.edgeLegend.map(\.type) == ["runs_in", "deliver"])
        #expect(vm.edgeLegend.map(\.label) == ["Runs in", "Delivers"])
        #expect(vm.edgeColor(forType: "runs_in") != vm.edgeColor(forType: "github"))
        #expect(CronGraphViewModel.legend.map(\.kind).contains("object"))
    }

    // MARK: - zoomAtPoint / zoomAtCenter

    @Test("zoomAtPoint scales zoom and keeps the anchor point fixed")
    internal func zoomAtPointHoldsAnchor() {
        let vm = CronGraphViewModel()
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.zoom = 1.0
        vm.panOffset = .zero
        let anchor = CGPoint(x: 100, y: 50)
        vm.zoomAtPoint(factor: 2.0, around: anchor)
        #expect(vm.zoom == 2.0)
        // pan compensates by point * (oldZoom - newZoom) = 100 * (1 - 2) = -100.
        #expect(vm.panOffset.width == -100)
        #expect(vm.panOffset.height == -50)
    }

    @Test("zoomAtPoint clamps to the usable [0.3, 5.0] range")
    internal func zoomClampsToRange() {
        let vm = CronGraphViewModel()
        vm.canvasSize = CGSize(width: 600, height: 400)
        vm.zoom = 1.0
        // Blow past the ceiling — repeated zoom-in never exceeds 5.0.
        for _ in 0..<20 { vm.zoomAtCenter(2.0) }
        #expect(vm.zoom == 5.0)
        // And past the floor — repeated zoom-out never drops below 0.3.
        for _ in 0..<40 { vm.zoomAtCenter(0.5) }
        #expect(vm.zoom == 0.3)
    }

    @Test("zoomAtPoint ignores non-finite or non-positive factors")
    internal func zoomIgnoresBadFactors() {
        let vm = CronGraphViewModel()
        vm.zoom = 1.4
        vm.zoomAtPoint(factor: 0, around: .zero)
        vm.zoomAtPoint(factor: -1, around: .zero)
        vm.zoomAtPoint(factor: .infinity, around: .zero)
        #expect(vm.zoom == 1.4)
    }
}

@MainActor
@Suite("Cron run history")
internal struct CronRunHistoryTests {
    @Test("average interval requires two runs")
    internal func averageIntervalRequiresTwoRuns() {
        let store = CronRunHistoryStore(testing: true)
        let firstRun = Date(timeIntervalSince1970: 1_700_000_000)

        #expect(store.averageInterval(for: "daily-digest") == nil)
        store.seedFromJobs([job(lastRunAt: firstRun)])
        #expect(store.averageInterval(for: "daily-digest") == nil)

        store.seedFromJobs([job(lastRunAt: firstRun.addingTimeInterval(90))])
        #expect(store.averageInterval(for: "daily-digest") == 90)
    }

    @Test("run duration labels scale from pending through hours")
    internal func runDurationLabels() {
        let cases: [(duration: TimeInterval?, label: String)] = [
            (nil, "—"),
            (59, "59.0s"),
            (60, "1.0m"),
            (3_599, "60.0m"),
            (3_600, "1.0h"),
        ]

        for item in cases {
            #expect(record(duration: item.duration).durationLabel == item.label)
        }
    }

    @Test("only an exact ok status is successful")
    internal func runSuccessStatus() {
        #expect(record(status: "ok").isOk)
        #expect(!record(status: "error").isOk)
        #expect(!record(status: "OK").isOk)
    }

    @Test("success rate counts exact ok runs and handles empty history")
    internal func successRate() {
        let store = CronRunHistoryStore(testing: true)
        #expect(store.successRate(for: "daily-digest") == 0)

        store.seedFromJobs([job(lastRunAt: Date(timeIntervalSince1970: 100), status: "ok")])
        store.seedFromJobs([job(lastRunAt: Date(timeIntervalSince1970: 200), status: "error")])
        store.seedFromJobs([job(lastRunAt: Date(timeIntervalSince1970: 300), status: "OK")])

        #expect(abs(store.successRate(for: "daily-digest") - 33.333_333) < 0.000_001)
    }

    @Test("history evicts the oldest run after reaching the per-job limit")
    internal func historyLimitEvictsOldestRun() {
        let store = CronRunHistoryStore(testing: true)
        let firstRun = Date(timeIntervalSince1970: 1_700_000_000)

        for offset in 0...500 {
            store.seedFromJobs([job(lastRunAt: firstRun.addingTimeInterval(Double(offset)))])
        }

        let records = store.records(for: "daily-digest")
        #expect(records.count == 500)
        #expect(records.first?.firedAt == firstRun.addingTimeInterval(1))
        #expect(records.last?.firedAt == firstRun.addingTimeInterval(500))
    }

    private func record(
        status: String = "ok",
        duration: TimeInterval? = nil
    ) -> CronRunRecord {
        CronRunRecord(
            id: UUID(),
            jobID: "daily-digest",
            jobName: "Daily digest",
            firedAt: Date(timeIntervalSince1970: 1_700_000_000),
            status: status,
            duration: duration
        )
    }

    private func job(lastRunAt: Date, status: String = "ok") -> CronJob {
        CronJob(
            id: "daily-digest",
            name: "Daily digest",
            schedule: "every 1m",
            nextRunAt: nil,
            lastRunAt: lastRunAt,
            lastStatus: status,
            enabled: true,
            state: "scheduled",
            deliver: "local",
            promptPreview: nil,
            prompt: nil,
            lastError: nil
        )
    }
}

@MainActor
@Suite("Cron session navigation")
internal struct CronSessionNavigatorTests {
    @Test("the nearest cron session inside the correlation window wins")
    internal func nearestEligibleSessionWins() {
        let firedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let record = CronRunRecord(
            id: UUID(),
            jobID: "daily-digest",
            jobName: "Daily digest",
            firedAt: firedAt,
            status: "ok"
        )
        let navigator = CronSessionNavigator(sessions: [
            Session(id: "wrong-source", source: "cli", messageCount: 0,
                    startedAt: firedAt.addingTimeInterval(1)),
            Session(id: "missing-start", source: "cron", messageCount: 0),
            Session(id: "earlier", source: "cron", messageCount: 0,
                    startedAt: firedAt.addingTimeInterval(-119)),
            Session(id: "nearest", source: "CRON", messageCount: 0,
                    startedAt: firedAt.addingTimeInterval(30)),
        ])

        #expect(navigator.session(for: record)?.id == "nearest")

        let boundary = CronSessionNavigator(sessions: [
            Session(id: "boundary", source: "cron", messageCount: 0,
                    startedAt: firedAt.addingTimeInterval(120)),
        ])
        #expect(boundary.session(for: record) == nil)
    }
}

@MainActor
@Suite("Cron expanded dataflow layout")
internal struct CronDataflowExpandedLayoutTests {
    @Test("compact widths keep the graph full-width and inspect nodes in a sheet")
    internal func compactWidthUsesSheet() {
        #expect(CronDataflowExpandedView.layoutMode(isCompactWidth: true) == .compactSheet)
    }

    @Test("regular widths retain the graph sidebar")
    internal func regularWidthUsesSidebar() {
        #expect(CronDataflowExpandedView.layoutMode(isCompactWidth: false) == .regularSidebar)
    }
}

@Suite("Cron dataflow card presentation")
internal struct CronDataflowCardPresentationTests {
    @Test("long endpoint labels compact to a bounded chip label while preserving both ends")
    internal func longEndpointLabelsAreBounded() {
        let label = "/Users/inference2/.local/share/smart-mirror/models/Qwen3-Thinking/model.gguf"

        let compact = CronDataflowCardPresentation.compactLabel(label)

        #expect(compact.count == CronDataflowCardPresentation.maximumLabelCharacters)
        #expect(compact.hasPrefix("/Users/"))
        #expect(compact.hasSuffix("model.gguf"))
        #expect(compact.contains("…"))
    }
}
