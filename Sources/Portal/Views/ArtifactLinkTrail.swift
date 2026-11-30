import SwiftUI

/// The artifacts a reader has followed links through, from the one a surface
/// was opened on. A value so the stepping rules are testable without a view.
internal struct ArtifactLinkHistory: Equatable, Sendable {
    /// Ids followed from the root, oldest first. Empty at the root.
    internal private(set) var followed: [String] = []

    internal var current: String? { followed.last }

    /// The artifact Back returns to, given the surface's own artifact.
    internal func previous(root: String) -> String {
        followed.dropLast().last ?? root
    }

    /// A link to the artifact already on screen goes nowhere.
    internal mutating func follow(_ id: String, root: String) {
        guard id != (current ?? root) else { return }
        followed.append(id)
    }

    internal mutating func back() {
        guard !followed.isEmpty else { return }
        followed.removeLast()
    }
}

private struct OpenArtifactLinkKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    /// Opens another artifact by id from inside a rendered one. Nil outside an
    /// `ArtifactLinkTrail`, where a link has nowhere to go.
    internal var openArtifactLink: (@MainActor (String) -> Void)? {
        get { self[OpenArtifactLinkKey.self] }
        set { self[OpenArtifactLinkKey.self] = newValue }
    }
}

/// Lets the artifact a surface shows link to others. `content` draws the
/// surface for whichever artifact the reader is on: `root` until a link is
/// followed, then the target, with a bar above it to step back.
///
/// The trail belongs to the surface, not the app. Choosing another artifact
/// in a list changes `root` and starts over.
internal struct ArtifactLinkTrail<Content: View>: View {
    internal let root: LivingArtifact
    @ViewBuilder internal let content: (LivingArtifact) -> Content

    @State private var history = ArtifactLinkHistory()
    /// A link the reader clicked whose target does not exist.
    @State private var missingID: String?

    internal var body: some View {
        VStack(spacing: 0) {
            if history.current != nil || missingID != nil {
                ArtifactLinkBar(
                    history: history,
                    rootID: root.id,
                    missingID: missingID,
                    onBack: { history.back(); missingID = nil },
                    onDismissMissing: { missingID = nil }
                )
                Divider().overlay(Theme.border.opacity(0.5))
            }
            if let id = history.current {
                FollowedArtifact(id: id, content: content)
            } else {
                content(root)
            }
        }
        .environment(\.openArtifactLink) { id in follow(id) }
        .onChange(of: root.id) { _, _ in
            history = ArtifactLinkHistory()
            missingID = nil
        }
    }

    private func follow(_ id: String) {
        guard ArtifactStore.shared.artifacts[id] != nil else {
            missingID = id
            return
        }
        missingID = nil
        history.follow(id, root: root.id)
    }
}

/// Resolves a followed id against the live store, so the target updates in
/// place like any other artifact. Only mounted off the root, so a surface
/// that never follows a link does not observe the whole store through it.
private struct FollowedArtifact<Content: View>: View {
    let id: String
    let content: (LivingArtifact) -> Content
    @ObservedObject private var store = ArtifactStore.shared

    var body: some View {
        if let artifact = store.artifacts[id] {
            content(artifact)
        } else {
            Text("This artifact is no longer available")
                .font(.callout)
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ArtifactLinkBar: View {
    let history: ArtifactLinkHistory
    let rootID: String
    let missingID: String?
    let onBack: () -> Void
    let onDismissMissing: () -> Void
    @ObservedObject private var store = ArtifactStore.shared

    private func name(_ id: String) -> String {
        store.artifacts[id]?.displayName ?? id
    }

    var body: some View {
        HStack(spacing: 10) {
            if let current = history.current {
                Button(action: onBack) {
                    Label(name(history.previous(root: rootID)), systemImage: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Back to \(name(history.previous(root: rootID)))")
                .accessibilityIdentifier("artifactLinkBackButton")
                Text(name(current))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let missingID {
                Text("No artifact “\(missingID)”")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
                Button(action: onDismissMissing) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Theme.surface)
    }
}
