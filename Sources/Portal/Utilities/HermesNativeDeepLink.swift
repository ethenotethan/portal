import Foundation

/// Routes that the app responds to via the `hermesnative://` URL scheme.
///
/// All URLs flow into SwiftUI's `.onOpenURL` handler in `ContentView` and are
/// dispatched by `handleDeepLink(_:)`. NotificationService embeds a deep-link
/// URL in every posted notification's `userInfo` so taps route through Launch
/// Services to the running app process instead of spawning a duplicate.
internal enum PortalDeepLink: Equatable {
    case newSession
    case session(String)
    /// Open one persisted living artifact by its stable gateway id.
    case artifact(String)
    case activity
    /// X OAuth 2.0 (PKCE) callback: hermesnative://x-oauth?code=…&state=…
    case xOAuth(code: String, state: String)
    /// Sign in to a forum as an invited person:
    /// hermesnative://forum-join?gateway=<ws url>&token=<token>&name=<name>.
    /// Never acted on without the reader confirming the gateway it names.
    case forumJoin(gateway: String, token: String, name: String)

    /// The prefix of a forum member's token (`tui_gateway/forum_members.py`).
    internal static let forumTokenPrefix = "hfm_"

    internal init?(url: URL) {
        guard url.scheme == "hermesnative" else { return nil }
        switch url.host {
        case "new-session":
            self = .newSession
        case "session":
            // hermesnative://session/<id>
            if let id = url.pathComponents.first(where: { $0 != "/" }), !id.isEmpty {
                self = .session(id)
            } else {
                return nil
            }
        case "artifact":
            // Treat the opaque persisted id as exactly one encoded path component.
            let encodedPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            guard encodedPath.hasPrefix("/") else { return nil }
            let encoded = String(encodedPath.dropFirst())
            guard !encoded.isEmpty,
                  !encoded.contains("/"),
                  let id = encoded.removingPercentEncoding,
                  !id.isEmpty else { return nil }
            self = .artifact(id)
        case "activity":
            self = .activity
        case "x-oauth":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            guard let code = items?.first(where: { $0.name == "code" })?.value, !code.isEmpty,
                  let state = items?.first(where: { $0.name == "state" })?.value, !state.isEmpty else {
                return nil
            }
            self = .xOAuth(code: code, state: state)
        case "forum-join":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            func value(_ name: String) -> String {
                items?.first(where: { $0.name == name })?.value ?? ""
            }
            let gateway = value("gateway"), token = value("token")
            // Only a socket address and a member's token: a link cannot hand
            // Portal an owner's key or an address it would not dial.
            guard let scheme = URL(string: gateway)?.scheme?.lowercased(), ["ws", "wss"].contains(scheme),
                  URL(string: gateway)?.host?.isEmpty == false,
                  token.hasPrefix(Self.forumTokenPrefix), token.count <= 256 else {
                return nil
            }
            self = .forumJoin(gateway: gateway, token: token, name: String(value("name").prefix(40)))
        default:
            return nil
        }
    }

    /// Build the canonical URL for this deep link.
    internal var url: URL? {
        switch self {
        case .newSession:
            return URL(string: "hermesnative://new-session")
        case .session(let id):
            let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            return URL(string: "hermesnative://session/\(escaped)")
        case .artifact(let id):
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/")
            let escaped = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
            return URL(string: "hermesnative://artifact/\(escaped)")
        case .activity:
            return URL(string: "hermesnative://activity")
        case .xOAuth:
            return nil   // built by XAuthService with live query params
        case .forumJoin(let gateway, let token, let name):
            var components = URLComponents()
            components.scheme = "hermesnative"
            components.host = "forum-join"
            components.queryItems = [
                URLQueryItem(name: "gateway", value: gateway),
                URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "name", value: name),
            ]
            return components.url
        }
    }
}

/// A nonce makes tapping the same artifact link twice observable by SwiftUI.
internal struct ArtifactOpenRequest: Equatable {
    internal let artifactID: String
    internal let nonce: UUID

    internal init(artifactID: String, nonce: UUID = UUID()) {
        self.artifactID = artifactID
        self.nonce = nonce
    }

    internal static func resolvedRequestedID(_ requestedID: String, availableIDs: [String]) -> String? {
        availableIDs.contains(requestedID) ? requestedID : nil
    }
}
