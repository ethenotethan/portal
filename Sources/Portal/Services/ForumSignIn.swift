import Foundation

/// Signing in to a gateway's forum with a username and a password.
///
/// It happens over HTTP, before there is a socket: the gateway checks the
/// password and returns a token, and that token is what Portal then connects
/// with, exactly as it would with an API key. The password is sent once and
/// never stored; only the token is kept, with the saved gateway.
internal enum ForumSignIn {
    internal static let minimumPasswordLength = 8

    internal enum Failure: LocalizedError, Equatable {
        case badAddress
        case wrongCredentials
        case tooManyAttempts(retryAfter: Int)
        case noForum
        case unreachable(String)

        internal var errorDescription: String? {
            switch self {
            case .badAddress: "That is not a gateway address."
            case .wrongCredentials: "Wrong username or password."
            case .tooManyAttempts(let seconds): "Too many wrong attempts. Try again in \(seconds) seconds."
            case .noForum: "That gateway has no accounts to sign in to. It may need updating."
            case .unreachable(let detail): "Couldn't reach the gateway: \(detail)"
            }
        }
    }

    internal struct Session: Equatable, Sendable {
        internal let member: ForumPerson
        internal let token: String
    }

    /// Where a gateway takes sign-ins, from its socket address as the user
    /// writes it: same host and port, `ws` becomes `http`, `wss` becomes `https`.
    internal static func loginURL(for gateway: String) -> URL? {
        guard let socket = GatewayURL.normalize(gateway),
              var components = URLComponents(url: socket, resolvingAgainstBaseURL: false) else { return nil }
        switch components.scheme {
        case "ws": components.scheme = "http"
        case "wss": components.scheme = "https"
        default: return nil
        }
        components.path = "/v1/forum/login"
        components.query = nil
        return components.url
    }

    /// What a signed-in gateway is called in the gateway switcher: where it is
    /// and who is signed in there, so two accounts on one gateway read apart.
    internal static func gatewayName(for gateway: String, member: ForumPerson) -> String {
        "\(GatewayURL.normalize(gateway)?.host ?? gateway) (\(member.name))"
    }

    /// True when the password would cross the network unencrypted.
    internal static func isUnencrypted(_ gateway: String) -> Bool {
        loginURL(for: gateway)?.scheme == "http"
    }

    /// What a sign-in answer means. Pure, so every outcome is testable.
    internal static func outcome(status: Int, body: Data) -> Result<Session, Failure> {
        // A body that is not JSON (a proxy's error page) is read by its status alone.
        let json: [String: Any]
        do {
            json = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        } catch {
            json = [:]
        }
        switch status {
        case 200:
            let fields = (json["member"] as? [String: Any]) ?? [:]
            guard let token = json["token"] as? String, !token.isEmpty,
                  let id = fields["id"] as? String, !id.isEmpty else {
                return .failure(.unreachable("the gateway's answer was not a sign-in"))
            }
            let member = ForumPerson(
                id: id, name: (fields["name"] as? String) ?? id,
                role: ForumPerson.Role(rawValue: (fields["role"] as? String) ?? "") ?? .member,
                username: fields["username"] as? String)
            return .success(Session(member: member, token: token))
        case 401, 400:
            return .failure(.wrongCredentials)
        case 429:
            let wait = ((json["error"] as? [String: Any])?["retry_after"] as? Int) ?? 60
            return .failure(.tooManyAttempts(retryAfter: wait))
        case 404, 405:
            return .failure(.noForum)
        default:
            return .failure(.unreachable("HTTP \(status)"))
        }
    }

    internal static func signIn(gateway: String, username: String, password: String) async -> Result<Session, Failure> {
        guard let url = loginURL(for: gateway) else { return .failure(.badAddress) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONSerialization.data(
                withJSONObject: ["username": username, "password": password])
            let (data, response) = try await URLSession.shared.data(for: request)
            return outcome(status: (response as? HTTPURLResponse)?.statusCode ?? -1, body: data)
        } catch {
            return .failure(.unreachable(error.localizedDescription))
        }
    }
}
