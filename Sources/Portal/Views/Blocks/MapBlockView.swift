import SwiftUI
import MapKit

/// JSON contract for ```map fenced blocks — point maps rendered with MapKit:
/// ```json
/// {
///   "id": "bkk-apartments",              // optional: living artifact id
///   "title": "BKK Apartment Hunt",
///   "markers": [
///     {"lat": 13.7248, "lon": 100.5847, "label": "Ekkamai loft",
///      "group": "shortlist", "note": "฿38k/mo, 2BR, near BTS"}
///   ]
/// }
/// ```
/// Groups color pins from the shared categorical palette; select a pin (on
/// the map or in the entry list) for its note. `id` makes it a living
/// artifact: re-emitted blocks with the same id merge markers by label.
internal struct MapSpec: Decodable {
    internal struct Marker: Decodable, Identifiable {
        internal let lat: Double
        internal let lon: Double
        internal let label: String
        internal let group: String?
        internal let note: String?
        /// Tombstone (set by the delete action) — merged, never rendered.
        internal let _deleted: Bool?
        /// Arbitrary action-fields (e.g. "reached_out") live outside the
        /// typed keys; carried for control state.
        internal var extra: [String: String] = [:]

        internal var id: String { label }
        internal var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }

        private enum CodingKeys: String, CodingKey {
            case lat, lon, label, group, note, _deleted
        }
    }

    internal let id: String?
    internal let title: String?
    internal let markers: [Marker]
    internal let actions: [ArtifactAction]

    /// Distinct groups in first-appearance order.
    internal var groups: [String] {
        var seen = Set<String>()
        return markers.compactMap(\.group).filter { seen.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, markers
    }

    internal init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        markers = try container.decode([Marker].self, forKey: .markers)
        actions = []
    }

    internal init(id: String?, title: String?, markers: [Marker], actions: [ArtifactAction]) {
        self.id = id
        self.title = title
        self.markers = markers
        self.actions = actions
    }

    /// Parse runs in body (re-evaluated per selection click) and does a
    /// double pass (Decodable + JSONSerialization for extra fields) — memo
    /// keyed on the source string.
    private static let parseMemo = RenderMemo<MapSpec?>(limit: 16)

    internal static func parse(_ json: String) -> MapSpec? {
        parseMemo.value(for: json) { parseUncached(json) }
    }

    private static func parseUncached(_ json: String) -> MapSpec? {
        guard let data = json.data(using: .utf8) else { return nil }
        let decoded: MapSpec
        do {
            decoded = try JSONDecoder().decode(MapSpec.self, from: data)
        } catch {
            return nil
        }
        // Action declarations + per-marker action-field values ride outside
        // the typed schema; pull them via JSONSerialization.
        let obj: [String: Any]?
        do {
            obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            obj = nil
        }
        let actions = ArtifactAction.parse(obj?["actions"])
        let rawMarkers = (obj?["markers"] as? [[String: Any]]) ?? []
        let typedKeys: Set<String> = ["lat", "lon", "label", "group", "note", "_deleted"]
        var markers = decoded.markers.filter { $0._deleted != true }
        for index in markers.indices {
            guard let raw = rawMarkers.first(where: {
                ($0["label"] as? String) == markers[index].label
            }) else { continue }
            markers[index].extra = raw
                .filter { !typedKeys.contains($0.key) }
                .mapValues { value in
                    if let s = value as? String { return s }
                    if let n = value as? NSNumber { return "\(n)" }
                    return "\(value)"
                }
        }
        guard !markers.isEmpty else { return nil }
        return MapSpec(id: decoded.id, title: decoded.title, markers: markers, actions: actions)
    }
}

/// Renders a ```map block. Region auto-fits the markers with padding.
internal struct MapBlockView: View {
    internal let json: String
    internal let isStreaming: Bool
    /// Fullscreen host mode: the map fills the container and the entry list
    /// becomes a sidebar column instead of a stacked footer.
    internal var isExpanded: Bool = false
    /// Set by artifact hosts: enables declared per-marker actions (choice/
    /// toggle/delete) on entry rows. Chat transcript blocks leave this nil.
    internal var actionableArtifactID: String?
    /// Host-owned selection (ensemble models share one selection bus across
    /// stacked views); nil = the card keeps private selection state.
    internal var externalSelection: Binding<String?>?

    /// Shared categorical palette (chart/graph parity). `nonisolated` so the
    /// nonisolated `color(forGroupIndex:)` below can read it — an immutable
    /// array of Colors carries no main-actor state.
    nonisolated private static let palette: [Color] = [
        "#3987e5", "#008300", "#d55181", "#c98500",
        "#199e70", "#d95926", "#9085e9", "#e66767",
    ].compactMap { Color(hex: $0) }

    internal var body: some View {
        if let spec = MapSpec.parse(json) {
            MapCard(
                spec: spec, isExpanded: isExpanded,
                actionableArtifactID: actionableArtifactID,
                externalSelection: externalSelection
            )
        } else if isStreaming {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Couldn't parse map block")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondary)
                Text(json)
                    .font(.system(.caption2, design: .monospaced))
                    .monospaced()
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            .padding(10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// `nonisolated` — a pure palette lookup with no view state, called from
    /// MapExportRenderer's nonisolated snapshot drawing.
    nonisolated internal static func color(forGroupIndex index: Int) -> Color {
        palette[index % palette.count]
    }
}

// MARK: - Card

private struct MapCard: View {
    let spec: MapSpec
    let isExpanded: Bool
    var actionableArtifactID: String?
    var externalSelection: Binding<String?>?
    @State private var localSelection: String?

    /// Selection routes to the host's bus when provided (ensemble models),
    /// else stays card-local (standalone maps).
    private var selectedMarkerID: String? {
        get { externalSelection?.wrappedValue ?? localSelection }
        nonmutating set {
            if let externalSelection {
                externalSelection.wrappedValue = newValue
            } else {
                localSelection = newValue
            }
        }
    }

    private var selectionBinding: Binding<String?> {
        Binding(
            get: { selectedMarkerID },
            set: { selectedMarkerID = $0 }
        )
    }
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var showFullscreen = false

    private var groupColors: [String: Color] {
        Dictionary(uniqueKeysWithValues: spec.groups.enumerated().map { index, group in
            (group, MapBlockView.color(forGroupIndex: index))
        })
    }

    var body: some View {
        if isExpanded {
            expandedLayout
        } else {
            inlineLayout
                #if os(macOS)
                .sheet(isPresented: $showFullscreen) {
                    fullscreenSheet
                }
                #else
                .fullScreenCover(isPresented: $showFullscreen) {
                    fullscreenSheet
                }
                #endif
        }
    }

    // MARK: Inline (chat transcript)

    private var inlineLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let title = spec.title {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Theme.primary)
                }
                Spacer()
                Button {
                    showFullscreen = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                .buttonStyle(.plain)
                .help("Open fullscreen")
            }

            mapView
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            if !spec.groups.isEmpty {
                legend
            }

            if let artifactID = actionableArtifactID {
                // Artifact host: map + status table are ONE surface over one
                // content body — row click highlights the pin and vice versa.
                MapEntryTableView(
                    spec: spec, artifactID: artifactID,
                    selectedMarkerID: selectionBinding
                )
            } else {
                entryList(maxVisible: 4)
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Theme.border, lineWidth: 0.5)
        )
    }

    // MARK: Expanded (fullscreen / side panel host)

    private var expandedLayout: some View {
        HStack(spacing: 0) {
            mapView
            Divider().overlay(Theme.border)
            VStack(alignment: .leading, spacing: 8) {
                if !spec.groups.isEmpty {
                    legend
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if let artifactID = actionableArtifactID {
                            MapEntryTableView(
                                spec: spec, artifactID: artifactID,
                                selectedMarkerID: selectionBinding
                            )
                        } else {
                            ForEach(spec.markers) { marker in
                                entryRow(marker)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
            .frame(width: actionableArtifactID != nil ? 420 : 300)
            .background(Theme.surface)
        }
    }

    private var fullscreenSheet: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "map")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.accent)
                Text(spec.title ?? "Map")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.primary)
                Spacer()
                Button {
                    showFullscreen = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 26, height: 26)
                        .background(Theme.surfaceHover, in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.background)
            Divider().overlay(Theme.border)
            MapCard(spec: spec, isExpanded: true, actionableArtifactID: actionableArtifactID)
        }
        #if os(macOS)
        .frame(minWidth: 900, minHeight: 620)
        #endif
        .background(Theme.background)
    }

    // MARK: Map

    private var mapView: some View {
        Map(position: $cameraPosition, selection: selectionBinding) {
            ForEach(spec.markers) { marker in
                Marker(
                    marker.label,
                    systemImage: iconForGroup(marker.group),
                    coordinate: marker.coordinate
                )
                .tint(color(for: marker))
                .tag(marker.id)
            }
        }
        .onChange(of: selectedMarkerID) { _, newID in
            // Selecting from the list recenters; selecting on the map doesn't
            // fight the camera (only move when the pin is likely off-screen
            // is hard to know — recentering on selection is predictable).
            if let id = newID, let marker = spec.markers.first(where: { $0.id == id }) {
                withAnimation {
                    cameraPosition = .region(MKCoordinateRegion(
                        center: marker.coordinate,
                        span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
                    ))
                }
            }
        }
    }

    private func color(for marker: MapSpec.Marker) -> Color {
        marker.group.flatMap { groupColors[$0] } ?? Theme.accent
    }

    /// Stable per-group SF symbol so pins are tellable-apart beyond color.
    private func iconForGroup(_ group: String?) -> String {
        guard let group, let index = spec.groups.firstIndex(of: group) else { return "mappin" }
        let symbols = ["star.fill", "eye.fill", "xmark", "questionmark", "flag.fill", "heart.fill", "bookmark.fill", "bolt.fill"]
        return symbols[index % symbols.count]
    }

    // MARK: Entries

    /// Marker entries as proper rows: swatch + label + group chip, note
    /// below, selected row highlighted and scrolled-to on pin tap.
    @ViewBuilder
    private func entryList(maxVisible: Int) -> some View {
        let visible = selectedFirst(spec.markers)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(visible.prefix(maxVisible)) { marker in
                entryRow(marker)
            }
            if spec.markers.count > maxVisible {
                Button {
                    showFullscreen = true
                } label: {
                    Text("+ \(spec.markers.count - maxVisible) more — open fullscreen")
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }
        }
    }

    /// Selected marker floats to the top of the inline list so tapping a pin
    /// always reveals its entry even when the list is truncated.
    private func selectedFirst(_ markers: [MapSpec.Marker]) -> [MapSpec.Marker] {
        guard let id = selectedMarkerID,
              let index = markers.firstIndex(where: { $0.id == id }), index > 0 else {
            return markers
        }
        var reordered = markers
        let selected = reordered.remove(at: index)
        reordered.insert(selected, at: 0)
        return reordered
    }

    private func entryRow(_ marker: MapSpec.Marker) -> some View {
        let isSelected = selectedMarkerID == marker.id
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Image(systemName: iconForGroup(marker.group))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(color(for: marker))
                    .frame(width: 14)
                Text(marker.label)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                if let group = marker.group {
                    Text(group)
                        .font(.caption2)
                        .foregroundStyle(color(for: marker))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(color(for: marker).opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 0)
            }
            if let note = marker.note, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 21)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Theme.accent.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedMarkerID = isSelected ? nil : marker.id
        }
    }

    private var legend: some View {
        HStack(spacing: 6) {
            ForEach(spec.groups, id: \.self) { group in
                HStack(spacing: 5) {
                    Image(systemName: iconForGroup(group))
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(groupColors[group] ?? Theme.accent)
                    Text(group)
                        .font(.caption2)
                        .foregroundStyle(Theme.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.surfaceHover.opacity(0.6), in: Capsule())
            }
        }
    }
}
