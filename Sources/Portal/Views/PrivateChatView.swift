import SwiftUI

internal struct PrivateChatView: View {
    internal let persona: Persona
    internal let roots: [PrivateChatThreads.Root]
    internal let selected: UUID?
    internal let open: (UUID) -> Void
    internal let send: () -> Void
    @Binding internal var draft: String

    internal var body: some View {
        VStack(spacing: 0) {
            if roots.isEmpty {
                VStack(spacing: 12) {
                    persona.bubbleAvatar(size: 54).accessibilityHidden(true)
                    Text("Chat with \(persona.name)").font(.title2.bold())
                    Text("Start a conversation. Replies stay in its thread.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(roots) { root in
                                rootRow(root)
                            }
                        }
                        .frame(maxWidth: 760, alignment: .leading)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: roots.last?.id) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
            PrivateChatComposer(prompt: "Message \(persona.name)…", identifier: "portalFirstMessage",
                                draft: $draft, disabled: false, shortcutEnabled: selected == nil, send: send)
                .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rootRow(_ root: PrivateChatThreads.Root) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("You").font(.subheadline.bold())
            Text(verbatim: root.text).textSelection(.enabled)
            Button { open(root.id) } label: {
                Label {
                    if root.replyCount == 0 {
                        Text("Open Thread")
                    } else {
                        Text(root.replyCount == 1 ? "1 reply" : "\(root.replyCount) replies")
                    }
                } icon: {
                    Image(systemName: "bubble.left.and.bubble.right")
                }
                .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .accessibilityAddTraits(selected == root.id ? .isSelected : [])
            .accessibilityIdentifier("portalOpenThread")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(root.id)
    }
}

internal struct PrivateChatComposer: View {
    internal let prompt: String
    internal let identifier: String
    @Binding internal var draft: String
    internal let disabled: Bool
    internal var shortcutEnabled = true
    internal var queuesReply = false
    internal let send: () -> Void

    internal var body: some View {
        HStack(spacing: 10) {
            TextField(prompt, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .accessibilityIdentifier(identifier)
            sendButton
        }
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: 760)
    }

    @ViewBuilder private var sendButton: some View {
        if shortcutEnabled {
            sendControl.keyboardShortcut(.return, modifiers: .command)
        } else {
            sendControl
        }
    }

    private var sendControl: some View {
        Button(action: send) {
            if queuesReply {
                Label("Queue", systemImage: "text.line.first.and.arrowtriangle.forward")
                    .font(.callout).padding(.trailing, 10)
                    .frame(minHeight: 44)
            } else {
                Label("Send", systemImage: "arrow.up.circle.fill")
                    .labelStyle(.iconOnly).font(.title2)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier(identifier + "Send")
    }
}
