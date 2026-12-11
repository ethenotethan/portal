import SwiftUI

/// Message body for the private transcript; the thread owns the author row.
internal struct PrivateThreadRichReply: View {
    internal let message: ChatMessage
    internal let requestDownload: @MainActor (UUID) async -> Void

    internal init(
        message: ChatMessage,
        requestDownload: @escaping @MainActor (UUID) async -> Void = { _ in }
    ) {
        self.message = message
        self.requestDownload = requestDownload
    }

    internal struct Presentation {
        internal let markdown: String
        internal let attachments: [FileAttachment]
        internal var isVisible: Bool { !markdown.isEmpty || !attachments.isEmpty }

        internal init(message: ChatMessage) {
            // Never show a partially streamed file path or mount attachment UI until finalization.
            markdown = message.contentWithoutAttachments
            attachments = message.isStreaming ? [] : message.attachments
        }
    }

    internal var body: some View {
        let reply = Presentation(message: message)
        VStack(alignment: .leading, spacing: 8) {
            if !reply.markdown.isEmpty {
                MarkdownContentView(text: reply.markdown, isStreaming: message.isStreaming, richReply: true)
            }
            ForEach(reply.attachments) { attachment in
                AttachmentChipView(attachment: attachment, requestDownload: requestDownload)
            }
        }
    }
}

/// Standalone references only. Inline links remain ordinary Markdown links, and
/// fenced examples are never interpreted as cards by the Markdown renderer.
internal enum PrivateThreadRichReference: Equatable {
    case artifact(title: String, id: String)
    case image(alt: String, url: URL)
    case github(GitHubLink)

    internal init?(paragraph: String) {
        let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        let match = text.wholeMatch(of: /(!?)\[([^\]\n]*)\]\((<[^<>\s]+>|[^()<>\s]+)\)/)
        let destination = match.map { $0.3.trimmingCharacters(in: CharacterSet(charactersIn: "<>")) } ?? text
        guard !destination.contains(where: \.isWhitespace),
              let url = URL(string: destination, encodingInvalidCharacters: false) else { return nil }
        let title = match.map { String($0.2) } ?? ""
        let isWeb = ["https", "http"].contains(url.scheme?.lowercased() ?? "") &&
            url.host?.isEmpty == false && url.user == nil && url.password == nil
        if match?.1 == "!" {
            guard isWeb, url.scheme?.lowercased() == "https" else { return nil }
            self = .image(alt: title.isEmpty ? "Image" : title, url: url)
        } else if let artifact = HTMLArtifactLink(url: url) {
            self = .artifact(title: title.isEmpty ? "Open artifact" : title, id: artifact.artifactID)
        } else if isWeb, let link = GitHubLinkCard.extractStandalone(from: destination) {
            self = .github(link)
        } else {
            return nil
        }
    }
}

internal struct PrivateThreadRichCard: View {
    internal let reference: PrivateThreadRichReference

    internal var body: some View {
        switch reference {
        case .artifact(let title, let id):
            PrivateThreadArtifactCard(title: title, artifactID: id)
        case .image(let alt, let url):
            PrivateThreadImageCard(alt: alt, url: url)
                .id(url)
        case .github(let link):
            GitHubLinkCard(link: link)
        }
    }
}

private struct PrivateThreadArtifactCard: View {
    let title: String
    let artifactID: String
    @State private var openedArtifact: LivingArtifact?
    @State private var unavailable = false

    var body: some View {
        Button {
            // Use the current gateway's artifact index, not a snapshot embedded in chat history.
            openedArtifact = ArtifactStore.shared.artifacts[artifactID]
            unavailable = openedArtifact == nil
        } label: {
            Label { Text(verbatim: title) } icon: { Image(systemName: "doc.richtext") }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("portalThreadArtifactLink")
        .sheet(item: $openedArtifact) { artifact in
            ArtifactExpandedOverlay(artifact: artifact) { openedArtifact = nil }
                #if os(macOS)
                .frame(minWidth: 600, minHeight: 440)
                #endif
        }
        .alert("Artifact unavailable", isPresented: $unavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This artifact isn’t in the current gateway’s artifact list.")
        }
    }
}

private struct PrivateThreadImageCard: View {
    let alt: String
    let url: URL
    @State private var loadRequested = false

    var body: some View {
        if loadRequested {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                        .frame(maxHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(Text(verbatim: alt))
                case .failure:
                    Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                case .empty:
                    ProgressView("Loading image…")
                @unknown default:
                    Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                }
            }
        } else {
            // Opening a private conversation must not contact an arbitrary third party.
            Button { loadRequested = true } label: {
                Label { Text("Load image: \(alt)") } icon: { Image(systemName: "photo") }
            }
            .buttonStyle(.bordered)
            .accessibilityHint(Text("Loads an image from \(url.host ?? "an external server")"))
            .accessibilityIdentifier("portalThreadLoadImage")
        }
    }
}
