import Foundation

/// JSON contract for ```graph fenced blocks — node-link diagrams (dependency
/// graphs, service topologies, social networks) laid out force-directed:
/// ```json
/// {
///   "title": "optional",
///   "directed": true,
///   "nodes": [
///     {"id": "api", "label": "API Server", "group": "backend",
///      "kind": "service", "type": "http", "size": 2}
///   ],
///   "edges": [
///     {"from": "api", "to": "db", "label": "users", "type": "reads", "class": "dataflow"}
///   ]
/// }
/// ```
/// `label` defaults to the id; `group` colors nodes categorically; `size`
/// (0.5–3) scales a node's radius; `directed` defaults to true (arrowheads).
struct NetworkGraphSpec: Decodable {
    internal struct NodeLegendEntry: Equatable {
        internal let kind: String
        internal let type: String
    }

    internal struct EdgeLegendEntry: Equatable {
        internal let type: String
        internal let edgeClass: String?
    }

    struct Node: Decodable, Identifiable {
        let id: String
        let label: String
        let group: String?
        internal let kind: String?
        internal let type: String?
        let size: Double

        private enum CodingKeys: String, CodingKey {
            case id, label, group, kind, type, size
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
            group = try c.decodeIfPresent(String.self, forKey: .group)
            kind = try c.decodeIfPresent(String.self, forKey: .kind)
            type = try c.decodeIfPresent(String.self, forKey: .type)
            let raw = try c.decodeIfPresent(Double.self, forKey: .size) ?? 1
            size = min(3, max(0.5, raw))
        }
    }

    struct Edge: Decodable {
        let from: String
        let to: String
        let label: String?
        internal let type: String?
        internal let edgeClass: String?

        private enum CodingKeys: String, CodingKey {
            case from, to, label, type
            case edgeClass = "class"
        }
    }

    let title: String?
    let directed: Bool
    let nodes: [Node]
    let edges: [Edge]

    private enum CodingKeys: String, CodingKey {
        case title, directed, nodes, edges
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        directed = try c.decodeIfPresent(Bool.self, forKey: .directed) ?? true
        let rawNodes = try c.decode([Node].self, forKey: .nodes)
        let rawEdges = try c.decodeIfPresent([Edge].self, forKey: .edges) ?? []

        // Dedupe nodes by id (models repeat them); drop edges whose
        // endpoints don't exist rather than failing the whole graph.
        var seen = Set<String>()
        nodes = rawNodes.filter { seen.insert($0.id).inserted }
        let ids = seen
        edges = rawEdges.filter { ids.contains($0.from) && ids.contains($0.to) }
    }

    /// Distinct groups in first-appearance order (drives the legend).
    var groups: [String] {
        var seen = Set<String>()
        return nodes.compactMap(\.group).filter { seen.insert($0).inserted }
    }

    /// Runtime-style legend rows for the typed node roles actually present.
    internal var nodeLegend: [NodeLegendEntry] {
        var seen = Set<String>()
        return nodes.compactMap { node in
            guard let kind = node.kind, let type = node.type else { return nil }
            let key = "\(kind)\u{0}\(type)"
            guard seen.insert(key).inserted else { return nil }
            return NodeLegendEntry(kind: kind, type: type)
        }
    }

    /// Typed edge rows actually present, preserving first appearance order.
    internal var edgeLegend: [EdgeLegendEntry] {
        var seen = Set<String>()
        return edges.compactMap { edge in
            guard let type = edge.type else { return nil }
            let key = "\(type)\u{0}\(edge.edgeClass ?? "")"
            guard seen.insert(key).inserted else { return nil }
            return EdgeLegendEntry(type: type, edgeClass: edge.edgeClass)
        }
    }

    /// Identity for layout memoization: node ids + edge endpoints are the
    /// only inputs the force sim reads (labels/groups only affect drawing).
    var cacheKey: String {
        var hasher = Hasher()
        for node in nodes { hasher.combine(node.id) }
        for edge in edges {
            hasher.combine(edge.from)
            hasher.combine(edge.to)
        }
        return String(hasher.finalize())
    }

    /// Parse runs in body (re-evaluated per state change) — memoized.
    private static let parseMemo = RenderMemo<NetworkGraphSpec?>(limit: 16)

    static func parse(_ json: String) -> NetworkGraphSpec? {
        parseMemo.value(for: json) {
            guard let data = json.data(using: .utf8) else { return nil }
            let spec: NetworkGraphSpec
            do {
                spec = try JSONDecoder().decode(NetworkGraphSpec.self, from: data)
            } catch {
                return nil
            }
            guard !spec.nodes.isEmpty else { return nil }
            return spec
        }
    }
}

/// Pure runtime-graph semantic classification shared by drawing and tests.
internal enum NetworkGraphVisualSemantics {
    internal enum EdgeAppearance: Equatable {
        case dataflow, delivery, containment, authority, control, generic

        internal var isDashed: Bool {
            self == .containment || self == .authority || self == .control
        }

        internal var showsArrow: Bool { self != .containment }
    }

    internal static func appearance(for edge: NetworkGraphSpec.Edge) -> EdgeAppearance {
        switch edge.edgeClass?.lowercased() {
        case "dataflow": return .dataflow
        case "delivery": return .delivery
        case "containment": return .containment
        case "authority": return .authority
        case "control": return .control
        default: break
        }
        switch edge.type?.lowercased() {
        case "reads", "writes", "feeds": return .dataflow
        case "delivers", "delivery": return .delivery
        case "hosts", "contains", "containment": return .containment
        case "authorizes", "authority", "owns", "governs": return .authority
        case "controls", "control": return .control
        default: return .generic
        }
    }
}

/// Typed graph metadata consumed by the interactive artifact renderer. Keeping
/// this adapter separate from `WikiGraph` prevents that generic model from
/// erasing direction, node roles, and edge classes on the model-artifact path.
internal struct NetworkGraphInteractiveSemantics {
    private let spec: NetworkGraphSpec

    internal init(spec: NetworkGraphSpec) {
        self.spec = spec
    }

    internal var directed: Bool { spec.directed }
    internal var nodeLegend: [NetworkGraphSpec.NodeLegendEntry] { spec.nodeLegend }
    internal var edgeLegend: [NetworkGraphSpec.EdgeLegendEntry] { spec.edgeLegend }

    internal func node(id: String) -> NetworkGraphSpec.Node? {
        spec.nodes.first { $0.id == id }
    }

    internal func edge(at index: Int) -> NetworkGraphSpec.Edge? {
        guard spec.edges.indices.contains(index) else { return nil }
        return spec.edges[index]
    }

    internal func appearance(at index: Int) -> NetworkGraphVisualSemantics.EdgeAppearance? {
        edge(at: index).map(NetworkGraphVisualSemantics.appearance(for:))
    }
}

// MARK: - Static force layout

/// One-shot force-directed layout: runs the same charge/spring/center
/// simulation as the wiki graph, but to convergence at parse time instead of
/// ticking live — a chat block should settle once and hold still.
enum NetworkGraphLayout {

    struct PlacedNode: Identifiable {
        let node: NetworkGraphSpec.Node
        let position: CGPoint
        var id: String { node.id }
    }

    struct Result {
        let placed: [PlacedNode]
        let size: CGSize
        let positions: [String: CGPoint]
    }

    /// Layout is deterministic in (spec, width) — memoize on both. The force
    /// sim is 300 O(n²) iterations; running it inside `body` (GeometryReader
    /// closure + the height precompute) executed it twice per render and
    /// made the artifact pane visibly laggy.
    private static let memo = RenderMemo<Result>(limit: 16)

    /// `fitHeight` — when the host is a fixed-height viewport (a model pane),
    /// the layout scales down to fit inside it and centers vertically, instead
    /// of reporting an intrinsic height taller than the pane.
    internal static func layout(_ spec: NetworkGraphSpec, width: CGFloat, fitHeight: CGFloat? = nil) -> Result {
        memo.value(for: "\(spec.cacheKey)|w:\(Int(width))|h:\(fitHeight.map { Int($0) } ?? -1)") {
            computeLayout(spec, width: width, fitHeight: fitHeight)
        }
    }

    /// Deterministic layout for `spec` targeting roughly `width` points.
    /// Seeded ring start (stable across re-renders of the same spec) +
    /// 300 settle iterations, then normalized into a padded bounding box.
    private static func computeLayout(_ spec: NetworkGraphSpec, width: CGFloat, fitHeight: CGFloat? = nil) -> Result {
        let n = spec.nodes.count
        let indexOf = Dictionary(uniqueKeysWithValues: spec.nodes.enumerated().map { ($1.id, $0) })
        let links: [(Int, Int)] = spec.edges.compactMap {
            guard let s = indexOf[$0.from], let t = indexOf[$0.to] else { return nil }
            return (s, t)
        }

        // Seeded ring start: radius grows with node count so big graphs
        // don't start collapsed.
        let ringRadius = max(80, Double(n) * 14)
        var xs = [Double](repeating: 0, count: n)
        var ys = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let angle = 2 * .pi * Double(i) / Double(max(1, n))
            xs[i] = ringRadius * cos(angle)
            ys[i] = ringRadius * sin(angle)
        }

        // Force constants scaled to node count; tuned against the wiki
        // simulation's feel but biased to converge fast.
        let charge = 6000.0
        let springLength = 110.0
        let spring = 0.06
        let centerPull = 0.02
        var alpha = 1.0

        guard n > 1 else {
            let boxH = fitHeight ?? 180
            let placed = spec.nodes.map { PlacedNode(node: $0, position: CGPoint(x: width / 2, y: boxH / 2)) }
            return Result(placed: placed, size: CGSize(width: width, height: boxH),
                          positions: Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0.position) }))
        }

        // Pair-visits per settle iteration: the O(n²) repulsion inner loop.
        // Tallied once per iteration (not per pair) so even the instrumented
        // build adds no locked call inside the hot loop. This is the dominant
        // cost and the number the ratchet defends — swap this sim for a
        // Barnes-Hut approximation and the count drops, which the floor allows.
        let pairsPerIteration = n * (n - 1) / 2
        var settleIterations = 0
        for _ in 0..<300 {
            settleIterations += 1
            var fx = [Double](repeating: 0, count: n)
            var fy = [Double](repeating: 0, count: n)
            // Pairwise repulsion.
            for i in 0..<n {
                for j in (i + 1)..<n {
                    let dx = xs[i] - xs[j], dy = ys[i] - ys[j]
                    let distSq = max(0.01, dx * dx + dy * dy)
                    let force = min(charge / distSq, 40)
                    let dist = distSq.squareRoot()
                    fx[i] += dx / dist * force; fy[i] += dy / dist * force
                    fx[j] -= dx / dist * force; fy[j] -= dy / dist * force
                }
            }
            // Spring attraction along edges.
            for (s, t) in links {
                let dx = xs[t] - xs[s], dy = ys[t] - ys[s]
                let dist = max(0.01, (dx * dx + dy * dy).squareRoot())
                let force = (dist - springLength) * spring
                fx[s] += dx / dist * force; fy[s] += dy / dist * force
                fx[t] -= dx / dist * force; fy[t] -= dy / dist * force
            }
            // Centering.
            let meanX = xs.reduce(0, +) / Double(n)
            let meanY = ys.reduce(0, +) / Double(n)
            for i in 0..<n {
                fx[i] -= meanX * centerPull
                fy[i] -= meanY * centerPull
            }
            for i in 0..<n {
                xs[i] += fx[i] * alpha
                ys[i] += fy[i] * alpha
            }
            alpha *= 0.985
            if alpha < 0.02 { break }
        }
        // Repulsion pair-visits actually performed (respects the early break).
        PerfCounter.add("graph.forceSim", settleIterations * pairsPerIteration)

        // Normalize into a padded box; scale down (never up) to fit width —
        // and the fit height too, when the host constrains it.
        let pad = 56.0
        // `n > 1` above guarantees both coordinate arrays are non-empty.
        let minX = xs.reduce(.infinity, Swift.min)
        let maxX = xs.reduce(-.infinity, Swift.max)
        let minY = ys.reduce(.infinity, Swift.min)
        let maxY = ys.reduce(-.infinity, Swift.max)
        let rawW = max(1, maxX - minX)
        let rawH = max(1, maxY - minY)
        var scale = min(1, (Double(width) - pad * 2) / rawW)
        if let fitHeight {
            // Vertical padding shrinks in tight viewports so the fit spends
            // its budget on the graph, not empty margins.
            let vPad = min(pad, max(16, Double(fitHeight) * 0.12))
            scale = min(scale, max(0.05, (Double(fitHeight) - vPad * 2) / rawH))
        }
        let boxW = Double(width)
        let boxH = fitHeight.map(Double.init) ?? rawH * scale + pad * 2
        let offsetX = (boxW - rawW * scale) / 2
        let offsetY = (boxH - rawH * scale) / 2

        let placed = spec.nodes.enumerated().map { i, node in
            PlacedNode(node: node, position: CGPoint(
                x: (xs[i] - minX) * scale + offsetX,
                y: (ys[i] - minY) * scale + offsetY
            ))
        }
        return Result(
            placed: placed,
            size: CGSize(width: boxW, height: boxH),
            positions: Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0.position) })
        )
    }
}
