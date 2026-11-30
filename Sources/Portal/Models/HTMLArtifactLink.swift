import Foundation

/// A link from one HTML artifact to another: `<a href="artifact:<id>">`.
///
/// The page names only the target's id. The host decides what following it
/// means, so a document can point at another artifact but cannot load one,
/// read one, or learn whether it exists.
internal struct HTMLArtifactLink: Equatable, Sendable {
    /// Must stay in step with the convention the harness teaches the agent
    /// (`agent/native_guidance.py`, the `artifact` tool's description).
    internal static let scheme = "artifact"

    internal let artifactID: String

    internal init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        // `artifact:clients` parses with the id as the path and
        // `artifact://clients` with it as the host. Both are accepted, since
        // authors write either; a query or fragment is ignored.
        var raw = url.host ?? ""
        if raw.isEmpty {
            raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
        }
        let id = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard Self.isValidID(id) else { return nil }
        artifactID = id
    }

    /// The gateway's artifact id grammar (`tui_gateway/artifact_store.py`).
    internal static func isValidID(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first, value.utf8.count <= 128 else { return false }
        let alphanumerics = CharacterSet(charactersIn: "a"..."z")
            .union(CharacterSet(charactersIn: "A"..."Z"))
            .union(CharacterSet(charactersIn: "0"..."9"))
        guard alphanumerics.contains(first) else { return false }
        let allowed = alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return value.unicodeScalars.allSatisfy(allowed.contains)
    }
}
