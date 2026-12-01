import SwiftUI

private struct CanShareArtifactsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True when this client may change what is shared: it is the gateway's
    /// owner or an admin, on a gateway that shares artifacts. Set at the
    /// app's root; false everywhere else, so the control does not appear.
    internal var canShareArtifacts: Bool {
        get { self[CanShareArtifactsKey.self] }
        set { self[CanShareArtifactsKey.self] = newValue }
    }
}

/// Whether an artifact is shared with the people on the gateway, and the
/// switch to change it. Private is the resting state: nothing is visible to
/// anyone else until it is shared here.
internal struct ArtifactShareControl: View {
    internal let artifactID: String

    @ObservedObject private var sharing = ArtifactStore.shared.sharing
    @State private var isWorking = false

    internal var body: some View {
        let shared = sharing.isShared(artifactID)
        Button {
            isWorking = true
            Task {
                _ = await sharing.setShared(artifactID, !shared)
                isWorking = false
            }
        } label: {
            Label(shared ? "Shared" : "Private", systemImage: shared ? "person.2.fill" : "lock")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(shared ? Theme.accent : Theme.secondary)
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .help(shared
              ? "Everyone invited to this gateway can see and edit this. Click to make it private."
              : "Only you can see this. Click to share it with everyone invited to this gateway.")
        .accessibilityIdentifier("artifactShareControl")
        .accessibilityLabel(shared ? "Shared with everyone on this gateway" : "Private")
    }
}
