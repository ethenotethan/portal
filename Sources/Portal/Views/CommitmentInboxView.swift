import SwiftUI

internal struct CommitmentInboxView: View {
    internal let gateway: any CommitmentGateway
    @Binding internal var filter: PromptCommitment.Status?
    internal let hasThread: (String) -> Bool
    internal let onOpen: (PromptCommitment) -> Void
    @StateObject private var model = CommitmentInboxModel()
    @State private var selected: PromptCommitment?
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
        .sheet(item: $selected) { item in
            CommitmentEditor(model: model, item: item, onOpen: { onOpen(item) }, hasThread: hasThread(item.sourceSessionID))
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
        let thread = hasThread(item.sourceSessionID)
        return HStack(spacing: 4) {
            Button { onOpen(item) } label: {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: icon(item.status))
                        .font(.body.weight(.medium)).foregroundStyle(tint(item.status))
                        .frame(width: 40, height: 40)
                        .background(tint(item.status).opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.status.label.uppercased()).font(.caption2.bold()).tracking(0.8)
                            .foregroundStyle(tint(item.status))
                        Text(item.desiredResult).font(.headline).foregroundStyle(.primary)
                        Text("\(item.nextActor) · \(item.nextAction)")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Label(thread ? "Open thread" : "Open original conversation", systemImage: "bubble.left")
                            .font(.caption).foregroundStyle(Theme.accent)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("commitmentRow-\(item.id)")
            Button { selected = item } label: { Image(systemName: "ellipsis").padding(10) }
                .buttonStyle(.plain).accessibilityLabel("Edit commitment").padding(.trailing, 6)
        }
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

private struct CommitmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: CommitmentInboxModel
    @State var item: PromptCommitment
    let onOpen: () -> Void
    let hasThread: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Editable contract") {
                    TextField("Desired result", text: $item.desiredResult, axis: .vertical)
                    TextField("Done when", text: $item.completionCriteria, axis: .vertical)
                    TextField("Next action", text: $item.nextAction, axis: .vertical)
                    TextField("Next actor", text: $item.nextActor)
                    TextField("Scope / permissions", text: $item.scope, axis: .vertical)
                    TextField("Revisit rule", text: $item.revisitRule, axis: .vertical)
                    Picker("Status", selection: $item.status) {
                        ForEach(PromptCommitment.Status.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    TextField("Completion evidence", text: $item.completionEvidence, axis: .vertical)
                        .accessibilityIdentifier("commitmentEvidence")
                    Text("An assistant finishing a turn never closes this commitment. Closing requires evidence.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Follow up") {
                    Toggle("Schedule a revisit", isOn: Binding(
                        get: { item.revisitAt != nil },
                        set: { item.revisitAt = $0 ? Date().addingTimeInterval(86400).timeIntervalSince1970 : nil }
                    ))
                    if item.revisitAt != nil {
                        DatePicker("Revisit", selection: Binding(
                            get: { Date(timeIntervalSince1970: item.revisitAt ?? Date().timeIntervalSince1970) },
                            set: { item.revisitAt = $0.timeIntervalSince1970 }
                        ))
                    }
                    Button(hasThread ? "Open thread" : "Open original conversation", systemImage: "arrow.turn.up.left") {
                        dismiss()
                        onOpen()
                    }
                    .accessibilityIdentifier("commitmentResume")
                    Button("Snooze one day") {
                        item.status = .waiting
                        item.revisitAt = Date().addingTimeInterval(86400).timeIntervalSince1970
                        save()
                    }
                    Button("Drop commitment", role: .destructive) {
                        item.status = .dropped
                        save()
                    }
                }
                if let error = model.error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Commitment contract")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(model.busy || (item.status == .closed && !item.canClose))
                        .accessibilityIdentifier("commitmentSave")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 600)
        #endif
    }

    private func save() {
        let changes: [String: AnyCodable] = [
            "desired_result": AnyCodable(item.desiredResult), "next_action": AnyCodable(item.nextAction),
            "next_actor": AnyCodable(item.nextActor), "scope": AnyCodable(item.scope),
            "revisit_rule": AnyCodable(item.revisitRule), "status": AnyCodable(item.status.rawValue),
            "completion_evidence": AnyCodable(item.completionEvidence),
            "completion_criteria": AnyCodable(item.completionCriteria),
            "revisit_at": item.revisitAt.map { AnyCodable($0) } ?? .null
        ]
        Task { if await model.update(item, changes: changes) { dismiss() } }
    }
}
