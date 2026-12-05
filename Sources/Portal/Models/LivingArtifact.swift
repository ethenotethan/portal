import Foundation

/// A named, persistent artifact the agent maintains across turns and
/// sessions — an arbitrary model, not a message. Any fenced block carrying
/// an `"id"` upserts into the store: a Bangkok apartment map, a comparison
/// table refined over days, an infra graph, a decision doc.
///
/// `kind` is the fence language (map/chart/graph/stats/table/markdown/…);
/// rendering dispatches on it exactly like the chat renderer, and merge
/// behavior is per-kind (ArtifactMerge) — maps merge markers by label,
/// everything else replaces content wholesale (models re-emit full blocks).
struct LivingArtifact: Codable, Equatable, Identifiable {
    let id: String
    var kind: String
    var title: String
    /// The raw fence body (JSON for map/chart/graph/stats, markdown for docs).
    /// Every value derived from it (`maintainerRefs`, `supportsMaintainers`,
    /// `jsonObject`) is parsed at most once per distinct content: the cache is
    /// a reference shared by copies and replaced whenever the content changes.
    internal var content: String {
        didSet { if content != oldValue { derived = LivingArtifactDerived() } }
    }
    var updatedAt: Date
    /// Device that last wrote it (sync conflict visibility, not resolution).
    var updatedBy: String

    /// Server revision number (0 for purely-local artifacts that have
    /// never round-tripped through the gateway).
    var rev: Int = 0

    /// The folder this artifact is filed under; empty = unfiled. Gateway
    /// metadata, not content: filing never appends a revision or moves `rev`,
    /// so sync adopts it on its own (see `ArtifactStore.pull`).
    internal var category: String = ""

    /// First-class action declarations on the artifact record — the source of
    /// truth for HTML artifacts (which can't embed trusted action declarations
    /// inside page code) and for any kind that wants actions expressed outside
    /// the content fence. Excluded from Codable (disk cache): repopulated
    /// from the gateway on next pull.
    internal var topLevelActions: [ArtifactAction] = []
    /// The read side of `topLevelActions`: queries the artifact's page may run
    /// against the gateway (`data-hermes-query`). Same lifecycle — gateway
    /// record only, never the disk cache.
    internal var queries: [ArtifactQuery] = []

    // Explicit memberwise init (required once we add CodingKeys for Codable).
    internal init(id: String, kind: String, title: String, content: String,
                  updatedAt: Date, updatedBy: String, rev: Int = 0,
                  gatewayID: UUID? = nil,
                  topLevelActions: [ArtifactAction] = [],
                  queries: [ArtifactQuery] = [],
                  category: String = "") {
        self.id = id; self.kind = kind; self.title = title
        self.content = content; self.updatedAt = updatedAt
        self.updatedBy = updatedBy; self.rev = rev
        self.gatewayID = gatewayID
        self.topLevelActions = topLevelActions
        self.queries = queries
        self.category = category
    }

    // Custom Codable to exclude topLevelActions (ArtifactAction is not Codable;
    // it's always re-parsed from the gateway response, never from disk).
    /// The backend/gateway that owns this artifact. Nil = pre-scoping artifact
    /// (legacy) or Hermes home gateway. Used to filter the artifact list when
    /// a specific gateway is focused in the UI.
    internal var gatewayID: UUID?

    internal enum CodingKeys: String, CodingKey {
        case id, kind, title, content, updatedAt, updatedBy, rev, gatewayID, category
    }

    internal init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        content = try c.decode(String.self, forKey: .content)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        updatedBy = try c.decode(String.self, forKey: .updatedBy)
        rev = try c.decodeIfPresent(Int.self, forKey: .rev) ?? 0
        gatewayID = try c.decodeIfPresent(UUID.self, forKey: .gatewayID)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        topLevelActions = []
    }

    internal func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        try c.encode(content, forKey: .content)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(updatedBy, forKey: .updatedBy)
        try c.encode(rev, forKey: .rev)
        try c.encodeIfPresent(gatewayID, forKey: .gatewayID)
        if !category.isEmpty { try c.encode(category, forKey: .category) }
    }

    /// Human label for pickers: title if present, else the id.
    var displayName: String { title.isEmpty ? id : title }

    /// Parsed-once cache for values derived from `content`. A class, so the
    /// copies SwiftUI makes of this struct on every render share one parse;
    /// `content`'s `didSet` swaps in a fresh one, so a change invalidates it.
    /// Keyed on the content itself rather than `rev`: a local, not-yet-synced
    /// edit changes the content without bumping `rev`, and `updatedAt` can be
    /// preserved by merges, so neither is a safe key. Excluded from Codable and
    /// from `==` (identity of a cache is not identity of an artifact).
    private var derived = LivingArtifactDerived()

    /// Maintainers declared in the content's top-level `maintainers` array —
    /// the crons (or other agents) that keep this artifact current. Empty for
    /// an artifact that's merely mutable, not actively tended. Parsed once per
    /// content (see `derived`): the artifact list evaluates this per row on
    /// every render, and a per-render JSON parse of a 500 KB body was the
    /// main-thread churn loop behind the long-session beachball.
    internal var maintainerRefs: [MaintainerRef] {
        derived.maintainerRefs { MaintainerRef.parseList(from: content) }
    }

    /// Whether the content is a JSON object we can write a `maintainers` key
    /// into. Markdown docs aren't, so they can't declare maintainers.
    internal var supportsMaintainers: Bool { jsonObject != nil }

    /// The content parsed as a JSON object, once per content; nil for markdown
    /// and malformed bodies. Renderers that summarise JSON kinds read this
    /// instead of parsing the body themselves.
    internal var jsonObject: [String: Any]? {
        derived.jsonObject { JSONObjectParse.object(from: content) }
    }

    /// Equality is the artifact's value, never the derived cache.
    internal static func == (lhs: LivingArtifact, rhs: LivingArtifact) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.title == rhs.title && lhs.content == rhs.content
            && lhs.updatedAt == rhs.updatedAt && lhs.updatedBy == rhs.updatedBy && lhs.rev == rhs.rev
            && lhs.gatewayID == rhs.gatewayID && lhs.topLevelActions == rhs.topLevelActions && lhs.queries == rhs.queries
            && lhs.category == rhs.category
    }

    /// Decode from a gateway artifact.* result payload.
    static func from(_ d: [String: AnyCodable]?) -> LivingArtifact? {
        guard let d, let id = d["id"]?.stringValue, !id.isEmpty else { return nil }
        let rawActions: [[String: Any]]? = d["actions"]?.arrayValue?.compactMap { item in
            guard let dict = item.dictionaryValue else { return nil }
            return dict.compactMapValues { v -> Any? in
                switch v {
                case .string(let s): return s
                case .int(let i): return i
                case .double(let n): return n
                case .bool(let b): return b
                case .array(let arr): return arr.compactMap { e -> Any? in
                    if case .string(let s) = e { return s }
                    if case .int(let i) = e { return i }
                    return nil
                }
                case .dictionary(let inner):
                    return inner.compactMapValues { w -> Any? in
                        if case .string(let s) = w { return s }
                        if case .bool(let b) = w { return b }
                        return nil
                    }
                case .null: return nil
                }
            }
        }
        let actions = ArtifactAction.parse(rawActions)
        return LivingArtifact(
            id: id,
            kind: d["kind"]?.stringValue ?? "markdown",
            title: d["title"]?.stringValue ?? "",
            content: d["content"]?.stringValue ?? "",
            updatedAt: d["updated_at"]?.stringValue.flatMap(Self.parseISO) ?? Date(),
            updatedBy: d["updated_by"]?.stringValue ?? "",
            rev: d["rev"]?.intValue ?? 0,
            topLevelActions: actions,
            queries: ArtifactQuery.parse(d["queries"]?.foundationValue),
            category: d["category"]?.stringValue ?? ""
        )
    }

    static func parseISO(_ s: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}

/// One entry in an artifact's revision history (audit trail).
struct ArtifactRevision: Identifiable, Equatable {
    let rev: Int
    let updatedAt: Date?
    let updatedBy: String
    /// Present only from artifact.revision (single fetch); the list RPC
    /// omits content.
    let content: String?

    var id: Int { rev }

    static func from(_ d: [String: AnyCodable]?) -> ArtifactRevision? {
        guard let d, let rev = d["rev"]?.intValue else { return nil }
        return ArtifactRevision(
            rev: rev,
            updatedAt: d["updated_at"]?.stringValue.flatMap(LivingArtifact.parseISO),
            updatedBy: d["updated_by"]?.stringValue ?? "",
            content: d["content"]?.stringValue
        )
    }
}

// MARK: - Per-kind merge

/// Merge an incoming fence body into an existing artifact's content.
/// Default is replace — correct for kinds the model re-emits in full.
/// Structured kinds can do better: maps union markers keyed by label, so
/// the agent may emit only the NEW listing and the pins accumulate.
enum ArtifactMerge {

    static func merge(kind: String, existing: String, incoming: String) -> String {
        switch kind {
        case "map":
            return mergeMap(existing: existing, incoming: incoming)
        case "dataset":
            return mergeDataset(existing: existing, incoming: incoming)
        case "model":
            return mergeModel(existing: existing, incoming: incoming)
        case "checklist":
            return mergeKeyedList(existing: existing, incoming: incoming, listField: "items", keyField: "id")
        case "kanban":
            return mergeKeyedList(existing: existing, incoming: incoming, listField: "cards", keyField: "id")
        case "calendar":
            return mergeKeyedList(existing: existing, incoming: incoming, listField: "events", keyField: "id")
        default:
            return incoming
        }
    }

    /// Union a top-level list keyed by `keyField`, preserving first-appearance
    /// order — the shape checklist/kanban/calendar share.
    ///
    /// Entries merge at the FIELD level (existing fields preserved, incoming
    /// wins on conflict), unlike dataset/map where an incoming entry replaces
    /// wholesale. That's deliberate: a user's edit lives IN the content (a
    /// checklist `done` toggle, a kanban `column` move), and the agent that
    /// later re-emits the list generally doesn't know about it — field-level
    /// merge lets the toggle survive an omitting re-emit, while an incoming
    /// entry that DOES set the field still wins. These kinds are client-only
    /// with small, flat schemas, so field accretion is safe (dataset mirrors a
    /// gateway merge contract and must stay replace-semantics).
    ///
    /// Top-level fields (title/columns/…) come from incoming when present, else
    /// carry over. Unparseable JSON on either side → incoming (never brick).
    private static func mergeKeyedList(
        existing: String, incoming: String, listField: String, keyField: String
    ) -> String {
        guard let old = parse(existing), let new = parse(incoming) else { return incoming }
        var merged = old.merging(new) { _, n in n }

        var byKey: [String: [String: Any]] = [:]
        var order: [String] = []
        let oldItems = (old[listField] as? [[String: Any]]) ?? []
        let newItems = (new[listField] as? [[String: Any]]) ?? []
        for item in oldItems + newItems {
            // Match the specs' id fallback: an entry without an explicit id is
            // identified by its display text (label/title).
            let rawKey = item[keyField] ?? item["label"] ?? item["title"]
            let key = String(describing: rawKey ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty, key != "nil" else { continue }
            if byKey[key] == nil { order.append(key) }
            byKey[key] = mergeEntryFields(existing: byKey[key], incoming: item)
        }
        merged[listField] = order.compactMap { byKey[$0] }
        return reserialize(merged) ?? incoming
    }

    /// Field-level union of two entries: existing fields carry over, incoming
    /// wins on conflict, and a user's tombstone survives an omitting re-emit
    /// (see `carryTombstone`).
    private static func mergeEntryFields(
        existing: [String: Any]?, incoming: [String: Any]
    ) -> [String: Any] {
        guard let existing else { return incoming }
        let unioned = existing.merging(incoming) { _, new in new }
        return carryTombstone(from: existing, into: unioned)
    }

    /// Sorted-keys JSON string of a merged object, or nil if it isn't a valid
    /// JSON object / fails to encode (caller falls back to the incoming body).
    private static func reserialize(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        do {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    /// Ensemble models: each entity set unions items by its declared key
    /// (incoming wins field-wise, tombstones carried); sets absent from the
    /// incoming block carry over untouched (agents may update one set).
    /// Relations union by (from, to, type). Views/actions/title come from
    /// incoming when present (declarative config — latest wins wholesale).
    static func mergeModel(existing: String, incoming: String) -> String {
        guard let old = parse(existing), let new = parse(incoming) else { return incoming }
        var merged = old.merging(new) { _, n in n }

        let oldSets = (old["entities"] as? [String: [String: Any]]) ?? [:]
        let newSets = (new["entities"] as? [String: [String: Any]]) ?? [:]
        var mergedSets = oldSets
        for (name, newSet) in newSets {
            guard let oldSet = oldSets[name] else {
                mergedSets[name] = newSet
                continue
            }
            var out = oldSet.merging(newSet) { _, n in n }
            let keyField = (newSet["key"] as? String) ?? (oldSet["key"] as? String) ?? "id"
            out["key"] = keyField
            var byKey: [String: [String: Any]] = [:]
            var order: [String] = []
            let oldItems = (oldSet["items"] as? [[String: Any]]) ?? []
            let newItems = (newSet["items"] as? [[String: Any]]) ?? []
            for item in oldItems + newItems {
                let keyValue = String(describing: item[keyField] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                guard !keyValue.isEmpty, keyValue != "nil" else { continue }
                if byKey[keyValue] == nil { order.append(keyValue) }
                byKey[keyValue] = carryTombstone(from: byKey[keyValue], into: item)
            }
            out["items"] = order.compactMap { byKey[$0] }
            mergedSets[name] = out
        }
        merged["entities"] = mergedSets

        var byTriple: [String: [String: Any]] = [:]
        var relationOrder: [String] = []
        let oldRelations = (old["relations"] as? [[String: Any]]) ?? []
        let newRelations = (new["relations"] as? [[String: Any]]) ?? []
        for relation in oldRelations + newRelations {
            let from = String(describing: relation["from"] ?? "").lowercased()
            let to = String(describing: relation["to"] ?? "").lowercased()
            guard !from.isEmpty, !to.isEmpty else { continue }
            let triple = "\(from)|\(to)|\(String(describing: relation["type"] ?? "related").lowercased())"
            if byTriple[triple] == nil { relationOrder.append(triple) }
            byTriple[triple] = carryTombstone(from: byTriple[triple], into: relation)
        }
        if !relationOrder.isEmpty {
            merged["relations"] = relationOrder.compactMap { byTriple[$0] }
        }

        return reserialize(merged) ?? incoming
    }

    /// Union rows by the dataset's declared key field (mirror of the
    /// gateway's _merge_dataset so offline captures converge identically).
    static func mergeDataset(existing: String, incoming: String) -> String {
        guard let old = parse(existing), let new = parse(incoming) else { return incoming }
        var merged = old.merging(new) { _, n in n }
        let keyField = (new["key"] as? String) ?? (old["key"] as? String) ?? "id"
        merged["key"] = keyField

        var byKey: [String: [String: Any]] = [:]
        var order: [String] = []
        let oldRows = (old["rows"] as? [[String: Any]]) ?? []
        let newRows = (new["rows"] as? [[String: Any]]) ?? []
        for row in oldRows + newRows {
            let keyValue = String(describing: row[keyField] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            guard !keyValue.isEmpty, keyValue != "nil" else { continue }
            if byKey[keyValue] == nil { order.append(keyValue) }
            byKey[keyValue] = carryTombstone(from: byKey[keyValue], into: row)
        }
        merged["rows"] = order.compactMap { byKey[$0] }

        return reserialize(merged) ?? incoming
    }

    /// Union markers by label (case-insensitive); incoming wins on conflict.
    /// Top-level fields (title/region/…) come from the incoming block when
    /// present, else carry over. Unparseable JSON on either side → incoming
    /// (never brick the artifact on a malformed update).
    static func mergeMap(existing: String, incoming: String) -> String {
        guard let existingObj = parse(existing) else { return incoming }
        guard let incomingObj = parse(incoming) else { return incoming }

        var merged = existingObj.merging(incomingObj) { _, new in new }

        let existingMarkers = (existingObj["markers"] as? [[String: Any]]) ?? []
        let incomingMarkers = (incomingObj["markers"] as? [[String: Any]]) ?? []
        var byLabel: [String: [String: Any]] = [:]
        var order: [String] = []
        for marker in existingMarkers + incomingMarkers {
            let label = ((marker["label"] as? String) ?? "").lowercased()
            guard !label.isEmpty else { continue }
            if byLabel[label] == nil { order.append(label) }
            byLabel[label] = carryTombstone(from: byLabel[label], into: marker)   // later (incoming) wins
        }
        merged["markers"] = order.compactMap { byLabel[$0] }

        return reserialize(merged) ?? incoming
    }

    /// A user's tombstone (`_deleted: true`) survives an agent re-emitting
    /// the same entry WITHOUT the flag — deletes don't resurrect. An
    /// incoming entry that explicitly sets `_deleted` (true or false) wins:
    /// that's a deliberate write, including un-delete.
    private static func carryTombstone(
        from existing: [String: Any]?, into incoming: [String: Any]
    ) -> [String: Any] {
        guard let existing,
              (existing["_deleted"] as? Bool) == true,
              incoming["_deleted"] == nil else {
            return incoming
        }
        var kept = incoming
        kept["_deleted"] = true
        return kept
    }

    private static func parse(_ s: String) -> [String: Any]? {
        guard let data = s.data(using: .utf8) else { return nil }
        do {
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            return nil
        }
    }
}

/// The parse-once store behind `LivingArtifact`'s derived values. One instance
/// per distinct content (the struct replaces it when `content` changes); the
/// lock exists because artifacts are read on the main actor and refreshed by
/// background sync tasks, and a memo must never hand out a half-written value.
internal final class LivingArtifactDerived: @unchecked Sendable {
    private let lock = NSLock()
    private var refs: [MaintainerRef]?
    private var objectParsed = false
    private var object: [String: Any]?

    internal init() {}

    /// The maintainers, computing them on first access only.
    internal func maintainerRefs(_ compute: () -> [MaintainerRef]) -> [MaintainerRef] {
        lock.lock()
        if let refs {
            lock.unlock()
            return refs
        }
        lock.unlock()
        let parsed = compute()
        lock.lock()
        if refs == nil { refs = parsed }
        let settled = refs ?? parsed
        lock.unlock()
        return settled
    }

    /// The JSON object (or the memoised knowledge that there is none).
    internal func jsonObject(_ compute: () -> [String: Any]?) -> [String: Any]? {
        lock.lock()
        if objectParsed {
            let cached = object
            lock.unlock()
            return cached
        }
        lock.unlock()
        let parsed = compute()
        lock.lock()
        if !objectParsed {
            object = parsed
            objectParsed = true
        }
        let settled = object
        lock.unlock()
        return settled
    }
}
