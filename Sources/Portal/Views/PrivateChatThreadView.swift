import SwiftUI

internal struct PrivateChatThreadView: View {
    @EnvironmentObject private var chat: ChatViewModel
    @State private var showsActivity = false
    @State private var switchingModel = false
    @State private var modelNotice: String?
    @State private var modelConfirmation: ModelSwitchConfirmation?
    internal let root: PrivateChatThreads.Root
    internal let persona: Persona
    internal let ready: Bool
    internal let connected: Bool
    internal let waiting: Bool
    internal let error: String?
    internal let busyReplyNotice: String?
    internal let sendingBusyReply: Bool
    internal let commitment: PromptCommitment?
    internal let followControl: CommitmentFollowControl?
    internal let commitmentUpdates: [CommitmentThreadReply]
    @Binding internal var draft: String
    internal let close: () -> Void
    internal let profile: () -> Void
    internal let ownProfile: () -> Void
    internal let retry: () -> Void
    internal let send: () -> Void
    internal let sendBusy: (PrivateThreadBusyAction) -> Void

    private var running: Bool { ready && chat.isStreaming }
    private var canUseBusyActions: Bool { running && chat.supportsPrivateBusyReplies }

    private var replies: [ChatMessage] {
        guard ready else { return [] }
        return PrivateChatThreads.replies(in: chat.messages)
    }

    internal var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Thread").font(.headline)
                Spacer()
                if ready && root.sessionKey != nil {
                    Button {
                        showsActivity.toggle()
                    } label: {
                        Label("Session activity", systemImage: showsActivity ? "chevron.down" : "chevron.right")
                    }
                    .font(.caption)
                    .accessibilityValue(showsActivity ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("portalThreadSessionActivity")
                }
                Button("Close Thread", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("portalCloseThread")
            }
            .padding(14)
            Divider()
            if let commitment {
                VStack(alignment: .leading, spacing: 6) {
                    Label(commitment.status.label, systemImage: "flag.fill")
                        .font(.caption.bold()).foregroundStyle(Theme.accent)
                    Text(commitment.desiredResult).font(.subheadline.bold())
                        .accessibilityIdentifier("portalThreadCommitment")
                    Text(commitment.nextAction).font(.caption).foregroundStyle(.secondary)
                    if let followControl {
                        followControl.id(followControl.identity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }
            transcript
            if showsActivity, ready, let key = root.sessionKey,
               let activity = chat.privateThreadActivity(expectedKey: key) {
                Divider()
                activityPane(messages: activity.messages, tools: activity.tools, live: activity.live)
                    .frame(maxHeight: 200)
                    .background(Theme.surface.opacity(0.45))
            }
            Divider()
            if ready, chat.pendingApproval != nil { ApprovalBanner() }
            if ready, chat.pendingClarify != nil { ClarifyBanner() }
            if waiting || (ready && chat.isStreaming) {
                Label(waiting ? "Opening thread…" : PrivateChatThreads.activity(for: Array(chat.activeToolCalls.values)),
                      systemImage: "ellipsis.bubble")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("portalThreadActivity")
                    .padding(.top, 8)
            } else if let error = error ?? (ready && !connected ? "Reconnect to send a reply." : nil) {
                VStack(spacing: 6) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    if !ready || !connected { Button("Retry", action: retry) }
                }
                .padding(.top, 8)
            }
            composer
        }
        .background(Theme.background)
        .task(id: ready && connected ? chat.currentSessionID : nil) {
            if ready && connected { await chat.refreshModelCatalog() }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if ready, let key = root.sessionKey { modelPicker(key: key) }
            if let modelNotice { Text(modelNotice).font(.caption).foregroundStyle(.secondary) }
            if running {
                HStack {
                    Button("Stop response", systemImage: "stop.circle") { Task { await chat.interrupt() } }
                        .disabled(sendingBusyReply || !connected)
                    if canUseBusyActions {
                        Button("Steer current reply", systemImage: "arrow.turn.up.right") { sendBusy(.steer) }
                            .disabled(sendingBusyReply || waiting || !connected ||
                                      draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("portalThreadSteer")
                    }
                }
                .font(.callout)
            }
            if sendingBusyReply || busyReplyNotice != nil {
                Text(sendingBusyReply ? "Sending…" : busyReplyNotice ?? "")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("portalThreadBusyReceipt")
            }
            PrivateChatComposer(prompt: "Reply to \(persona.name)…", identifier: "portalThreadReply",
                                draft: $draft, disabled: !ready || !connected || waiting || sendingBusyReply || switchingModel ||
                                    (running && !canUseBusyActions), queuesReply: canUseBusyActions,
                                send: canUseBusyActions ? { sendBusy(.queue) } : send)
        }
        .padding(14)
    }

    private func modelPicker(key: String) -> some View {
        let model = chat.currentModel
        let provider = chat.modelCatalog.flatMap { AgentModel.normalize($0.currentModel) == AgentModel.normalize(model)
            ? $0.currentProvider : nil }
        return PrivateChatModelMenu(title: "Thread model",
                                    selection: model.isEmpty ? nil : PrivateChatModelChoice(id: model, provider: provider),
                                    catalog: chat.modelCatalog) { choice in
            if let choice { changeModel(choice, key: key, confirmed: false) }
        }
        .disabled(!connected || running || waiting || switchingModel)
        .accessibilityIdentifier("portalThreadModel")
        .alert("Change thread model?", isPresented: Binding(
            get: { modelConfirmation != nil }, set: { if !$0 { modelConfirmation = nil } }
        ), presenting: modelConfirmation) { confirmation in
            Button("Switch Model") {
                changeModel(PrivateChatModelChoice(id: confirmation.model, provider: confirmation.provider),
                            key: key, confirmed: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in Text(confirmation.message) }
    }

    private func changeModel(_ choice: PrivateChatModelChoice, key: String, confirmed: Bool) {
        guard !switchingModel else { return }
        switchingModel = true
        modelNotice = nil
        Task {
            defer { switchingModel = false }
            do {
                let outcome = try await chat.switchPrivateThreadModel(choice, expectedKey: key, confirmed: confirmed)
                if outcome.confirmRequired {
                    modelConfirmation = ModelSwitchConfirmation(model: choice.id, message: choice.confirmationText(outcome),
                                                               provider: choice.provider)
                } else if !outcome.warning.isEmpty {
                    modelNotice = outcome.warning
                }
            } catch {
                modelNotice = "Couldn’t switch this thread’s model."
            }
        }
    }

    private func activityPane(messages: [ChatMessage], tools: [ToolCallRecord], live: Bool) -> some View {
        let completed = messages.filter { !$0.toolCalls.isEmpty || !$0.attachedRuns.isEmpty }
        // Guard the scroll view itself; the outer frame only caps the pane's height.
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Label(live ? "Session is running" : "Recorded session activity",
                      systemImage: live ? "waveform.path" : "clock.arrow.circlepath")
                    .font(.subheadline.bold())
                if completed.isEmpty && tools.isEmpty {
                    Text(live ? "No tools have run yet." : "No tools or delegated work were recorded.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !tools.isEmpty {
                    ToolTrailView(tools: tools, reasoning: nil, reasoningTokens: nil,
                                  toolTokens: nil, isStreaming: live)
                }
                ForEach(completed.reversed()) { message in
                    VStack(alignment: .leading, spacing: 8) {
                        if !message.toolCalls.isEmpty {
                            ToolTrailView(tools: message.toolCalls, reasoning: nil, reasoningTokens: nil,
                                          toolTokens: nil, isStreaming: false)
                        }
                        if !message.attachedRuns.isEmpty {
                            Text("Delegated work").font(.caption.bold()).foregroundStyle(.secondary)
                            AttachedRunCards(message: message, chat: chat)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .accessibilityIdentifier("portalThreadSessionActivityPane")
    }

    private var transcript: some View {
        // Match ChatView: don't measure every lazy row to answer a minimum-height query.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                userRow(root.text, sentAt: root.sentAt, timestampID: "portalRootTimestamp")
                Divider()
                ForEach(replies) { message in
                    if message.role == .user {
                        userRow(message.content, sentAt: message.sentAt, timestampID: "portalFollowUpTimestamp")
                    } else if PrivateThreadRichReply.Presentation(message: message).isVisible {
                        VStack(alignment: .leading, spacing: 7) {
                            assistantAuthor(sentAt: message.sentAt, timestampID: "portalReplyTimestamp")
                            PrivateThreadRichReply(message: message) { attachmentID in
                                await chat.downloadRemoteAttachment(attachmentID: attachmentID)
                            }
                        }
                    }
                }
                ForEach(commitmentUpdates) { update in
                    VStack(alignment: .leading, spacing: 7) {
                        assistantAuthor(sentAt: Date(timeIntervalSince1970: update.createdAt),
                                        timestampID: update.isReminder ? "portalReminderTimestamp" : "portalProgressTimestamp")
                        Text(update.isReminder ? "Needs Attention" : "Progress Update")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(update.isReminder ? Theme.accent : Color.secondary)
                            .accessibilityIdentifier(update.isReminder ? "portalThreadAttentionLabel" : "portalThreadProgressLabel")
                        Text(verbatim: update.text)
                            .textSelection(.enabled)
                            .accessibilityIdentifier(update.isReminder ? "portalThreadReminder" : "portalThreadProgress")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .defaultScrollAnchor(.bottom)
    }

    private func assistantAuthor(sentAt: Date?, timestampID: String) -> some View {
        HStack(spacing: 8) {
            Button(action: profile) {
                HStack(spacing: 8) {
                    persona.bubbleAvatar(size: 26).accessibilityHidden(true)
                    Text(persona.name).font(.subheadline.bold())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(persona.name) Profile")
            .accessibilityIdentifier("portalThreadProfile")
            PrivateChatTimestamp(date: sentAt, identifier: timestampID)
        }
    }

    private func userRow(_ text: String, sentAt: Date?, timestampID: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            PrivateChatAuthor(sentAt: sentAt, timestampID: timestampID, profile: ownProfile)
            Text(verbatim: text).textSelection(.enabled)
        }
    }
}

internal struct CommitmentFollowControl: View {
    private enum MuteState {
        case unknown, confirmed(Bool), failed(String)
    }

    internal let item: PromptCommitment
    internal let client: GatewayClient
    internal let isCurrent: () -> Bool
    internal let identity: [String]
    @State private var decision: CommitmentFollowDecision?
    @State private var busy = false
    @State private var notice: String?
    @State private var supportsMute = false
    @State private var muteState = MuteState.unknown

    internal var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let decision {
                Button(decision.enabled ? "Unfollow" : "Follow this Commitment",
                       systemImage: decision.enabled ? "person.badge.minus" : "person.badge.plus") {
                    guard !busy, isCurrent() else { return }
                    busy = true
                    Task { await change(decision) }
                }
                .disabled(busy)
                .accessibilityIdentifier("portalCommitmentFollow")
                if decision.enabled && supportsMute {
                    muteControl
                }
            } else if let notice {
                Text(notice).foregroundStyle(.secondary)
                Button("Refresh follow status") {
                    guard !busy, isCurrent() else { return }
                    busy = true
                    Task { await refresh() }
                }
                .disabled(busy)
            }
        }
        .font(.caption)
        .task {
            busy = true
            await refresh()
        }
    }

    @ViewBuilder private var muteControl: some View {
        if case .confirmed(let muted) = muteState {
            Button(muted ? "Unmute alerts" : "Mute alerts", systemImage: muted ? "bell.slash" : "bell") {
                guard !busy, isCurrent() else { return }
                busy = true
                Task { await changeMute(to: !muted) }
            }
            .accessibilityHint("Changes notifications only. Updates still appear in this thread.")
            .accessibilityIdentifier("portalCommitmentMute")
            .disabled(busy)
        } else if case .failed(let message) = muteState {
            Text(message).foregroundStyle(.secondary)
            Button("Refresh alert setting") {
                guard !busy, isCurrent() else { return }
                busy = true
                Task {
                    defer { busy = false }
                    await refreshMute()
                }
            }
            .disabled(busy)
        }
    }

    private func refresh() async {
        defer { busy = false }
        guard isCurrent(), !Task.isCancelled else { return }
        let capabilities = await client.capabilities()
        guard isCurrent(), !Task.isCancelled else { return }
        supportsMute = capabilities.supportsCommitmentPushMute
        guard capabilities.supportsCommitmentFollow else {
            if case .fallback = capabilities.source { notice = "Couldn’t check follow status." }
            return
        }
        do {
            let current = try await client.commitmentFollow(item)
            guard isCurrent(), !Task.isCancelled else { return }
            decision = current
            notice = nil
            if current?.enabled == true, supportsMute { await refreshMute() }
        } catch {
            guard isCurrent(), !Task.isCancelled else { return }
            notice = "Couldn’t check follow status."
        }
    }

    private func change(_ previous: CommitmentFollowDecision) async {
        defer { busy = false }
        guard isCurrent() else { return }
        do {
            let current = try await client.setCommitmentFollow(item, enabled: !previous.enabled, from: previous)
            guard isCurrent() else { return }
            decision = current
            muteState = .unknown
            if current.enabled, supportsMute { await refreshMute() }
        } catch {
            guard isCurrent() else { return }
            decision = nil
            notice = "Couldn’t confirm the change. Refresh before trying again."
        }
    }

    private func refreshMute() async {
        guard isCurrent(), !Task.isCancelled else { return }
        do {
            let current = try await client.commitmentPushMuted(item)
            guard isCurrent(), !Task.isCancelled else { return }
            muteState = .confirmed(current)
        } catch {
            guard isCurrent(), !Task.isCancelled else { return }
            muteState = .failed("Couldn’t check the alert setting.")
        }
    }

    private func changeMute(to newValue: Bool) async {
        defer { busy = false }
        guard isCurrent() else { return }
        do {
            try await client.setCommitmentPushMuted(item, muted: newValue)
            await refreshMute()
        } catch {
            guard isCurrent() else { return }
            muteState = .failed("Couldn’t confirm the alert change. Refresh before trying again.")
        }
    }
}
