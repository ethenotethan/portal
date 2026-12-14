import SwiftUI

internal struct PrivateChatView: View {
    internal let persona: Persona
    internal let roots: [PrivateChatThreads.Root]
    internal let selected: UUID?
    internal let reminderCounts: [UUID: Int]
    internal let open: (UUID) -> Void
    internal let send: () -> Void
    internal let ownProfile: () -> Void
    internal let status: (PrivateChatThreads.Root) -> PrivateChatThreads.Status
    internal let catalog: ModelCatalog?
    @Binding internal var model: PrivateChatModelChoice?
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
                    // Keep minimum-height queries from measuring the whole lazy root list.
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
                    .frame(minHeight: 0, maxHeight: .infinity)
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: roots.last?.id) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                PrivateChatModelMenu(title: "New thread model", selection: model, catalog: catalog,
                                     allowsDefault: true, select: { model = $0 })
                    .accessibilityIdentifier("portalRootModel")
                PrivateChatComposer(prompt: "Message \(persona.name)…", identifier: "portalFirstMessage",
                                    draft: $draft, disabled: false, send: send)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rootRow(_ root: PrivateChatThreads.Root) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PrivateChatAuthor(sentAt: root.sentAt, timestampID: "portalRootTimestamp", profile: ownProfile)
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
            Text(status(root).rawValue).font(.caption).foregroundStyle(.secondary)
            if let count = reminderCounts[root.id], count > 0 {
                Text(count == 1 ? "Needs attention · 1 reminder" : "Needs attention · \(count) reminders")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("portalRootReminderStatus")
            }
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
    internal var queuesReply = false
    internal let send: () -> Void

    private var canSend: Bool { !disabled && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    internal var body: some View {
        HStack(spacing: 10) {
            editor
                .onKeyPress(.return, phases: [.down, .repeat]) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    if press.phase == .down, canSend { send() }
                    return .handled
                }
                .accessibilityIdentifier(identifier)
            sendControl
        }
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: 760)
    }


    @ViewBuilder private var editor: some View {
        #if os(macOS)
        // The multiline TextField's AppKit field editor consumes Shift–Return.
        // TextEditor preserves native newline insertion at the caret.
        TextEditor(text: $draft)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(height: 48)
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(prompt)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(prompt)
        #else
        TextField(prompt, text: $draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...6)
        #endif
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
        .disabled(!canSend)
        .accessibilityIdentifier(identifier + "Send")
    }
}

internal struct PrivateChatAuthor: View {
    internal let sentAt: Date?
    internal let timestampID: String
    internal let profile: () -> Void

    internal var body: some View {
        HStack(spacing: 8) {
            Button(action: profile) {
                Label("You", systemImage: "person.crop.circle").font(.subheadline.bold())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Your profile")
            .accessibilityIdentifier("portalOwnProfile")
            PrivateChatTimestamp(date: sentAt, identifier: timestampID)
        }
    }
}

internal struct PrivateChatTimestamp: View {
    internal let date: Date?
    internal let identifier: String

    internal var body: some View {
        if let date {
            Text(date, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(identifier)
        }
    }
}
