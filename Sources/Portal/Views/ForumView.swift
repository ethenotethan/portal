import SwiftUI


/// The forum on the connected gateway: channels on the left, the open
/// channel's conversation on the right. Everyone connected to the gateway sees
/// the same thing, and a message that mentions the agent is answered in its
/// thread.
internal struct ForumView: View {
    /// Shown as a close control when the forum is one surface among others.
    internal var onClose: (() -> Void)?
    /// The gateway this client is connected to, as the user wrote it. Goes
    /// into the sign-in link an invitation produces.
    internal var gatewayAddress: String = ""
    /// The token this client is connected with: what it signed in and got,
    /// or the gateway's key.
    internal var sessionToken: String = ""
    /// Leaves the gateway this client signed in to. Offered to everyone but
    /// the key's holder, whose connection is their own gateway.
    internal var onSignOut: (() -> Void)?
    /// Opens the sign-in form, to switch to another account or gateway.
    internal var onSwitchAccount: (() -> Void)?
    /// Adopts the admin account the key's holder just made for themselves.
    internal var onAdminAccount: ((ForumSignIn.Session) -> Void)?

    @EnvironmentObject private var store: ForumStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedChannelID: String?
    @State private var showsMembers = false
    @State private var showsNewChannel = false
    @State private var showsRename = false
    @State private var showsPassword = false
    @State private var showsAdminSetup = false

    private var selectedChannel: ForumChannel? {
        store.channels.first { $0.id == selectedChannelID } ?? store.channels.first
    }

    internal var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.border)
            if let failure = store.failure {
                failureBar(failure)
            }
            if store.me?.role == .owner, onAdminAccount != nil {
                // Connected with the gateway's key: nothing carries a name yet.
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.plus")
                    Text("You are connected with the gateway's key. Create an admin account in your own name.")
                    Spacer()
                    Button("Create account") { showsAdminSetup = true }
                        .accessibilityIdentifier("forumAdminSetup")
                }
                .font(.caption)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
                .background(Theme.surface)
            }
            if store.identity == nil {
                unavailable
            } else if horizontalSizeClass == .compact {
                compactContent
            } else {
                HStack(spacing: 0) {
                    channelList
                        .frame(width: 220)
                    Divider().overlay(Theme.border)
                    if let channel = selectedChannel {
                        ForumChannelView(channel: channel)
                            .id(channel.id)
                    } else {
                        Spacer()
                    }
                }
            }
        }
        .background(Theme.background)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await store.load() }
        .sheet(isPresented: $showsMembers) {
            ForumMembersSheet().environmentObject(store)
        }
        .sheet(isPresented: $showsPassword) {
            ForumPasswordSheet(token: sessionToken).environmentObject(store)
        }
        .sheet(isPresented: $showsAdminSetup) {
            ForumAdminSetupSheet(gatewayAddress: gatewayAddress) { onAdminAccount?($0) }
                .environmentObject(store)
        }
        .sheet(isPresented: $showsRename) {
            ForumRenameSheet().environmentObject(store)
        }
        .sheet(isPresented: $showsNewChannel) {
            ForumNewChannelSheet { selectedChannelID = $0.id }
                .environmentObject(store)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.accent)
            Text("Forum")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.primary)
            if let me = store.me {
                Menu {
                    Button("Change name…") { showsRename = true }
                    if me.username != nil {
                        Button("Change password…") { showsPassword = true }
                    }
                    if me.role == .owner, onAdminAccount != nil {
                        Button("Create my admin account…") { showsAdminSetup = true }
                    }
                    if let onSwitchAccount {
                        Button("Sign in as someone else…", action: onSwitchAccount)
                    }
                    if me.role != .owner, let onSignOut {
                        Button("Sign out", role: .destructive) {
                            Task {
                                await store.signOut(token: sessionToken)
                                onSignOut()
                            }
                        }
                    }
                } label: {
                    Text("Signed in as \(me.name) · \(me.role.rawValue)")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityIdentifier("forumIdentityMenu")
            }
            Spacer()
            Button {
                showsMembers = true
            } label: {
                Label("\(store.members.count)", systemImage: "person.2")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            .buttonStyle(.plain)
            .help("People in this forum")
            .accessibilityIdentifier("forumMembersButton")
            Button {
                Task {
                    await store.load()
                    if let channel = selectedChannel { await store.open(channel.id) }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
            }
            .buttonStyle(.plain)
            .help("Reload from the gateway")
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 26, height: 26)
                        .background(Theme.surfaceHover, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close forum")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func failureBar(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text(text).lineLimit(2)
            Spacer()
            Button("Dismiss") { store.failure = nil }
                .buttonStyle(.plain)
        }
        .font(.caption)
        .foregroundStyle(Theme.warning)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(Theme.surface)
    }

    private var unavailable: some View {
        VStack(spacing: 6) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 24))
                .foregroundStyle(Theme.tertiary)
            Text("No forum on this gateway")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Theme.secondary)
            Text("The connected gateway does not offer channels. Update the harness to use the forum.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var channelList: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.channels) { channel in
                        channelRow(channel, isSelected: channel.id == selectedChannel?.id)
                            .contentShape(Rectangle())
                            .onTapGesture { selectedChannelID = channel.id }
                            .contextMenu { archiveButton(for: channel) }
                    }
                }
                .padding(8)
            }
            Divider().overlay(Theme.border)
            Button {
                showsNewChannel = true
            } label: {
                Label("New channel", systemImage: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("forumNewChannelButton")
        }
        .background(Theme.surface.opacity(0.4))
    }

    private var compactContent: some View {
        NavigationStack {
            List {
                ForEach(store.channels) { channel in
                    NavigationLink(value: channel.id) {
                        channelRow(channel, isSelected: false)
                    }
                }
                Button {
                    showsNewChannel = true
                } label: {
                    Label("New channel", systemImage: "plus")
                }
            }
            .navigationDestination(for: String.self) { channelID in
                if let channel = store.channels.first(where: { $0.id == channelID }) {
                    ForumChannelView(channel: channel)
                        .navigationTitle("#\(channel.name)")
                }
            }
        }
    }

    private func channelRow(_ channel: ForumChannel, isSelected: Bool) -> some View {
        let unread = store.isUnread(channel) && !isSelected
        return HStack(spacing: 6) {
            Text("#")
                .foregroundStyle(Theme.tertiary)
            Text(channel.name)
                .fontWeight(unread ? .bold : .regular)
                .foregroundStyle(Theme.primary)
                .lineLimit(1)
            Spacer()
            if unread {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel("Unread")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isSelected ? Theme.accent.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
    }

    @ViewBuilder
    private func archiveButton(for channel: ForumChannel) -> some View {
        if store.me?.isManager == true {
            Button(role: .destructive) {
                Task { await store.archiveChannel(channel.id) }
            } label: {
                Label("Archive #\(channel.name)", systemImage: "archivebox")
            }
        }
    }
}

// MARK: - A channel

private struct ForumChannelView: View {
    let channel: ForumChannel

    @EnvironmentObject private var store: ForumStore
    @State private var draft = ""
    /// The agent reply whose session is being read.
    @State private var sessionOf: ForumMessage?
    /// The top-level message the composer answers; nil posts to the channel.
    @State private var replyTarget: ForumMessage?
    @State private var isSending = false
    @State private var showsContext = false
    @State private var showsAgent = false
    @FocusState private var composerFocused: Bool

    /// The channel as the store has it now, so an edit made here or by someone
    /// else shows without reopening the channel.
    private var live: ForumChannel {
        store.channels.first { $0.id == channel.id } ?? channel
    }

    private var channelHeader: some View {
        HStack(spacing: 8) {
            Text("#\(live.name)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.primary)
            if !live.topic.isEmpty {
                Text(live.topic)
                    .font(.caption)
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
            }
            Spacer()
            if store.me?.isManager == true {
                Button {
                    showsAgent = true
                } label: {
                    Label("Agent: \(live.agentProfile)", systemImage: "lock.shield")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondary)
                }
                .buttonStyle(.plain)
                .help("Which agent answers in this channel, and what it can reach")
                .accessibilityIdentifier("forumAgentButton")
            }
            Button {
                showsContext = true
            } label: {
                Label(live.context.isEmpty ? "Add context" : "Context",
                      systemImage: live.context.isEmpty ? "text.badge.plus" : "text.alignleft")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(live.context.isEmpty ? Theme.tertiary : Theme.accent)
            }
            .buttonStyle(.plain)
            .help("What the agent is told about this channel every time it starts a session here")
            .accessibilityIdentifier("forumContextButton")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            channelHeader
            Divider().overlay(Theme.border.opacity(0.5))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if store.hasOlderByChannel[channel.id] == true {
                            Button("Load older messages") {
                                Task { await store.loadOlder(channel.id) }
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(Theme.accent)
                        }
                        ForEach(store.topLevel(in: channel.id)) { message in
                            thread(message)
                        }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: store.messagesByChannel[channel.id]?.last?.id) { _, _ in
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
            }
            Divider().overlay(Theme.border)
            composer
        }
        .task {
            store.visibleChannelID = channel.id
            await store.open(channel.id)
        }
        .onDisappear {
            if store.visibleChannelID == channel.id { store.visibleChannelID = nil }
        }
        .sheet(isPresented: $showsContext) {
            ForumContextSheet(channel: live).environmentObject(store)
        }
        .sheet(isPresented: $showsAgent) {
            ForumAgentSheet(channel: live).environmentObject(store)
        }
        .sheet(item: $sessionOf) { reply in
            ForumSessionSheet(reply: reply).environmentObject(store)
        }
    }

    private static let bottomID = "forum-bottom"

    private func thread(_ root: ForumMessage) -> some View {
        let replies = store.replies(to: root.id, in: channel.id)
        return VStack(alignment: .leading, spacing: 8) {
            ForumMessageRow(message: root) { sessionOf = $0 }
            if !replies.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(replies) { reply in
                        ForumMessageRow(message: reply) { sessionOf = $0 }
                    }
                }
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.border).frame(width: 2)
                }
            }
            Button {
                replyTarget = root
                composerFocused = true
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .buttonStyle(.plain)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let replyTarget {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left")
                    Text("Replying to \(replyTarget.authorName): \(replyTarget.body)")
                        .lineLimit(1)
                    Spacer()
                    Button {
                        self.replyTarget = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop replying")
                }
                .font(.caption)
                .foregroundStyle(Theme.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(placeholder, text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    .onSubmit(send)
                    .accessibilityIdentifier("forumComposer")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(canSend ? Theme.accent : Theme.tertiary)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(12)
        .background(Theme.surface)
    }

    private var placeholder: String {
        let mention = store.identity?.agentMention ?? "@portal"
        return "Message #\(channel.name) — mention \(mention) to ask the agent"
    }

    private var canSend: Bool {
        !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        let body = draft
        let threadID = replyTarget?.id
        isSending = true
        Task {
            if await store.post(channelID: channel.id, body: body, threadID: threadID) {
                draft = ""
                replyTarget = nil
            }
            isSending = false
        }
    }
}

private struct ForumMessageRow: View {
    let message: ForumMessage
    /// Shows what the agent did to write this reply.
    let onViewSession: (ForumMessage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if message.isAgent {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.accent)
                }
                Text(message.authorName)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(message.isAgent ? Theme.accent : Theme.primary)
                Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(Theme.tertiary)
                if message.isAgent, message.sessionID != nil {
                    Button("View session") { onViewSession(message) }
                        .accessibilityIdentifier("forumViewSession")
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        switch message.status {
        case .working:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Working on it…")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
            }
        case .failed:
            Label(message.body, systemImage: "exclamationmark.triangle")
                .font(.system(size: 13))
                .foregroundStyle(Theme.warning)
                .textSelection(.enabled)
        case .posted:
            if message.isAgent {
                // The agent writes markdown; a person's message is shown as typed.
                MarkdownContentView(text: message.body)
                    .equatable()
            } else {
                Text(message.body)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.primary)
                    .textSelection(.enabled)
            }
        }
    }
}
