import Testing
import Foundation
@testable import Portal

@Suite("Diff Line Parser")
internal struct DiffLineParserTests {

    @Test("Classifies unified diff lines; file markers beat +/- prefixes")
    internal func classifiesLines() {
        let diff = """
        diff --git a/foo.swift b/foo.swift
        index 1234567..89abcde 100644
        --- a/foo.swift
        +++ b/foo.swift
        @@ -1,3 +1,4 @@
         let unchanged = 1
        -let removed = 2
        +let added = 2
        +let alsoAdded = 3
        """
        let lines = DiffLine.parse(diff)
        #expect(lines.map(\.kind) == [
            .fileHeader, .fileHeader, .fileHeader, .fileHeader,
            .hunk, .context, .deletion, .addition, .addition,
        ])
        #expect(lines.filter { $0.kind == .addition }.count == 2)
        #expect(lines.filter { $0.kind == .deletion }.count == 1)
    }

    @Test("Bare -/+ diffs without git headers still classify")
    internal func bareDiff() {
        let lines = DiffLine.parse("-old\n+new\n context")
        #expect(lines.map(\.kind) == [.deletion, .addition, .context])
    }
}

@Suite("File Tree Parser")
internal struct FileTreeParserTests {

    @Test("Parses box-drawing trees with correct depths")
    internal func boxDrawing() {
        let tree = """
        portal/
        ├── Sources/
        │   ├── main.swift
        │   └── Views/
        │       └── ChatView.swift
        └── README.md
        """
        let nodes = FileTreeNode.parse(tree)
        #expect(nodes.map(\.name) == ["portal", "Sources", "main.swift", "Views", "ChatView.swift", "README.md"])
        #expect(nodes.map(\.depth) == [0, 1, 2, 2, 3, 1])
        #expect(nodes[0].isDirectory)
        #expect(nodes[1].isDirectory)
        #expect(!nodes[2].isDirectory)
    }

    @Test("Directory inferred from deeper children even without trailing slash")
    internal func inferredDirectory() {
        let nodes = FileTreeNode.parse("""
        src
        ├── lib
        │   └── util.py
        └── app.py
        """)
        #expect(nodes[0].isDirectory)  // src has deeper children
        #expect(nodes[1].isDirectory)  // lib has deeper children
        #expect(!nodes[2].isDirectory) // util.py leaf
    }

    @Test("Plain-indent trees and trailing annotations parse")
    internal func indentAndAnnotations() {
        let nodes = FileTreeNode.parse("""
        project/
          src/
            main.rs  # entry point
          Cargo.toml
        """)
        #expect(nodes.map(\.depth) == [0, 1, 2, 1])
        #expect(nodes[2].name == "main.rs")
        #expect(nodes[2].annotation == "entry point")
    }

    @Test("ASCII connector variants parse")
    internal func asciiConnectors() {
        let nodes = FileTreeNode.parse("""
        root/
        |-- a.txt
        `-- b.txt
        """)
        #expect(nodes.map(\.name) == ["root", "a.txt", "b.txt"])
        #expect(nodes.map(\.depth) == [0, 1, 1])
    }
}

@Suite("Fence Language Routing")
internal struct FenceLanguageRoutingTests {

    @Test("diff/patch and tree fences route to their views")
    internal func routing() {
        #expect(MarkdownParser.isDiffLanguage("diff"))
        #expect(MarkdownParser.isDiffLanguage("patch"))
        #expect(MarkdownParser.isDiffLanguage(" Diff "))
        #expect(!MarkdownParser.isDiffLanguage("swift"))
        #expect(MarkdownParser.isTreeLanguage("tree"))
        #expect(!MarkdownParser.isTreeLanguage("treemap"))  // mermaid type
    }
}

@Suite("Inline Math")
internal struct InlineMathTests {

    @Test("Simple variables and expressions convert to Unicode")
    internal func simpleSpans() {
        #expect(InlineMath.render("coefficient of $x$, square it") == "coefficient of 𝑥, square it")
        #expect(InlineMath.render("$b^2 - 4ac$") == "𝑏² − 4𝑎𝑐")
        #expect(InlineMath.render("$x_1$ and $x_2$") == "𝑥₁ and 𝑥₂")
        #expect(InlineMath.render("$\\pi r^2$") == "π 𝑟²")   // source spacing preserved
        #expect(InlineMath.render("$\\alpha + \\beta$") == "α + β")
    }

    @Test("Currency and unconvertible TeX pass through untouched")
    internal func passthrough() {
        #expect(InlineMath.render("costs $5 and $10 total") == "costs $5 and $10 total")
        #expect(InlineMath.render("$\\frac{a}{b}$") == "$\\frac{a}{b}$")
        #expect(InlineMath.render("no math here") == "no math here")
        // Display math untouched — MathView owns it.
        #expect(InlineMath.render("$$x^2$$") == "$$x^2$$")
    }

    @Test("Unclosed dollar and mixed content stay safe")
    internal func edgeCases() {
        // Unclosed $ passes through.
        #expect(InlineMath.render("price is $99") == "price is $99")
        // First span converts; what remains has one unpaired $ and stays raw.
        #expect(InlineMath.render("$x$ costs $5") == "𝑥 costs $5")
    }

    @Test("Multiplication, brace grouping, and unsupported chars")
    internal func operatorsAndBraces() {
        // '*' inside a span becomes the times sign.
        #expect(InlineMath.render("$a * b$") == "𝑎 × 𝑏")
        // Bare grouping braces flatten away without changing their contents.
        #expect(InlineMath.render("${a+b}$") == "𝑎+𝑏")
        // A brace group on a script converts each member (digits map cleanly).
        #expect(InlineMath.render("$x^{12}$") == "𝑥¹²")
        // Subscript brace group likewise.
        #expect(InlineMath.render("$v_{0n}$") == "𝑣₀ₙ")
        // A character with no Unicode mapping rejects the whole span (passthrough).
        #expect(InlineMath.render("$a@b$") == "$a@b$")
    }
}

@Suite("Stat Tiles")
internal struct StatTileSpecTests {

    @Test("Parses tiles with all fields and defaults")
    internal func fullTile() {
        let spec = StatTileSpec.parse("""
        {"tiles": [
          {"label": "Requests", "value": 128400, "unit": "/day",
           "delta": 12.5, "deltaLabel": "vs last week", "trend": [98, 121, 128]},
          {"label": "Uptime", "value": "99.97%"}
        ]}
        """)
        #expect(spec?.tiles.count == 2)
        #expect(spec?.tiles[0].delta == 12.5)
        #expect(spec?.tiles[0].upIsGood == true)  // default
        #expect(spec?.tiles[1].value.display == "99.97%")
        #expect(spec?.tiles[1].trend == nil)
    }

    @Test("Numeric values auto-compact")
    internal func compactFormatting() {
        #expect(StatTileSpec.TileValue.number(128_400).display == "128.4K")
        #expect(StatTileSpec.TileValue.number(4_200_000).display == "4.2M")
        #expect(StatTileSpec.TileValue.number(2_100_000_000).display == "2.1B")
        #expect(StatTileSpec.TileValue.number(1_284).display == "1,284")   // under 10K stays exact
        #expect(StatTileSpec.TileValue.number(42.5).display == "42.5")
        #expect(StatTileSpec.TileValue.number(7).display == "7")
    }

    @Test("Tile identity follows its visible label")
    internal func tileIdentity() throws {
        let spec = try #require(StatTileSpec.parse(#"{"tiles":[{"label":"Requests","value":128400}]}"#))
        let tile = try #require(spec.tiles.first)

        #expect(tile.id == "Requests")
    }

    @Test("Programmatic tiles preserve presentation metadata and defaults")
    internal func programmaticTileInitialization() {
        let tile = StatTileSpec.Tile(
            label: "Latency",
            value: .number(42.5),
            unit: "ms",
            delta: -3.2,
            deltaLabel: "vs yesterday",
            upIsGood: false,
            trend: [48, 45, 42.5]
        )

        #expect(tile.id == "Latency")
        #expect(tile.value.display == "42.5")
        #expect(tile.unit == "ms")
        #expect(tile.delta == -3.2)
        #expect(tile.deltaLabel == "vs yesterday")
        #expect(!tile.upIsGood)
        #expect(tile.trend == [48, 45, 42.5])

        let minimal = StatTileSpec.Tile(label: "Errors", value: .number(0))
        #expect(minimal.upIsGood)
        #expect(minimal.unit == nil)
        #expect(minimal.delta == nil)
        #expect(minimal.deltaLabel == nil)
        #expect(minimal.trend == nil)
    }

    @Test("Empty or malformed specs return nil")
    internal func malformed() {
        #expect(StatTileSpec.parse("{\"tiles\": []}") == nil)
        #expect(StatTileSpec.parse("not json") == nil)
        #expect(StatTileSpec.parse("{\"tiles\": [{\"label\": \"x\"}]}") == nil)  // missing value
    }
}

// `NetworkGraphView.looksLikeMermaid` is a static on a SwiftUI `View`, whose
// members inherit main-actor isolation from the protocol, so a nonisolated test
// body warns on every call. Everything here is a pure function over a string, so
// running the suite on the main actor costs nothing.
@MainActor
@Suite("Network Graph Spec")
internal struct NetworkGraphSpecTests {

    @Test("Parses nodes/edges; label defaults to id; size clamps")
    internal func parsesSpec() {
        let spec = NetworkGraphSpec.parse("""
        {"title": "Services", "nodes": [
           {"id": "api", "label": "API", "group": "backend", "size": 9},
           {"id": "db", "group": "data", "size": 0.1},
           {"id": "cache"}
         ],
         "edges": [{"from": "api", "to": "db", "label": "reads"},
                   {"from": "api", "to": "cache"}]}
        """)
        #expect(spec?.nodes.count == 3)
        #expect(spec?.nodes[1].label == "db")            // defaults to id
        #expect(spec?.nodes[0].size == 3)                // clamped from 9
        #expect(spec?.nodes[1].size == 0.5)              // clamped from 0.1
        #expect(spec?.directed == true)                  // default
        #expect(spec?.groups == ["backend", "data"])     // nil group excluded
        #expect(spec?.edges.count == 2)
    }


    @Test("Duplicate nodes dedupe; dangling edges drop instead of failing")
    internal func sanitizes() {
        let spec = NetworkGraphSpec.parse("""
        {"nodes": [{"id": "a"}, {"id": "a"}, {"id": "b"}],
         "edges": [{"from": "a", "to": "b"}, {"from": "a", "to": "ghost"}]}
        """)
        #expect(spec?.nodes.count == 2)
        #expect(spec?.edges.count == 1)
    }

    @Test("Empty nodes or malformed JSON return nil")
    internal func malformed() {
        #expect(NetworkGraphSpec.parse("{\"nodes\": []}") == nil)
        #expect(NetworkGraphSpec.parse("graph TD\nA-->B") == nil)
    }

    @Test("Layout is deterministic and places all nodes within bounds")
    internal func layoutDeterministic() throws {
        let spec = try #require(NetworkGraphSpec.parse("""
        {"nodes": [{"id": "a"}, {"id": "b"}, {"id": "c"}, {"id": "d"}],
         "edges": [{"from": "a", "to": "b"}, {"from": "b", "to": "c"},
                   {"from": "c", "to": "d"}, {"from": "d", "to": "a"}]}
        """))
        let first = NetworkGraphLayout.layout(spec, width: 600)
        let second = NetworkGraphLayout.layout(spec, width: 600)
        #expect(first.placed.count == 4)
        for (a, b) in zip(first.placed, second.placed) {
            #expect(a.position == b.position)   // seeded start → same result
        }
        for placed in first.placed {
            #expect(placed.position.x >= 0 && placed.position.x <= 600)
            #expect(placed.position.y >= 0 && placed.position.y <= first.size.height)
        }
        // Connected square should not collapse to a point.
        let xs = first.placed.map(\.position.x)
        let bounds = try #require(xs.min().flatMap { minX in xs.max().map { (minX, $0) } })
        #expect((bounds.1 - bounds.0) > 50)
    }

    @Test("Single-node layout centers the node in intrinsic and fitted canvases")
    internal func singleNodeLayout() throws {
        let spec = try #require(NetworkGraphSpec.parse(#"{"nodes": [{"id": "only"}]}"#))

        let intrinsic = NetworkGraphLayout.layout(spec, width: 600)
        #expect(intrinsic.size == CGSize(width: 600, height: 180))
        #expect(intrinsic.placed.map(\.id) == ["only"])
        #expect(intrinsic.placed.first?.position == CGPoint(x: 300, y: 90))
        #expect(intrinsic.positions["only"] == CGPoint(x: 300, y: 90))

        let fitted = NetworkGraphLayout.layout(spec, width: 400, fitHeight: 240)
        #expect(fitted.size == CGSize(width: 400, height: 240))
        #expect(fitted.placed.first?.position == CGPoint(x: 200, y: 120))
        #expect(fitted.positions["only"] == CGPoint(x: 200, y: 120))
    }

    @Test("Mermaid syntax in a graph fence is detected for rerouting")
    internal func mermaidSniff() {
        #expect(NetworkGraphView.looksLikeMermaid("graph TD\n  A --> B"))
        #expect(NetworkGraphView.looksLikeMermaid("flowchart LR\n  A --> B"))
        #expect(!NetworkGraphView.looksLikeMermaid("{\"nodes\": []}"))
    }

    @Test("Spec projects onto a WikiGraph for the interactive explorer")
    private func wikiGraphProjection() {
        let graph = NetworkGraphSpec.parse("""
        {"nodes": [
           {"id": "api", "label": "API", "group": "backend"},
           {"id": "db"},
           {"id": "cache", "group": "backend"}
         ],
         "edges": [{"from": "api", "to": "db", "label": "reads"},
                   {"from": "api", "to": "cache"}]}
        """)?.wikiGraph
        #expect(graph?.pages.count == 3)
        #expect(graph?.links.count == 2)
        let api = graph?.pages.first { $0.id == "api" }
        #expect(api?.title == "API")
        #expect(api?.type == "backend")        // group → page type (drives color)
        #expect(api?.path == "api")            // selection plane keys on path
        let db = graph?.pages.first { $0.id == "db" }
        #expect(db?.type == "node")            // no group → neutral type
        #expect(db?.tagPath.isEmpty == true)
        let reads = graph?.links.first { $0.target == "db" }
        #expect(reads?.source == "api")
        #expect(reads?.type == "reads")        // edge label → link type
        let unlabeled = graph?.links.first { $0.target == "cache" }
        #expect(unlabeled?.type == "edge")
    }
}

@Suite("Living Artifacts")
internal struct LivingArtifactTests {

    @Test("Map merge unions markers by label; incoming wins conflicts")
    internal func mapMerge() throws {
        let existing = """
        {"id": "bkk", "title": "BKK Apartments", "markers": [
          {"lat": 13.72, "lon": 100.58, "label": "Ekkamai loft", "group": "shortlist", "note": "38k"},
          {"lat": 13.73, "lon": 100.56, "label": "Thonglor 2BR", "group": "viewed"}
        ]}
        """
        let incoming = """
        {"id": "bkk", "markers": [
          {"lat": 13.72, "lon": 100.58, "label": "Ekkamai loft", "group": "rejected", "note": "too loud"},
          {"lat": 13.74, "lon": 100.54, "label": "Ari studio", "group": "shortlist"}
        ]}
        """
        let merged = ArtifactMerge.merge(kind: "map", existing: existing, incoming: incoming)
        let obj = try #require(
            try JSONSerialization.jsonObject(with: Data(merged.utf8)) as? [String: Any]
        )
        let markers = try #require(obj["markers"] as? [[String: Any]])
        #expect(markers.count == 3)  // union: ekkamai (updated) + thonglor (kept) + ari (new)
        let ekkamai = try #require(markers.first { ($0["label"] as? String) == "Ekkamai loft" })
        #expect(ekkamai["group"] as? String == "rejected")   // incoming wins
        #expect(obj["title"] as? String == "BKK Apartments") // carried over
    }

    @Test("Non-map kinds replace wholesale; malformed JSON never bricks")
    internal func replaceAndResilience() {
        #expect(ArtifactMerge.merge(kind: "chart", existing: "{\"a\":1}", incoming: "{\"b\":2}") == "{\"b\":2}")
        // Malformed incoming on a map: incoming passes through (no crash, no brick).
        let out = ArtifactMerge.merge(kind: "map", existing: "{\"markers\":[]}", incoming: "not json")
        #expect(out == "not json")
    }

    @Test("Store upsert merges by id and preserves titles")
    @MainActor
    internal func storeUpsert() throws {
        // Isolated store, NOT `.shared`. This test used to drive the production
        // singleton, and `persistToDisk()` has no test-process guard (unlike
        // `schedulePush` and `remove`'s delete) — so every run wrote "Test Map"
        // into ~/Library/Application Support/portal/artifacts.json under a fresh
        // random id. The deferred `remove` was meant to clean up, but each
        // persist is a detached background task holding its own snapshot, so the
        // upsert's write could land after the remove's and strand the artifact
        // permanently. Six had accumulated in a real store and were showing up
        // in the app's artifact list.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact-upsert-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ArtifactStore(fileURL: dir.appendingPathComponent("artifacts.json"))
        let testID = "test-artifact-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(at: dir) }

        store.upsert(id: testID, kind: "map", title: "Test Map",
                     content: "{\"markers\": [{\"lat\": 1, \"lon\": 2, \"label\": \"a\"}]}")
        // Second upsert with no title must keep the original.
        let updated = store.upsert(id: testID, kind: "map", title: nil,
                     content: "{\"markers\": [{\"lat\": 3, \"lon\": 4, \"label\": \"b\"}]}")
        #expect(updated.title == "Test Map")
        let obj = try #require(
            try JSONSerialization.jsonObject(with: Data(updated.content.utf8)) as? [String: Any]
        )
        let markers = try #require(obj["markers"] as? [[String: Any]])
        #expect(markers.count == 2)  // merged, not replaced
    }

    @Test("MapSpec parses markers and groups")
    internal func mapSpec() {
        let spec = MapSpec.parse("""
        {"id": "bkk", "title": "BKK", "markers": [
          {"lat": 13.72, "lon": 100.58, "label": "A", "group": "shortlist"},
          {"lat": 13.73, "lon": 100.56, "label": "B", "group": "viewed", "note": "n"},
          {"lat": 13.74, "lon": 100.55, "label": "C", "group": "shortlist"}
        ]}
        """)
        #expect(spec?.markers.count == 3)
        #expect(spec?.groups == ["shortlist", "viewed"])
        #expect(spec?.id == "bkk")
        #expect(MapSpec.parse("{\"markers\": []}") == nil)  // empty → nil
    }
}

@Suite("Artifact Diff")
internal struct ArtifactDiffTests {

    @Test("Map diff summarizes added/removed/regrouped markers")
    internal func mapDiff() throws {
        let old = """
        {"markers": [
          {"lat": 1, "lon": 2, "label": "Ekkamai loft", "group": "shortlist", "note": "38k"},
          {"lat": 3, "lon": 4, "label": "Old place", "group": "viewed"}
        ]}
        """
        let new = """
        {"markers": [
          {"lat": 1, "lon": 2, "label": "Ekkamai loft", "group": "rejected", "note": "38k"},
          {"lat": 5, "lon": 6, "label": "Ari studio", "group": "shortlist"}
        ]}
        """
        let lines = try #require(ArtifactDiff.describe(kind: "map", old: old, new: new))
        #expect(lines.contains("Added Ari studio"))
        #expect(lines.contains("Removed Old place"))
        #expect(lines.contains("Ekkamai loft: shortlist → rejected"))
    }

    @Test("Identical content yields no diff; non-map kinds get a size note")
    internal func fallbacks() throws {
        #expect(ArtifactDiff.describe(kind: "map", old: "{}", new: "{}") == nil)
        let lines = try #require(
            ArtifactDiff.describe(kind: "chart", old: "{\"a\":1}", new: "{\"a\":1,\"b\":2}")
        )
        #expect(lines.count == 1)
        #expect(lines[0].contains("+6 chars"))
    }

    @Test("Note-only changes are called out without group noise")
    internal func noteChange() throws {
        let old = "{\"markers\": [{\"lat\":1,\"lon\":2,\"label\":\"A\",\"group\":\"g\",\"note\":\"x\"}]}"
        let new = "{\"markers\": [{\"lat\":1,\"lon\":2,\"label\":\"A\",\"group\":\"g\",\"note\":\"y\"}]}"
        let lines = try #require(ArtifactDiff.describe(kind: "map", old: old, new: new))
        #expect(lines == ["A: note updated"])
    }
}

@Suite("Dataset Kind")
internal struct DatasetKindTests {

    @Test("Spec parses rows, derives columns with key first, stringifies values")
    internal func specParsing() throws {
        let spec = try #require(DatasetSpec.parse("""
        {"key": "login", "rows": [
          {"login": "greg", "commits": 44, "active": true},
          {"login": "amy", "name": "Amy"}
        ]}
        """))
        #expect(spec.key == "login")
        #expect(spec.columns.first == "login")           // key leads derived columns
        #expect(spec.columns.contains("commits"))
        #expect(spec.rows[0]["commits"] == "44")          // numbers stringified
        #expect(DatasetSpec.parse("{\"rows\": []}") == nil && DatasetSpec.parse("{\"rows\": [") == nil)
    }

    @Test("App-side dataset merge mirrors the gateway: union by key, incoming wins")
    internal func merge() throws {
        let old = "{\"key\": \"login\", \"rows\": [{\"login\": \"greg\", \"commits\": 41}, {\"login\": \"amy\", \"commits\": 7}]}"
        let new = "{\"rows\": [{\"login\": \"greg\", \"commits\": 44}, {\"login\": \"new\", \"commits\": 1}]}"
        let merged = ArtifactMerge.merge(kind: "dataset", existing: old, incoming: new)
        let obj = try #require(
            try JSONSerialization.jsonObject(with: Data(merged.utf8)) as? [String: Any]
        )
        let rows = try #require(obj["rows"] as? [[String: Any]])
        #expect(rows.count == 3)
        let greg = try #require(rows.first { ($0["login"] as? String) == "greg" })
        #expect((greg["commits"] as? Int) == 44)
        #expect(obj["key"] as? String == "login")
    }

    @Test("Dataset diff reports added/removed/changed rows by key")
    internal func diff() throws {
        let old = "{\"key\": \"login\", \"rows\": [{\"login\": \"greg\", \"commits\": 41}, {\"login\": \"gone\", \"commits\": 2}]}"
        let new = "{\"key\": \"login\", \"rows\": [{\"login\": \"greg\", \"commits\": 44}, {\"login\": \"fresh\", \"commits\": 1}]}"
        let lines = try #require(ArtifactDiff.describe(kind: "dataset", old: old, new: new))
        #expect(lines.contains("Added fresh"))
        #expect(lines.contains("Removed gone"))
        #expect(lines.contains("greg: commits changed"))
    }
}

@Suite("Artifact Actions")
internal struct ArtifactActionTests {

    @Test("Actions parse; malformed entries drop without breaking the rest")
    internal func parsing() {
        let actions = ArtifactAction.parse([
            ["field": "status", "type": "choice", "options": ["going", "not going"]],
            ["field": "reached_out", "type": "toggle"],
            ["type": "delete"],
            ["type": "choice", "options": ["x"]],          // no field → dropped
            ["field": "f", "type": "choice"],              // no options → dropped
            ["field": "f", "type": "teleport"],            // unknown → dropped
        ] as Any)
        #expect(actions.count == 3)
        #expect(actions[0].kind == .choice && actions[0].options.count == 2)
        #expect(actions[1].kind == .toggle && actions[1].field == "reached_out")
        #expect(actions[2].kind == .delete)
        #expect(ArtifactAction.parse(nil).isEmpty)
        #expect(ArtifactAction.parse("nonsense" as Any).isEmpty)
    }

    @Test("setField updates the matching dataset row by key, case-insensitive")
    internal func setFieldDataset() throws {
        let content = """
        {"key": "name", "rows": [{"name": "Acme Conf", "status": "undecided"}, {"name": "Other", "status": "going"}]}
        """
        let out = try #require(ArtifactActionEngine.setField(
            in: content, kind: "dataset", entryKey: " acme conf ", field: "status", value: "going"
        ))
        let obj = try #require(
            try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any]
        )
        let rows = try #require(obj["rows"] as? [[String: Any]])
        #expect(rows[0]["status"] as? String == "going")
        #expect(rows[1]["status"] as? String == "going")   // untouched
        #expect(ArtifactActionEngine.setField(
            in: content, kind: "dataset", entryKey: "nope", field: "status", value: "x") == nil)
    }

    @Test("setField updates map markers by label")
    internal func setFieldMap() throws {
        let content = """
        {"markers": [{"lat": 1.0, "lon": 2.0, "label": "Ekkamai loft"}]}
        """
        let out = try #require(ArtifactActionEngine.setField(
            in: content, kind: "map", entryKey: "Ekkamai loft", field: "reached_out", value: true
        ))
        #expect(out.contains("\"reached_out\":true"))
    }

    @Test("Action mutation rejects malformed content and unknown artifact kinds")
    internal func mutationRejectsInvalidInputs() {
        #expect(ArtifactActionEngine.setField(
            in: "{not json", kind: "dataset", entryKey: "row", field: "status", value: "done"
        ) == nil)
        #expect(ArtifactActionEngine.markDeleted(
            in: "{\"rows\":[]}", kind: "timeline", entryKey: "event"
        ) == nil)
    }

    @Test("markDeleted tombstones; spec parsers hide tombstoned entries")
    internal func tombstone() throws {
        let content = """
        {"key": "name", "rows": [{"name": "A"}, {"name": "B"}]}
        """
        let out = try #require(ArtifactActionEngine.markDeleted(in: content, kind: "dataset", entryKey: "A"))
        let spec = try #require(DatasetSpec.parse(out))
        #expect(spec.rows.count == 1)
        #expect(spec.rows[0]["name"] == "B")

        let mapContent = """
        {"markers": [{"lat": 1.0, "lon": 2.0, "label": "gone", "_deleted": true},
                     {"lat": 3.0, "lon": 4.0, "label": "kept"}]}
        """
        let mapSpec = try #require(MapSpec.parse(mapContent))
        #expect(mapSpec.markers.count == 1)
        #expect(mapSpec.markers[0].label == "kept")
    }

    @Test("Merge carries tombstones — agent re-emitting a deleted row can't resurrect it")
    internal func tombstoneSurvivesMerge() throws {
        let existing = """
        {"key": "name", "rows": [{"name": "A", "_deleted": true}, {"name": "B"}]}
        """
        let incoming = """
        {"key": "name", "rows": [{"name": "A", "note": "found again!"}, {"name": "C"}]}
        """
        let merged = ArtifactMerge.mergeDataset(existing: existing, incoming: incoming)
        let spec = try #require(DatasetSpec.parse(merged))
        let names = spec.rows.compactMap { $0["name"] }
        #expect(!names.contains("A"))                       // still dead
        #expect(names.contains("B") && names.contains("C"))
        // Explicit un-delete wins:
        let revived = ArtifactMerge.mergeDataset(
            existing: existing,
            incoming: "{\"key\": \"name\", \"rows\": [{\"name\": \"A\", \"_deleted\": false}]}"
        )
        #expect(try #require(DatasetSpec.parse(revived)).rows.contains { $0["name"] == "A" })
    }

    @Test("Map merge carries marker tombstones the same way")
    internal func mapTombstoneSurvivesMerge() throws {
        let existing = """
        {"markers": [{"lat": 1.0, "lon": 2.0, "label": "gone", "_deleted": true}]}
        """
        let incoming = """
        {"markers": [{"lat": 1.0, "lon": 2.0, "label": "gone", "note": "re-listed"},
                     {"lat": 5.0, "lon": 6.0, "label": "new"}]}
        """
        let merged = ArtifactMerge.mergeMap(existing: existing, incoming: incoming)
        let spec = try #require(MapSpec.parse(merged))
        #expect(spec.markers.map(\.label) == ["new"])
    }

    @Test("Action-field values ride on map markers via extra")
    internal func markerExtraFields() throws {
        let content = """
        {"markers": [{"lat": 1.0, "lon": 2.0, "label": "loft", "reached_out": true, "score": 8}]}
        """
        let spec = try #require(MapSpec.parse(content))
        #expect(ArtifactAction.isTruthy(spec.markers[0].extra["reached_out"]))
        #expect(spec.markers[0].extra["score"] == "8")
        #expect(spec.markers[0].extra["label"] == nil)      // typed keys excluded
    }

    @Test("isTruthy accepts bool-ish forms")
    internal func truthy() {
        #expect(ArtifactAction.isTruthy("true"))
        #expect(ArtifactAction.isTruthy("1"))
        #expect(!ArtifactAction.isTruthy("false"))
        #expect(!ArtifactAction.isTruthy("0"))
        #expect(!ArtifactAction.isTruthy(nil))
        #expect(!ArtifactAction.isTruthy("going"))
    }
}

@Suite("Ensemble Model")
internal struct EnsembleModelTests {

    internal static let fixture = """
    {"id": "bkk-life", "title": "Bangkok Base",
     "entities": {
       "apartments": {"key": "name", "items": [
         {"name": "Seed Mingle", "lat": 13.716, "lon": 100.54, "rent": 22000, "status": "interested"},
         {"name": "Ghost Apt", "_deleted": true},
         {"name": "Fuse", "lat": 13.71, "lon": 100.541, "rent": 15000}]},
       "gyms": {"key": "name", "items": [{"name": "FelixMuayThai", "lat": 13.729, "lon": 100.539}]}
     },
     "relations": [
       {"from": "apartments/Seed Mingle", "to": "gyms/FelixMuayThai", "type": "walkable", "note": "8 min"},
       {"from": "apartments/Ghost Apt", "to": "gyms/FelixMuayThai", "type": "walkable"},
       {"from": "apartments/Fuse", "to": "nowhere/x", "type": "broken"}
     ],
     "views": [
       {"type": "map"},
       {"type": "table", "entities": ["apartments"], "columns": ["name", "rent", "status"]},
       {"type": "graph"},
       {"type": "chart", "chart": "bar", "entities": ["apartments"], "x": "name", "y": "rent"}
     ],
     "actions": {"apartments": [{"field": "status", "type": "choice", "options": ["interested", "viewed"]}, {"type": "delete"}]}}
    """

    @Test("Spec parses sets, filters tombstones, drops broken-set relations")
    internal func parsing() {
        let spec = ModelSpec.parse(Self.fixture)!
        #expect(spec.entitySets.count == 2)
        let apartments = spec.entitySet(named: "apartments")!
        #expect(apartments.items.count == 2)                 // ghost filtered
        #expect(spec.relations.count == 2)                   // broken-set ref dropped
        #expect(spec.views.count == 4)
        // View identity includes declaration position, so two projections of
        // the same kind remain distinct when SwiftUI renders them in ForEach.
        #expect(spec.views.map(\.id) == ["0:map", "1:table", "2:graph", "3:chart"])
        #expect(spec.actions["apartments"]?.count == 2)
        #expect(ModelSpec.parse("{\"entities\": {}}") == nil && ModelSpec.parse("{\"entities\":") == nil)
    }

    @Test("Entity refs parse and resolve case-insensitively")
    internal func refs() {
        let spec = ModelSpec.parse(Self.fixture)!
        let ref = ModelSpec.EntityRef("apartments/seed mingle")!
        #expect(spec.item(for: ref)?["rent"] == "22000")
        #expect(spec.relations(touching: ref).count == 1)
        #expect(ModelSpec.EntityRef("noslash") == nil)
    }

    @Test("Relation identity composes normalized endpoints and type")
    internal func relationIdentity() throws {
        let spec = try #require(ModelSpec.parse(Self.fixture))
        let relation = try #require(spec.relations.first)
        #expect(relation.id == "apartments/seed mingle→gyms/felixmuaythai:walkable")
    }

    @Test("Map projection: coordinates become markers grouped by set")
    internal func mapProjection() {
        let spec = ModelSpec.parse(Self.fixture)!
        let json = ModelProjections.mapJSON(spec: spec, view: spec.views[0])!
        let mapSpec = MapSpec.parse(json)!
        #expect(mapSpec.markers.count == 3)                  // 2 apartments + 1 gym
        #expect(Set(mapSpec.markers.compactMap(\.group)) == ["apartments", "gyms"])
    }

    @Test("Graph projection: entities as nodes, relations as edges, tombstoned endpoints dropped")
    internal func graphProjection() {
        let spec = ModelSpec.parse(Self.fixture)!
        let view = spec.views[2]
        let json = ModelProjections.graphJSON(spec: spec, view: view)!
        let graph = NetworkGraphSpec.parse(json)!
        #expect(graph.nodes.count == 3)
        #expect(graph.edges.count == 1)                      // ghost + broken edges dropped
        #expect(!graph.directed)                             // legacy model graphs stay undirected
        #expect(graph.nodes.allSatisfy { $0.kind == nil && $0.type == nil })
        #expect(graph.edges[0].label == "walkable")
        #expect(graph.edges[0].type == nil)
        #expect(graph.edges[0].edgeClass == nil)
    }


    @Test("Chart projection: one series per set, y from field")
    internal func chartProjection() {
        let spec = ModelSpec.parse(Self.fixture)!
        let json = ModelProjections.chartJSON(spec: spec, view: spec.views[3])!
        guard case .success(let chart) = ChartSpec.parse(json) else {
            Issue.record("chart projection did not parse")
            return
        }
        #expect(chart.series.count == 1)
        #expect(chart.series[0].points.count == 2)
    }

    @Test("Default views: map + table (+ graph when relations)")
    internal func defaultViews() {
        let spec = ModelSpec.parse("""
        {"entities": {"things": {"key": "id", "items": [{"id": "a", "lat": 1.0, "lon": 2.0}]}},
         "relations": [{"from": "things/a", "to": "things/a", "type": "self"}]}
        """)!
        #expect(spec.views.map(\.kind) == [.map, .table, .graph])
    }

    @Test("Kanban view projects model entities and routes moves into the configured field")
    internal func kanbanProjectionAndMove() throws {
        let content = """
        {"entities": {"work": {"key": "id", "items": [
           {"id": "PORT-1", "title": "Build board", "status": "Doing", "tag": "feat", "assignee": "ethen"},
           {"id": "PORT-2", "title": "Ship board", "status": "Todo"}]}},
         "views": [
           {"type": "markdown", "text": "## Sprint goal"},
           {"type": "kanban", "entities": ["work"], "column": "status",
            "columns": ["Todo", "Doing", "Done"]},
           {"type": "markdown", "text": "## Decision log"}
         ]}
        """

        let spec = try #require(ModelSpec.parse(content))
        #expect(spec.views.map(\.kind) == [.markdown, .kanban, .markdown])
        let view = spec.views[1]
        #expect(view.columnField == "status")
        let json = try #require(ModelProjections.kanbanJSON(spec: spec, view: view))
        let board = try #require(KanbanSpec.parse(json))
        #expect(board.columns == ["Todo", "Doing", "Done"])
        #expect(board.cards.map(\.id) == ["work/PORT-1", "work/PORT-2"])
        #expect(board.cards.map(\.title) == ["Build board", "Ship board"])
        #expect(board.cards[0].extra.contains { $0.key == "assignee" && $0.value == "ethen" })

        let moved = try #require(ArtifactActionEngine.setField(
            in: content, kind: "model", entryKey: board.cards[0].id,
            field: view.columnField, value: "Done"
        ))
        #expect(ModelSpec.parse(moved)?.item(for: .init(set: "work", key: "PORT-1"))?["status"] == "Done")
    }

    @Test("Model merge: per-set union by key, tombstone carry, relations by triple")
    internal func merge() {
        let existing = """
        {"entities": {"apartments": {"key": "name", "items": [
           {"name": "A", "_deleted": true}, {"name": "B", "status": "viewed"}]}},
         "relations": [{"from": "apartments/B", "to": "apartments/A", "type": "near"}]}
        """
        let incoming = """
        {"entities": {"apartments": {"key": "name", "items": [
           {"name": "A", "rent": 999}, {"name": "C"}]},
           "gyms": {"key": "name", "items": [{"name": "Felix"}]}},
         "relations": [{"from": "apartments/B", "to": "apartments/A", "type": "near", "note": "updated"},
                       {"from": "apartments/C", "to": "gyms/Felix", "type": "walkable"}]}
        """
        let merged = ArtifactMerge.merge(kind: "model", existing: existing, incoming: incoming)
        let spec = ModelSpec.parse(merged)!
        let apartments = spec.entitySet(named: "apartments")!
        let names = apartments.items.compactMap { $0["name"] }
        #expect(!names.contains("A"))                        // tombstone carried
        #expect(names.contains("B") && names.contains("C"))  // untouched + new survive
        #expect(spec.entitySet(named: "gyms") != nil)        // new set added
        #expect(spec.relations.count == 2)                   // triple-deduped, note updated
        #expect(spec.relations.contains { $0.type == "near" })
    }

    @Test("Action engine routes set/key refs into entity items")
    internal func actionEngine() {
        let out = ArtifactActionEngine.setField(
            in: Self.fixture, kind: "model", entryKey: "apartments/Fuse",
            field: "status", value: "viewed"
        )!
        let spec = ModelSpec.parse(out)!
        #expect(spec.item(for: .init(set: "apartments", key: "fuse"))?["status"] == "viewed")

        let deleted = ArtifactActionEngine.markDeleted(
            in: Self.fixture, kind: "model", entryKey: "apartments/Fuse"
        )!
        #expect(ModelSpec.parse(deleted)!.entitySet(named: "apartments")!.items.count == 1)
        #expect(ArtifactActionEngine.setField(
            in: Self.fixture, kind: "model", entryKey: "nope/x", field: "f", value: 1) == nil)
    }

    @Test("Fence routing recognizes model")
    internal func routing() {
        #expect(MarkdownParser.isModelLanguage("model"))
        #expect(MarkdownParser.isModelLanguage(" Model "))
        #expect(!MarkdownParser.isModelLanguage("mode"))
    }
}

@Suite("Model Markdown Views")
internal struct ModelMarkdownViewTests {

    @Test("Markdown views parse in declaration order; empty text drops")
    internal func parsing() {
        let spec = ModelSpec.parse("""
        {"entities": {"things": {"key": "id", "items": [{"id": "a"}]}},
         "views": [
           {"type": "markdown", "text": "## Header"},
           {"type": "table"},
           {"type": "markdown", "text": "   "},
           {"type": "markdown", "text": "### Notes"}
         ]}
        """)!
        #expect(spec.views.map(\.kind) == [.markdown, .table, .markdown])
        #expect(spec.views[0].text == "## Header")
        #expect(spec.views[2].text == "### Notes")
    }

    @Test("Two same-kind views get distinct ids (ForEach identity)")
    internal func distinctIDs() {
        let spec = ModelSpec.parse("""
        {"entities": {"things": {"key": "id", "items": [{"id": "a"}]}},
         "views": [{"type": "markdown", "text": "one"}, {"type": "markdown", "text": "two"}]}
        """)!
        #expect(Set(spec.views.map(\.id)).count == 2)
    }
}

@Suite("Mermaid Graph Parser")
internal struct MermaidGraphParserTests {

    @Test("Recognizes supported fenced diagrams and rejects unsupported or trivial input")
    internal func explorationEligibility() {
        #expect(MermaidGraphParser.canExplore("```mermaid\nflowchart LR\nA --> B\n```"))
        #expect(MermaidGraphParser.canExplore("  MINDMAP;\n  root\n    child"))
        #expect(!MermaidGraphParser.canExplore("sequenceDiagram\nA->>B: hello"))
        #expect(MermaidGraphParser.parse("graph TD\nA") == nil)
    }

    @Test("Parses labeled, grouped flowchart nodes without duplicating edges")
    internal func flowchart() throws {
        let graph = try #require(MermaidGraphParser.parse("""
        ```mermaid
        flowchart LR
          subgraph API [API Layer]
            A[Start] & B -->|ready| C((Finish))
            A --> C
          end
        ```
        """))

        #expect(graph.pages.map(\.id) == ["A", "B", "C"])
        #expect(graph.pages.map(\.title) == ["Start", "B", "Finish"])
        #expect(graph.pages.map(\.type) == ["API Layer", "API Layer", "API Layer"])
        #expect(graph.links.map { "\($0.source)->\($0.target)" } == ["A->C", "B->C"])
    }

    @Test("Builds mindmap hierarchy and gives repeated labels stable unique ids")
    internal func mindmap() throws {
        let graph = try #require(MermaidGraphParser.parse("""
        mindmap
          root((Road Map))
            First Child
              Leaf
            First Child
        """))

        #expect(graph.pages.map(\.id) == ["road-map", "first-child", "leaf", "first-child-2"])
        #expect(graph.pages.map(\.type) == ["root", "branch", "leaf", "leaf"])
        #expect(graph.links.map { "\($0.source)->\($0.target)" } == [
            "road-map->first-child",
            "first-child->leaf",
            "road-map->first-child-2",
        ])
    }
}
