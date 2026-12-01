import Foundation

/// The slice of the gateway `ArtifactSharingStore` depends on, so tests drive
/// it with a fake. A nil result means the gateway does not share artifacts.
@MainActor
internal protocol ArtifactSharingGateway: AnyObject, Sendable {
    /// The ids of the artifacts shared with everyone on the gateway.
    func artifactSharedIDs() async throws -> Set<String>?
    /// Share an artifact (true) or make it private (false). Returns whether it
    /// is shared afterwards.
    func artifactShare(id: String, shared: Bool) async throws -> Bool
}

/// Which artifacts the gateway's owner has shared with the people invited to
/// it. Everything else is private.
///
/// Its own observable, beside the artifact list rather than in it: sharing is
/// a standing decision about an artifact, not part of its content, and
/// changing it should republish the share controls and nothing else.
@MainActor
internal final class ArtifactSharingStore: ObservableObject {
    @Published internal private(set) var sharedIDs: Set<String> = []
    /// Why the last change did not land, for the control to show.
    @Published internal private(set) var failure: String?

    private var client: (any ArtifactSharingGateway)?

    internal init() {}

    internal func setClient(_ client: (any ArtifactSharingGateway)?) {
        self.client = client
        sharedIDs = []
    }

    internal func isShared(_ artifactID: String) -> Bool {
        sharedIDs.contains(artifactID)
    }

    /// Ask the gateway what is shared. An old gateway answers nil and nothing
    /// is shown as shared; a transport error leaves what is already shown.
    internal func refresh() async {
        guard let client else { return }
        do {
            guard let shared = try await client.artifactSharedIDs() else { return }
            sharedIDs = shared
        } catch {
            // Not surfaced: this runs behind every artifact change, and the
            // share control still shows the last known state.
        }
    }

    /// Share an artifact or make it private. Returns false when the gateway
    /// refused, so the control stays where it was.
    internal func setShared(_ artifactID: String, _ shared: Bool) async -> Bool {
        guard let client else {
            failure = "Not connected to a gateway."
            return false
        }
        do {
            if try await client.artifactShare(id: artifactID, shared: shared) {
                sharedIDs.insert(artifactID)
            } else {
                sharedIDs.remove(artifactID)
            }
            failure = nil
            return true
        } catch {
            failure = "Couldn't change sharing: \(error.localizedDescription)"
            return false
        }
    }

    /// The artifact was deleted.
    internal func forget(_ artifactID: String) {
        sharedIDs.remove(artifactID)
    }
}
