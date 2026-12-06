import Testing
import Foundation
@testable import Portal

@Suite("Chart Spec")
struct ChartSpecTests {

    private func parse(_ json: String) -> Result<ChartSpec, ChartSpecError> {
        ChartSpec.parse(json)
    }

    @Test("Existing xy types still parse (regression)")
    func xyStillParses() {
        let result = parse("""
        {"type": "line", "series": [
          {"name": "A", "points": [{"x": 1, "y": 2}, {"x": "Feb", "y": 3}]}
        ]}
        """)
        guard case .success(let spec) = result else {
            Issue.record("parse failed")
            return
        }
        #expect(spec.type == .line)
        #expect(!spec.isNumericX) // mixed x → categorical
        #expect(spec.series[0].points.count == 2)
    }

    @Test("Malformed chart shapes fail with actionable messages")
    internal func malformedShapesFailClearly() {
        func failureMessage(_ json: String) -> String {
            switch parse(json) {
            case .failure(let error):
                return error.message
            case .success:
                Issue.record("expected chart parsing to fail")
                return ""
            }
        }

        #expect(failureMessage(#"{"type":"radar","series":[{"points":[{"x":1,"y":2}]}]}"#)
            .contains("Unknown chart type 'radar'"))
        #expect(failureMessage(#"{"type":"line","series":[]}"#)
            .contains("Chart has no series"))
        #expect(failureMessage(#"{"type":"line","series":[{"name":"Empty"}]}"#)
            .contains("Series 'Empty' has no points"))
    }

    @Test("Decoder failures identify the nested field that is invalid")
    internal func decoderFailuresIncludeCodingPath() {
        func failureMessage(_ json: String) -> String {
            switch parse(json) {
            case .failure(let error):
                return error.message
            case .success:
                Issue.record("expected chart parsing to fail")
                return ""
            }
        }

        let missing = failureMessage(
            #"{"type":"line","series":[{"points":[{"y":1}]}]}"#
        )
        #expect(missing.contains("Missing key 'x'"))
        #expect(missing.contains("series[0].points[0]"))

        let null = failureMessage(#"{"type":null,"series":[{"points":[{"x":1,"y":2}]}]}"#)
        #expect(null.contains("Missing value"))
        #expect(null.contains("type"))

        let wrongType = failureMessage(
            #"{"type":"line","series":[{"points":[{"x":1,"y":"many"}]}]}"#
        )
        #expect(wrongType.contains("Expected to decode Double"))
        #expect(wrongType.contains("series[0].points[0].y"))

        let invalidAxis = failureMessage(
            #"{"type":"line","series":[{"points":[{"x":true,"y":1}]}]}"#
        )
        #expect(invalidAxis.contains("x must be a number or a string"))
    }

    @Test("Chart JSON sniff requires an object with type and series keys")
    internal func chartJSONSniff() {
        #expect(ChartSpec.looksLikeChartJSON(#" {"type":"line","series":[]} "#))
        #expect(!ChartSpec.looksLikeChartJSON(#"[{"type":"line","series":[]}]"#))
        #expect(!ChartSpec.looksLikeChartJSON(#"{"type":"line"}"#))
        #expect(!ChartSpec.looksLikeChartJSON(#"{"series":[]}"#))
    }

    @Test("Heatmap points carry row category and magnitude")
    func heatmapParses() {
        let result = parse("""
        {"type": "heatmap", "series": [
          {"name": "Activity", "points": [
            {"x": "Mon", "y": "Week 1", "v": 4},
            {"x": "Tue", "y": "Week 1", "v": 0},
            {"x": "Mon", "y": "Week 2", "v": 9}
          ]}
        ]}
        """)
        guard case .success(let spec) = result else {
            Issue.record("parse failed")
            return
        }
        let points = spec.series[0].points
        #expect(points.count == 3)
        #expect(points[0].row == "Week 1")
        #expect(points[0].value == 4)
        #expect(points[2].row == "Week 2")
    }

    @Test("Heatmap without v per point is rejected with a pointed message")
    func heatmapRejectsMissingV() {
        let result = parse("""
        {"type": "heatmap", "series": [
          {"name": "A", "points": [{"x": "Mon", "y": 3}]}
        ]}
        """)
        guard case .failure(let error) = result else {
            Issue.record("should have failed")
            return
        }
        #expect(error.message.contains("heatmap"))
    }

    @Test("Numeric heatmap rows use compact category labels")
    internal func heatmapNumericRowLabels() throws {
        let result = parse("""
        {"type": "heatmap", "series": [
          {"name": "A", "points": [
            {"x": "Mon", "y": 2, "v": 4},
            {"x": "Tue", "y": 2.5, "v": 7}
          ]}
        ]}
        """)
        let spec = try result.get()

        #expect(spec.series[0].points.map(\.row) == ["2", "2.5"])
    }

    @Test("Histogram takes raw values; points degrade to their y values")
    func histogramParses() {
        let fromValues = parse("""
        {"type": "histogram", "bins": 4, "series": [
          {"name": "Latency", "values": [1, 2, 2, 3, 8]}
        ]}
        """)
        guard case .success(let spec) = fromValues else {
            Issue.record("parse failed")
            return
        }
        #expect(spec.isDistribution)
        #expect(spec.bins == 4)
        #expect(spec.series[0].values == [1, 2, 2, 3, 8])

        // A model that emitted points anyway still renders.
        let fromPoints = parse("""
        {"type": "boxplot", "series": [
          {"name": "A", "points": [{"x": 0, "y": 5}, {"x": 1, "y": 7}]}
        ]}
        """)
        guard case .success(let degraded) = fromPoints else {
            Issue.record("degrade parse failed")
            return
        }
        #expect(degraded.series[0].values == [5, 7])
    }

    @Test("Distribution series without values fail with a pointed message")
    func distributionRejectsEmpty() {
        let result = parse("""
        {"type": "histogram", "series": [{"name": "A"}]}
        """)
        guard case .failure(let error) = result else {
            Issue.record("should have failed")
            return
        }
        #expect(error.message.contains("values"))
    }

    @Test("Binning: equal widths, top edge in last bin, Sturges default")
    func binning() {
        let bins = ChartDistribution.bins(for: [0, 1, 2, 3, 4, 5, 6, 7, 8, 10], count: 5)
        #expect(bins.count == 5)
        #expect(bins.map(\.count).reduce(0, +) == 10)
        // Swift Charts keys each bar by its lower edge and plots it at the
        // center of the interval, so both presentation projections are part of
        // the binning contract rather than incidental view arithmetic.
        #expect(bins[0].id == bins[0].lowerBound)
        #expect(bins[0].midpoint == 1)
        // Top edge value (10) lands in the last bin, not out of range.
        #expect(bins.last?.count ?? 0 > 0)

        // Sturges: ceil(log2(8) + 1) = 4 bins for 8 samples.
        let auto = ChartDistribution.bins(for: [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(auto.count == 4)

        // Degenerate: identical values → one bin holding everything.
        let flat = ChartDistribution.bins(for: [3, 3, 3])
        #expect(flat.count == 1)
        #expect(flat[0].count == 3)
    }

    @Test("Five-number summary uses interpolated quartiles")
    internal func fiveNumber() throws {
        let f = try #require(ChartDistribution.fiveNumber(for: [7, 1, 3, 5]))
        #expect(f.min == 1)
        #expect(f.max == 7)
        #expect(f.median == 4)   // (3+5)/2
        #expect(f.q1 == 2.5)     // R-7 interpolation
        #expect(f.q3 == 5.5)
        #expect(ChartDistribution.fiveNumber(for: []) == nil)
    }
}

@Suite("Waterfall")
struct WaterfallTests {

    @Test("Waterfall parses with total markers (y optional on totals)")
    func parses() {
        let result = ChartSpec.parse("""
        {"type": "waterfall", "title": "Q2 Bridge", "series": [
          {"name": "Bridge", "points": [
            {"x": "Revenue", "y": 500},
            {"x": "COGS", "y": -180},
            {"x": "Gross profit", "total": true},
            {"x": "Opex", "y": -220},
            {"x": "Net", "total": true}
          ]}
        ]}
        """)
        guard case .success(let spec) = result else {
            Issue.record("parse failed")
            return
        }
        #expect(spec.type == .waterfall)
        #expect(spec.series[0].points[2].isTotal)
        #expect(spec.series[0].points[2].y == 0)   // omitted y defaults
    }

    @Test("Segments compute running levels; totals span from zero")
    func segments() {
        let points = [
            ChartPoint(x: .label("Revenue"), y: 500),
            ChartPoint(x: .label("COGS"), y: -180),
            ChartPoint(x: .label("Gross"), y: 0, isTotal: true),
            ChartPoint(x: .label("Opex"), y: -220),
            ChartPoint(x: .label("Net"), y: 0, isTotal: true),
        ]
        let segments = ChartWaterfall.segments(for: points)
        #expect(segments[0].start == 0 && segments[0].end == 500)
        #expect(segments[0].id == "Revenue")
        #expect(segments[1].start == 500 && segments[1].end == 320)   // fall
        #expect(!segments[1].isRise)
        #expect(segments[2].isTotal && segments[2].start == 0 && segments[2].end == 320)
        #expect(segments[3].end == 100)
        #expect(segments[4].isTotal && segments[4].end == 100)
    }

    @Test("Duplicate step labels get disambiguated, not collapsed")
    func duplicateLabels() {
        let points = [
            ChartPoint(x: .label("Adjustment"), y: 10),
            ChartPoint(x: .label("Adjustment"), y: -4),
        ]
        let segments = ChartWaterfall.segments(for: points)
        #expect(segments.count == 2)
        #expect(segments[0].label != segments[1].label)
        #expect(segments[1].end == 6)
    }
}

@Suite("Timeline")
internal struct TimelineTests {

    @Test("Spec parses bars, milestones, lanes; drops unparseable items")
    internal func parsing() throws {
        let spec = try #require(TimelineSpec.parse("""
        {"title": "Q3", "items": [
          {"label": "Design", "start": "2026-07-01", "end": "2026-07-14", "lane": "Product", "group": "done"},
          {"label": "Build", "start": "2026-07-10", "end": "2026-08-15", "lane": "Eng"},
          {"label": "GA", "at": "2026-08-20", "lane": "Launch"},
          {"label": "Backwards", "start": "2026-08-01", "end": "2026-07-01"},
          {"label": "", "start": "2026-07-01", "end": "2026-07-02"},
          {"label": "No dates"}
        ]}
        """))
        #expect(spec.items.count == 3)
        #expect(spec.items[2].isMilestone)
        #expect(spec.items[2].start == spec.items[2].end)
        #expect(spec.lanes == ["Product", "Eng", "Launch"])
        #expect(spec.groups == ["done"])
        #expect(TimelineSpec.parse("{\"items\": []}") == nil)
        #expect(TimelineSpec.parse("{\"items\": [") == nil)
    }

    @Test("Date range spans min start to max end")
    internal func range() throws {
        let spec = try #require(TimelineSpec.parse("""
        {"items": [
          {"label": "A", "start": "2026-07-10", "end": "2026-07-20"},
          {"label": "B", "start": "2026-07-01", "end": "2026-07-05"}
        ]}
        """))
        let range = try #require(spec.dateRange)
        #expect(range.lowerBound == TimelineSpec.parseDate("2026-07-01"))
        #expect(range.upperBound == TimelineSpec.parseDate("2026-07-20"))
    }

    @Test("An empty spec has no presentation domain")
    internal func emptySpecPresentationDomain() {
        let spec = TimelineSpec(title: nil, items: [])

        #expect(spec.lanes.isEmpty)
        #expect(spec.groups.isEmpty)
        #expect(spec.dateRange == nil)
    }

    @Test("Items expose stable lane-scoped identity and elapsed duration")
    internal func itemIdentityAndDuration() throws {
        let spec = try #require(TimelineSpec.parse("""
        {"items": [
          {"label": "Build", "start": "2026-07-10T12:00:00Z", "end": "2026-07-10T14:30:00Z", "lane": "Eng"}
        ]}
        """))
        let item = try #require(spec.items.first)

        #expect(item.id == "Eng|Build")
        #expect(item.duration == 2.5 * 60 * 60)
    }

    @Test("Single milestone pads the axis instead of collapsing")
    internal func singleInstant() throws {
        let spec = try #require(TimelineSpec.parse("""
        {"items": [{"label": "GA", "at": "2026-08-20"}]}
        """))
        let range = try #require(spec.dateRange)
        #expect(range.upperBound > range.lowerBound)
    }

    @Test("Dates parse as yyyy-MM-dd and full ISO-8601")
    func dates() {
        #expect(TimelineSpec.parseDate("2026-07-01") != nil)
        #expect(TimelineSpec.parseDate("2026-07-01T14:30:00Z") != nil)
        #expect(TimelineSpec.parseDate("2026-07-01T14:30:00.250Z") != nil)
        #expect(TimelineSpec.parseDate("July 1") == nil)
        #expect(TimelineSpec.parseDate("2026-13-99") == nil)
    }

    @Test("Fence routing: JSON timeline/gantt is ours, mermaid text falls through")
    func fenceRouting() {
        #expect(MarkdownParser.isTimelineBlock(language: "timeline", code: "{\"items\": []}"))
        #expect(MarkdownParser.isTimelineBlock(language: " Gantt ", code: "  {\"items\": []}"))
        // Mermaid timeline/gantt syntax is line-oriented — falls through.
        #expect(!MarkdownParser.isTimelineBlock(language: "timeline", code: "title History of Social Media"))
        #expect(!MarkdownParser.isTimelineBlock(language: "gantt", code: "dateFormat YYYY-MM-DD"))
        #expect(!MarkdownParser.isTimelineBlock(language: "chart", code: "{\"items\": []}"))
    }
}

@Suite("Sankey")
struct SankeyTests {

    @Test("Spec parses links; drops self-loops, zero/negative values")
    func parsing() {
        let spec = SankeySpec.parse("""
        {"title": "Budget", "links": [
          {"from": "Revenue", "to": "Eng", "value": 400},
          {"from": "Revenue", "to": "Revenue", "value": 50},
          {"from": "Eng", "to": "Salaries", "value": 0},
          {"from": "Eng", "to": "Cloud", "value": -3},
          {"from": "Eng", "to": "Salaries", "value": 320}
        ], "nodes": [
          {"name": "Revenue", "group": "income"},
          {"name": "Eng", "group": "expense"},
          {"name": "Salaries", "group": "expense"}
        ]}
        """)!
        #expect(spec.links.count == 2)
        #expect(spec.nodeOrder == ["Revenue", "Eng", "Salaries"])
        #expect(spec.groupNames == ["income", "expense"])
        #expect(SankeySpec.parse("{\"links\": []}") == nil)
        #expect(SankeySpec.parse("{\"links\": [") == nil)
    }

    @Test("Layout assigns topological columns and proportional spans")
    func layout() {
        let spec = SankeySpec.parse("""
        {"links": [
          {"from": "A", "to": "B", "value": 60},
          {"from": "A", "to": "C", "value": 40},
          {"from": "B", "to": "D", "value": 60},
          {"from": "C", "to": "D", "value": 40}
        ]}
        """)!
        let result = SankeyLayout.layout(spec)
        #expect(result.columnCount == 3)
        #expect(result.nodes.map(\.id) == ["A", "B", "C", "D"])
        #expect(result.ribbons.map(\.id) == ["A→B", "A→C", "B→D", "C→D"])
        let byName = Dictionary(uniqueKeysWithValues: result.nodes.map { ($0.name, $0) })
        #expect(byName["A"]!.column == 0)
        #expect(byName["B"]!.column == 1 && byName["C"]!.column == 1)
        #expect(byName["D"]!.column == 2)
        // A and D both carry the full 100; equal spans at global scale.
        let spanA = byName["A"]!.y1 - byName["A"]!.y0
        let spanD = byName["D"]!.y1 - byName["D"]!.y0
        #expect(abs(spanA - spanD) < 0.001)
        // B (60) is 1.5x C (40).
        let spanB = byName["B"]!.y1 - byName["B"]!.y0
        let spanC = byName["C"]!.y1 - byName["C"]!.y0
        #expect(abs(spanB / spanC - 1.5) < 0.01)
        // Ribbons stack without overlap on A's out edge.
        let ribbonsFromA = result.ribbons.filter { $0.from == "A" }
        #expect(abs(ribbonsFromA[0].sourceY1 - ribbonsFromA[1].sourceY0) < 0.001)
    }

    @Test("Fence routing: JSON sankey is ours, mermaid CSV falls through")
    func fenceRouting() {
        #expect(MarkdownParser.isSankeyBlock(language: "sankey", code: "{\"links\": []}"))
        #expect(MarkdownParser.isSankeyBlock(language: " Sankey ", code: "  {\"links\": []}"))
        // Mermaid sankey syntax is CSV lines — must fall through to mermaid.
        #expect(!MarkdownParser.isSankeyBlock(language: "sankey", code: "Revenue,Engineering,400"))
        #expect(!MarkdownParser.isSankeyBlock(language: "chart", code: "{\"links\": []}"))
    }

    @Test("Cycles terminate instead of hanging")
    func cycles() {
        let spec = SankeySpec.parse("""
        {"links": [
          {"from": "A", "to": "B", "value": 10},
          {"from": "B", "to": "A", "value": 5}
        ]}
        """)!
        let result = SankeyLayout.layout(spec)
        #expect(result.nodes.count == 2)          // completed, didn't spin
        #expect(result.columnCount >= 2)
    }
}
