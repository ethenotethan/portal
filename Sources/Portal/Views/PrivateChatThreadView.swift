import SwiftUI

internal struct PrivateChatThreadView: View {
    @EnvironmentObject private var chat: ChatViewModel
    @State private var showsActivity = false
    @State private var switchingModel = false
    @State private var modelNotice: String?
    @State private var modelConfirmation: ModelSwitchConfirmation?
    #if os(macOS)
    @State private var visibleRow: TranscriptRow?
    @State private var followingTail = true

    private enum TranscriptRow: Hashable { case root, message(UUID), update(CommitmentThreadReply.ID), tail }
    #endif
    internal let root: PrivateChatThreads.Root
    internal let persona: Persona
    internal let ready: Bool
    internal let connected: Bool
    internal let waiting: Bool
    internal let error: String?
    internal let busyReplyNotice: String?
    internal let sendingBusyReply: Bool
    internal let commitments: [PromptCommitment]
    internal let focusedCommitment: PromptCommitment?
    internal let followControl: CommitmentFollowControl?
    internal let commitmentUpdates: [CommitmentThreadReply]
    internal let scheduledReviews: [CommitmentReviewActivity]
    internal let openCommitment: (PromptCommitment) -> Void
    @Binding internal var draft: String
    internal let toggleExpansion: (() -> Void)?
    internal let expanded: Bool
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
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 32, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(showsActivity ? "Hide session activity" : "Show session activity")
                    .accessibilityLabel("Session activity")
                    .accessibilityValue(showsActivity ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("portalThreadSessionActivity")
                }
                #if os(macOS)
                if let toggleExpansion {
                    Button(expanded ? "Restore Split" : "Expand Thread",
                           systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           action: toggleExpansion)
                        .labelStyle(.iconOnly)
                        .help(expanded ? "Restore Split" : "Expand Thread")
                        .accessibilityIdentifier("portalExpandThread")
                }
                Button("Back to Chat", systemImage: "chevron.left", action: close)
                    .help("Back to Chat")
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("portalCloseThread")
                #else
                Button("Close Thread", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("portalCloseThread")
                #endif
            }
            .padding(14)
            Divider()
            linkedCommitments
            transcript
                .frame(minHeight: showsActivity ? 60 : nil)
            if showsActivity, ready, let key = root.sessionKey,
               let activity = chat.privateThreadActivity(expectedKey: key) {
                Divider()
                activityPane(activity)
                    .id(key)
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

    @ViewBuilder
    private var linkedCommitments: some View {
        if !commitments.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let primary = focusedCommitment ?? (commitments.count == 1 ? commitments.first : nil) {
                    Label(primary.status.label, systemImage: "flag.fill")
                        .font(.caption.bold()).foregroundStyle(Theme.accent)
                    Text(primary.desiredResult).font(.subheadline.bold()).lineLimit(2)
                        .accessibilityIdentifier("portalThreadCommitment")
                    if primary.status != .closed && primary.status != .dropped {
                        if let blocker = primary.blocker {
                            Text(blocker).font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        Text("\(primary.nextActor) · \(primary.nextAction)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Button("View in Autopilot", systemImage: "arrow.up.right") { openCommitment(primary) }
                        .accessibilityIdentifier("portalLinkedCommitment")
                }
                if commitments.count > 1 {
                    Menu("Linked Commitments (\(commitments.count))", systemImage: "flag") {
                        ForEach(commitments) { item in
                            Button("\(item.status.label): \(item.desiredResult)") { openCommitment(item) }
                        }
                    }
                }
                if let followControl { followControl.id(followControl.identity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 14)
            .padding(.top, 10)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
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
        .privateChatReadingGrid()
        .padding(.vertical, 14)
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

    private func activityPane(_ activity: PrivateThreadActivity) -> some View {
        let delegated = activity.messages.filter { !$0.attachedRuns.isEmpty }
        let hasDetails = !scheduledReviews.isEmpty || !delegated.isEmpty
        return Group {
            if hasDetails {
                // Give Activity one viewport. Separate vertical scroll views below the fixed
                // chart can receive no height even though their section headings still fit.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // Put the latest scheduled outcome in view even when the chart
                        // is taller than the available viewport in a short split window.
                        if !scheduledReviews.isEmpty { scheduledReviewActivity }
                        activityGraph(activity)
                        if !delegated.isEmpty {
                            Divider()
                            Text("Delegated work").font(.caption.bold()).foregroundStyle(.secondary)
                                .padding(.horizontal, 14).padding(.top, 6)
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(delegated.reversed()) { message in
                                    AttachedRunCards(message: message, chat: chat)
                                }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 4)
                        }
                    }
                }
                .accessibilityIdentifier("portalThreadActivityScroll")
                .frame(minHeight: 0, maxHeight: activity.graph.turns.isEmpty ? 225 : 345)
            } else {
                activityGraph(activity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("portalThreadSessionActivityPane")
        .layoutPriority(hasDetails ? 1 : 0)
    }

    private func activityGraph(_ activity: PrivateThreadActivity) -> some View {
        let graph = activity.graph
        return VStack(alignment: .leading, spacing: 0) {
            if graph.turns.isEmpty {
                Text("Activity").font(.headline).accessibilityAddTraits(.isHeader)
                    .padding([.horizontal, .top], 12)
                Text(activity.live ? "No tools have run yet." : "No tool calls were recorded.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(12)
            } else {
                SessionThoughtGraphView(turns: graph.turns, isStreaming: graph.liveTurnID != nil,
                                        compactActivity: true, liveTurnID: graph.liveTurnID)
                    .frame(height: 215)
                    .clipped()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("portalThreadActivityFlamechart")
            }
        }
    }

    private var scheduledReviewActivity: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Scheduled Commitment reviews")
                .font(.caption.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 14)
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(scheduledReviews) { review in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(review.state.label, systemImage: "clock.arrow.circlepath")
                            .font(.callout)
                        if let item = commitments.first(where: { $0.id == review.commitmentID }) {
                            Text(item.desiredResult).font(.caption)
                        }
                        Text("Dispatched: \(Date(timeIntervalSince1970: review.startedAt).formatted())")
                            .font(.caption).foregroundStyle(.secondary)
                        if let finish = review.finishedAt {
                            Text("Finished: \(Date(timeIntervalSince1970: finish).formatted())")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if review.progressUpdateID != nil {
                            Text("Progress posted to this thread").font(.caption)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("portalScheduledCommitmentReview")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.bottom, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("portalScheduledCommitmentReviews")
    }

    @ViewBuilder private var transcript: some View {
        #if os(macOS)
        if #available(macOS 15, *) {
            ScrollViewReader { proxy in
                transcriptScroll
                    .scrollPosition(id: $visibleRow)
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .onScrollGeometryChange(for: TailGeometry.self) { geometry in
                        TailGeometry(content: geometry.contentSize, viewport: geometry.containerSize,
                                     nearEnd: geometry.contentSize.height - geometry.visibleRect.maxY <= 28)
                    } action: { old, new in
                        // Reflow isn't user intent. A reader who left the tail stays put.
                        if new.content == old.content && new.viewport == old.viewport { followingTail = new.nearEnd }
                    }
                    .onChange(of: ready) { _, loaded in
                        if loaded && followingTail { proxy.scrollTo(TranscriptRow.tail, anchor: .bottom) }
                    }
                    .onChange(of: replies.last?.id) { _, _ in
                        if followingTail { proxy.scrollTo(TranscriptRow.tail, anchor: .bottom) }
                    }
                    .onChange(of: commitmentUpdates.last?.id) { _, _ in
                        if followingTail { proxy.scrollTo(TranscriptRow.tail, anchor: .bottom) }
                    }
            }
        } else {
            transcriptScroll.scrollPosition(id: $visibleRow)
        }
        #else
        transcriptScroll.defaultScrollAnchor(.bottom)
        #endif
    }

    #if os(macOS)
    private struct TailGeometry: Equatable {
        let content: CGSize
        let viewport: CGSize
        let nearEnd: Bool
    }
    #endif

    private var transcriptScroll: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                userRow(root.text, sentAt: root.sentAt, timestampID: "portalRootTimestamp")
                    #if os(macOS)
                    .id(TranscriptRow.root)
                    #endif
                Divider()
                ForEach(replies) { message in
                    replyRow(message)
                        #if os(macOS)
                        .id(TranscriptRow.message(message.id))
                        #endif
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
                    #if os(macOS)
                    .id(TranscriptRow.update(update.id))
                    #endif
                }
                #if os(macOS)
                Color.clear.frame(height: 1).id(TranscriptRow.tail).accessibilityHidden(true)
                #endif
            }
            #if os(macOS)
            .scrollTargetLayout()
            #endif
            .privateChatReadingGrid()
            .padding(.vertical, 16)
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .accessibilityIdentifier("portalThreadTranscript")
    }

    @ViewBuilder private func replyRow(_ message: ChatMessage) -> some View {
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
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
