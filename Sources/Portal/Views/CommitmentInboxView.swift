import SwiftUI

internal struct CommitmentInboxView: View {
    internal let gateway: any CommitmentGateway
    @Binding internal var filter: PromptCommitment.Status?
    internal let hasThread: (String) -> Bool
    internal let onOpen: (PromptCommitment) -> Void
    @StateObject private var model = CommitmentInboxModel()
    @Binding internal var detail: PromptCommitment?
    internal var linkedThreads: (PromptCommitment) -> [PrivateChatThreads.Root] = { _ in [] }
    internal var onOpenLinkedThread: (PrivateChatThreads.Root, PromptCommitment) -> Void = { _, _ in }
    internal var isCurrent: () -> Bool = { true }
    @State private var loaded = false

    internal var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        chip(nil)
                        ForEach(PromptCommitment.Status.allCases, id: \.self) { chip($0) }
                    }
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("commitmentStatusFilter")
                if !loaded {
                    ProgressView("Loading commitments…").frame(maxWidth: .infinity, minHeight: 160)
                } else if model.unsupported {
                    ContentUnavailableView("Commitments unavailable", systemImage: "tray",
                                           description: Text("The connected gateway does not support commitments."))
                }
                if let error = model.error {
                    Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                } else if loaded && !model.unsupported {
                    commitmentList
                }
            }
            .padding(24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .task(id: ObjectIdentifier(gateway)) {
            loaded = false
            await model.connect(gateway)
            guard !Task.isCancelled else { return }
            loaded = true
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                await model.refresh()
            }
        }
        .sheet(item: $detail) { target in
            if loaded, isCurrent(), let item = model.currentDetail(for: target) {
                CommitmentStatusView(item: item, hasThread: hasThread(item.sourceSessionID),
                                     linkedThreads: linkedThreads(item), readError: model.error,
                                     onOpen: { if isCurrent() { onOpen(item) } },
                                     onOpenLinkedThread: { root in
                                         if isCurrent() { onOpenLinkedThread(root, item) }
                                     })
                    .id(item.id)
            } else if loaded {
                ContentUnavailableView("Commitment unavailable", systemImage: "flag.slash",
                                       description: Text(model.error ?? "This Commitment is no longer available on this gateway."))
            } else {
                ProgressView("Loading Commitment…").padding(24)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "flag.checkered")
                .font(.title2.weight(.semibold)).foregroundStyle(Theme.accent)
                .frame(width: 50, height: 50)
                .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 5) {
                Text("Commitments").font(.largeTitle.bold())
                Text("The outcomes you and Hermes are tracking.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { Task { await model.refresh() } } label: {
                Image(systemName: "arrow.clockwise").padding(8)
            }
            .buttonStyle(.plain).accessibilityLabel("Refresh commitments")
        }
    }

    private func chip(_ status: PromptCommitment.Status?) -> some View {
        let active = filter == status
        let count = status.map { value in model.items.count { $0.status == value } } ?? model.items.count
        return Button { filter = status } label: {
            HStack(spacing: 6) {
                Text(status?.label ?? "All commitments").fontWeight(active ? .semibold : .regular)
                Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .font(.callout).padding(.horizontal, 11).padding(.vertical, 8)
            .background(active ? Theme.accent.opacity(0.19) : Theme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(active ? Theme.accent.opacity(0.7) : Theme.border, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("commitmentFilter-\(status?.rawValue ?? "all")")
    }

    private var commitmentList: some View {
        let rows = model.items.filter { filter == nil || $0.status == filter }.sorted {
            let lhs = PromptCommitment.Status.allCases.firstIndex(of: $0.status) ?? 0
            let rhs = PromptCommitment.Status.allCases.firstIndex(of: $1.status) ?? 0
            return lhs == rhs ? $0.updatedAt > $1.updatedAt : lhs < rhs
        }
        return LazyVStack(spacing: 10) {
            if rows.isEmpty {
                ContentUnavailableView("No commitments here", systemImage: "tray",
                                       description: Text("Try another filter to see what Hermes is tracking."))
            }
            ForEach(rows) { item in row(item) }
        }
    }

    private func row(_ item: PromptCommitment) -> some View {
        Button { detail = item } label: {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: icon(item.status))
                    .font(.body.weight(.medium)).foregroundStyle(tint(item.status))
                    .frame(width: 40, height: 40)
                    .background(tint(item.status).opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.status.label.uppercased()).font(.caption2.bold()).tracking(0.8)
                        .foregroundStyle(tint(item.status))
                    Text(item.desiredResult).font(.headline).foregroundStyle(.primary)
                    if item.status != .closed && item.status != .dropped {
                        if let blocker = item.blocker {
                            Text(blocker).font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        Text("\(item.nextActor) · \(item.nextAction)")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("commitmentRow-\(item.id)")
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false) }
    }

    private func icon(_ status: PromptCommitment.Status) -> String {
        switch status {
        case .needsYou: "hand.raised"
        case .working: "arrow.trianglehead.clockwise"
        case .waiting: "clock"
        case .stalled: "exclamationmark.triangle"
        case .closed: "checkmark.circle"
        case .dropped: "minus.circle"
        }
    }

    private func tint(_ status: PromptCommitment.Status) -> Color {
        switch status {
        case .needsYou: .orange
        case .working: Theme.accent
        case .waiting: .cyan
        case .stalled: .red
        case .closed: .green
        case .dropped: .secondary
        }
    }
}

private struct CommitmentStatusView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showDetails = false
    let item: PromptCommitment
    let hasThread: Bool
    let linkedThreads: [PrivateChatThreads.Root]
    let readError: String?
    let onOpen: () -> Void
    let onOpenLinkedThread: (PrivateChatThreads.Root) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summary
                        Button {
                            showDetails.toggle()
                        } label: {
                            Label(showDetails ? "Hide details and evidence" : "Show details and evidence",
                                  systemImage: showDetails ? "chevron.down" : "chevron.right")
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("commitmentShowDetails")
                        if showDetails { details }
                    }
                    .padding(24)
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Button(hasThread ? "Open original thread" : "Open original conversation",
                           systemImage: "bubble.left") {
                        dismiss()
                        onOpen()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("commitmentResume")
                    Text("Discuss changes with Hermes in the original conversation.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(16)
            }
            .navigationTitle("Commitment status")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("commitmentDone")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 600, minHeight: 490, idealHeight: 560)
        #endif
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.status.label)
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                .accessibilityIdentifier("commitmentStatus")
            Text(item.desiredResult).font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("commitmentDesiredResult")
            if let readError {
                Label("Couldn't refresh. Showing the last available status.", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityHint(Text(readError))
            }
            if item.status != .closed && item.status != .dropped {
                field("Blocker", item.blocker, id: "commitmentBlocker")
                field("Next action", item.nextAction, id: "commitmentNextAction")
                field("Next actor", item.nextActor)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Completion evidence", item.completionEvidence, id: "commitmentCompletionEvidence")
            references("Associated pull requests", item.pullRequestLinks)
            references("Evidence links", item.evidenceLinks)
            field("Done when", item.completionCriteria)
            field("Scope / permissions", item.scope)
            dateField("Scheduled revisit", item.revisitAt)
            dateField("GitHub snapshot changed", item.githubObservedAt)
            dateField("Last updated", item.updatedAt)
            if !linkedThreads.isEmpty {
                Text("Other linked threads").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(linkedThreads) { root in
                    Button {
                        dismiss()
                        onOpenLinkedThread(root)
                    } label: {
                        Label(String(root.text.prefix(100)), systemImage: "bubble.left")
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func field(_ title: String, _ value: String?, id: String? = nil) -> some View {
        if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if let id {
                    Text(value).textSelection(.enabled).accessibilityIdentifier(id)
                } else {
                    Text(value).textSelection(.enabled)
                }
            }
        }
    }

    private func dateField(_ title: String, _ seconds: Double?) -> some View {
        field(title, seconds.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0).formatted() : nil })
    }

    @ViewBuilder
    private func references(_ title: String, _ urls: [URL]) -> some View {
        if !urls.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(urls, id: \.self) { url in
                Link(destination: url) {
                    Label((url.host() ?? "") + url.path, systemImage: "arrow.up.right")
                        .multilineTextAlignment(.leading)
                }
            }
        }
    }
}
