import SwiftUI

/// Commitments sit beside transient activity, not inside a run's completion log.
internal struct CommitmentAttentionView: View {
    @EnvironmentObject private var wrapper: GatewayClientWrapper
    @ObservedObject internal var viewModel: ActivityInboxViewModel
    internal var onOpenSession: ((String) -> Void)?
    @State private var showActivity = false

    internal var body: some View {
        VStack(spacing: 0) {
            Picker("Inbox", selection: $showActivity) {
                Text("Commitments").tag(false)
                Text("Activity").tag(true)
            }
            .pickerStyle(.segmented)
            .padding()
            if showActivity {
                ActivityInboxView(viewModel: viewModel, onOpenSession: onOpenSession)
            } else {
                CommitmentInboxView(gateway: wrapper.client, onOpenSession: onOpenSession)
            }
        }
    }
}

internal struct CommitmentInboxView: View {
    internal let gateway: any CommitmentGateway
    @StateObject private var model = CommitmentInboxModel()
    @State private var filter = PromptCommitment.Status.needsYou
    @State private var selected: PromptCommitment?
    internal var onOpenSession: ((String) -> Void)?

    internal var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("The result, not the last reply.")
                    .font(.subheadline).foregroundStyle(.secondary)
                #if os(macOS)
                HStack(spacing: 8) {
                    ForEach(PromptCommitment.Status.allCases, id: \.self) { status in
                        Button { filter = status } label: {
                            Text(status.label).font(.callout)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(filter == status ? Color.accentColor.opacity(0.25) : Color.clear,
                                            in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                .accessibilityIdentifier("commitmentStatusFilter")
                #else
                Picker("Attention", selection: $filter) {
                    ForEach(PromptCommitment.Status.allCases, id: \.self) { status in
                        Text(status.label).tag(status)
                    }
                }
                .accessibilityIdentifier("commitmentStatusFilter")
                #endif
                if model.unsupported {
                    ContentUnavailableView("Commitments unavailable", systemImage: "tray",
                                           description: Text("This gateway does not yet support durable commitments. Chat still works."))
                } else {
                    commitmentList
                }
                if let error = model.error {
                    Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                }
            }
            .padding()
            .navigationTitle("Commitments")
            .toolbar {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
            }
            .task(id: ObjectIdentifier(gateway)) {
                await model.connect(gateway)
                // Poll only while this surface is visible; due reminders are durable.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    await model.refresh()
                }
            }
            .sheet(item: $selected) { item in
                CommitmentEditor(model: model, item: item, onOpenSession: onOpenSession)
            }
        }
    }

    private var commitmentList: some View {
        List {
            let rows = model.items.filter { $0.status == filter }
            if rows.isEmpty {
                Text("Nothing \(filter.label.lowercased())").foregroundStyle(.secondary)
            }
            ForEach(rows) { item in
                Button {
                    selected = item
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.desiredResult).font(.headline).foregroundStyle(.primary)
                        Text("\(item.nextActor) · \(item.nextAction)").font(.subheadline).foregroundStyle(.secondary)
                        if let due = item.revisitAt {
                            Text(Date(timeIntervalSince1970: due), style: .relative).font(.caption)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .accessibilityIdentifier("commitmentRow-\(item.id)")
            }
        }
        .listStyle(.plain)
    }
}

private struct CommitmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: CommitmentInboxModel
    @State var item: PromptCommitment
    var onOpenSession: ((String) -> Void)?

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
                    Button("Resume source conversation", systemImage: "arrow.turn.up.left") {
                        dismiss()
                        onOpenSession?(item.sourceSessionID)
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
                    Text("Source: \(item.sourceSessionID)").font(.caption).textSelection(.enabled)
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
