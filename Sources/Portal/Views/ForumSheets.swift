import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The forum's sheets: a channel's context and agent, the reader's name, a new
// channel, and the people. Each is presented by `ForumView` or its channel
// view, which hands on the `ForumStore`.

// MARK: - Agent session

/// What the agent did to write one reply: the turns of the session behind the
/// thread, read-only. The session is the channel agent's and lives in that
/// agent's profile, so it is fetched through the forum rather than opened in
/// the chat, which only knows this client's own sessions.
internal struct ForumSessionSheet: View {
    internal let reply: ForumMessage

    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [ForumSessionRow]?
    @State private var isLoading = true

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("What Portal did").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let rows, !rows.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(rows) { row in
                            rowView(row)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(store.failure ?? "This session has nothing to show.")
                    .font(.callout)
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 420)
        .task {
            rows = await store.threadSession(messageID: reply.id)
            isLoading = false
        }
    }

    @ViewBuilder
    private func rowView(_ row: ForumSessionRow) -> some View {
        switch row.kind {
        case .tool(let name, let preview):
            Label(preview.isEmpty ? name : "\(name)  \(preview)", systemImage: "wrench.and.screwdriver")
                .font(.system(size: 11, design: .monospaced))
                .monospaced()
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
        case .said(let byAgent, let text):
            VStack(alignment: .leading, spacing: 3) {
                Text(byAgent ? "Portal" : "Asked")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(byAgent ? Theme.accent : Theme.tertiary)
                if byAgent {
                    MarkdownContentView(text: text).equatable()
                } else {
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - Channel context

internal struct ForumContextSheet: View {
    internal let channel: ForumChannel

    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    private static let limit = 6000

    internal var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Context for #\(channel.name)").font(.headline)
            Text("The agent is given this, and the channel's recent conversation, every time it starts a "
                 + "session here. Use it for what should outlast the conversation: what the channel is "
                 + "for, where things live, how you want answers. Everyone in the forum can read and edit it.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 13))
                .frame(minHeight: 180)
                .padding(4)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier("forumContextEditor")
            HStack {
                Text("\(text.count) / \(Self.limit)")
                    .font(.caption2)
                    .foregroundStyle(text.count > Self.limit ? Theme.warning : Theme.tertiary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        if await store.updateContext(channel.id, context: text) { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.count > Self.limit || text == channel.context)
            }
            if let failure = store.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning)
            }
        }
        .padding(20)
        .frame(minWidth: 440)
        .onAppear { text = channel.context }
    }
}

// MARK: - Channel agent

/// The owner's view of who answers in a channel and what that agent can
/// reach. The agent is a profile on the gateway, separate from the owner's
/// own: a clone with the same model, keys and skills, none of the owner's
/// memory or artifacts, and a sandbox that mounts only the folders listed here.
internal struct ForumAgentSheet: View {
    internal let channel: ForumChannel

    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var profile = ""
    @State private var folders = ""
    @State private var status: ForumAgentStatus?
    @State private var setup: ForumAgentSetup?
    @State private var isWorking = false

    private var trimmedProfile: String { profile.trimmingCharacters(in: .whitespaces) }

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Agent for #\(channel.name)").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Text("Whoever mentions the agent here gets this one. It is a separate copy of your agent: the "
                 + "same model, keys and skills, but its own memory and artifacts, and a sandbox that sees "
                 + "only the folders below. Your own agent never answers in the forum.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                TextField("Profile", text: $profile)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("forumAgentProfile")
                Button("Use for this channel") {
                    Task {
                        isWorking = true
                        if await store.bindAgent(channel.id, profile: trimmedProfile) { await refreshStatus() }
                        isWorking = false
                    }
                }
                .disabled(isWorking || trimmedProfile.isEmpty || trimmedProfile == channel.agentProfile)
            }
            statusLine

            Divider().overlay(Theme.border)
            Text("Folders this agent can see").font(.subheadline.weight(.semibold))
            Text("One path on the gateway's machine per line. Read-only unless the line ends in “ rw”.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
            TextEditor(text: $folders)
                .font(.system(size: 12, design: .monospaced))
                .monospaced()
                .frame(minHeight: 70)
                .padding(4)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier("forumAgentFolders")
            HStack {
                Spacer()
                Button(status?.isReady == true ? "Update sandbox" : "Set up agent") {
                    Task {
                        isWorking = true
                        if let result = await store.setUpAgent(
                            profile: trimmedProfile, folders: ForumSharedFolder.parse(folders)) {
                            setup = result
                            status = result.status
                        }
                        isWorking = false
                    }
                }
                .disabled(isWorking || trimmedProfile.isEmpty)
                .accessibilityIdentifier("forumAgentSetup")
            }
            if let setup { review(setup) }
            if let failure = store.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(minWidth: 480)
        .task {
            profile = channel.agentProfile
            await refreshStatus()
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status {
            Label(
                status.problem ?? "“\(status.profile)” is set up and sandboxed.",
                systemImage: status.isReady ? "checkmark.shield" : "exclamationmark.triangle"
            )
            .font(.caption)
            .foregroundStyle(status.isReady ? Theme.success : Theme.warning)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func review(_ setup: ForumAgentSetup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(setup.created ? "Created “\(setup.status.profile)” as a copy of your agent."
                               : "Updated “\(setup.status.profile)”.")
                .font(.caption.weight(.semibold))
            if !setup.dockerAvailable {
                Text("No docker command was found on the gateway's machine. Until there is one, this agent's "
                     + "shell tools will fail.")
                    .foregroundStyle(Theme.warning)
            }
            if !setup.removed.isEmpty {
                Text("Removed from the copy: \(setup.removed.joined(separator: ", ")). Add back what a forum "
                     + "agent should have.")
            }
            if !setup.keys.isEmpty {
                Text("It holds these keys: \(setup.keys.joined(separator: ", ")). Remove any that reach a "
                     + "private account from the profile's .env.")
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
    }

    private func refreshStatus() async {
        status = await store.agentStatus(profile: trimmedProfile.isEmpty ? channel.agentProfile : trimmedProfile)
    }
}

// MARK: - Name

internal struct ForumRenameSheet: View {
    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your name in the forum").font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumRenameField")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        if await store.renameMe(name) { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let failure = store.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
        .onAppear { name = store.me?.name ?? "" }
    }
}

// MARK: - New channel

internal struct ForumNewChannelSheet: View {
    internal let onCreated: (ForumChannel) -> Void

    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var topic = ""

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New channel").font(.headline)
            TextField("name (a-z, 0-9, - and _)", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumChannelName")
            TextField("Topic (optional)", text: $topic)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    Task {
                        if let channel = await store.createChannel(name: name, topic: topic) {
                            onCreated(channel)
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let failure = store.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
    }
}

// MARK: - People

internal struct ForumMembersSheet: View {
    internal let gatewayAddress: String

    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var role: ForumPerson.Role = .member
    @State private var invitation: ForumInvitation?

    internal var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("People").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.members) { person in
                        HStack {
                            Text(person.name).foregroundStyle(Theme.primary)
                            Text(person.role.rawValue)
                                .font(.caption)
                                .foregroundStyle(Theme.tertiary)
                            Spacer()
                            if store.me?.isManager == true, person.role != .owner, person.id != store.me?.id {
                                Button("Revoke", role: .destructive) {
                                    Task { await store.revoke(person.id) }
                                }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 80, maxHeight: 220)

            if store.me?.isManager == true {
                Divider().overlay(Theme.border)
                inviteForm
            }
            if let failure = store.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning)
            }
        }
        .padding(20)
        .frame(minWidth: 380)
    }

    @ViewBuilder
    private var inviteForm: some View {
        Text("Invite someone").font(.subheadline.weight(.semibold))
        HStack {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumInviteName")
            Picker("Role", selection: $role) {
                Text("Member").tag(ForumPerson.Role.member)
                Text("Admin").tag(ForumPerson.Role.admin)
            }
            .labelsHidden()
            .frame(width: 110)
            Button("Invite") {
                Task {
                    if let made = await store.invite(name: name, role: role) {
                        invitation = made
                        name = ""
                    }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        Text(role == .admin
             ? "An admin can use everything on this gateway: sessions, files and artifacts."
             : "A member can use the forum only. Anything they ask the agent to do still runs on this gateway.")
            .font(.caption)
            .foregroundStyle(Theme.tertiary)
            .fixedSize(horizontal: false, vertical: true)
        if let invitation {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sign-in for \(invitation.member.name). It is shown once: copy it now.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondary)
                HStack {
                    Text(invitation.token)
                        .font(.system(size: 11, design: .monospaced))
                        .monospaced()
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let link = invitation.signInLink(gateway: gatewayAddress) {
                        Button("Copy sign-in link") { Self.copy(link.absoluteString) }
                            .accessibilityIdentifier("forumCopySignInLink")
                    }
                    Button("Copy token") { Self.copy(invitation.token) }
                }
                Text("Send them the link: opening it on a device with Portal signs them in as "
                     + "\(invitation.member.name). It must reach them privately, since anyone who has it "
                     + "can sign in as them. The address in it is the one this Portal uses, so it only "
                     + "works where they can reach \(gatewayAddress). Without the link, the token goes "
                     + "where Portal asks for the API key.")
                    .font(.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
