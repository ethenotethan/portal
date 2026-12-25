import SwiftUI

/// Drop-down for the session's model — replaces the static model badge in
/// the chat toolbars. Prefers the gateway's live inventory (model.options:
/// providers with curated model lists) and falls back to the static
/// `AgentModel.catalog` on gateways that predate the RPC. A model the
/// gateway reports that isn't in either list is shown checked at the top so
/// the truth is never hidden. Falls back to the plain badge when no session
/// is active yet.
///
/// Expensive models: the gateway can gate a switch behind confirmation;
/// the ViewModel publishes `pendingModelConfirmation` and this view asks.
struct ModelPickerMenu: View {
    @EnvironmentObject var chatViewModel: ChatViewModel

    private var currentModel: String { chatViewModel.currentModel }

    private var badgeLabel: String {
        currentModel.isEmpty ? "No model" : AgentModel.displayName(for: currentModel)
    }

    /// Wire IDs offered by the menu (live catalog or static fallback).
    private var offeredModelIDs: Set<String> {
        if let catalog = chatViewModel.modelCatalog {
            return Set(catalog.allModelIDs.map(AgentModel.normalize))
        }
        return Set(AgentModel.catalog.map { AgentModel.normalize($0.id) })
    }

    /// The reported model when it isn't in the offered list.
    private var offCatalogModel: String? {
        guard !currentModel.isEmpty,
              !offeredModelIDs.contains(AgentModel.normalize(currentModel))
        else { return nil }
        return currentModel
    }

    private var canSwitch: Bool {
        chatViewModel.isSessionReady && !chatViewModel.isStreaming
    }

    var body: some View {
        picker
            // Keyed on the session, and OUTSIDE the canSwitch branch: the
            // inventory fetch is also what fills the badge for a session whose
            // model is routed per-turn (session.info reports ""), so gating it
            // on the menu being interactive left "No model" on screen whenever
            // the picker first rendered mid-turn — and it never re-ran on a
            // session switch, which is why the second session stayed blank.
            .task(id: chatViewModel.currentSessionID) {
                await chatViewModel.refreshModelCatalog()
            }
    }

    @ViewBuilder
    private var picker: some View {
        if canSwitch {
            Menu {
                menuContent
            } label: {
                badge(withChevron: true)
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .fixedSize()
            #endif
            .help("Model: \(currentModel.isEmpty ? "harness default" : currentModel). Click to switch this session's model.")
            .confirmationDialog(
                chatViewModel.pendingModelConfirmation?.message ?? "",
                isPresented: Binding(
                    get: { chatViewModel.pendingModelConfirmation != nil },
                    set: { if !$0 { chatViewModel.clearPendingModelConfirmation() } }
                ),
                titleVisibility: .visible
            ) {
                if let confirmation = chatViewModel.pendingModelConfirmation {
                    Button("Switch to \(AgentModel.displayName(for: confirmation.model))") {
                        chatViewModel.clearPendingModelConfirmation()
                        Task {
                            await chatViewModel.switchModel(
                                confirmation.model, provider: confirmation.provider, confirmed: true
                            )
                        }
                    }
                    Button("Cancel", role: .cancel) {
                        chatViewModel.clearPendingModelConfirmation()
                    }
                }
            }
        } else {
            badge(withChevron: false)
                .help("Model switching is unavailable while a turn is streaming")
        }
    }

    @ViewBuilder
    private var menuContent: some View {
        if let offCatalog = offCatalogModel {
            Label(AgentModel.displayName(for: offCatalog), systemImage: "checkmark")
            Divider()
        }
        if let catalog = chatViewModel.modelCatalog, !catalog.selectableProviders.isEmpty {
            liveCatalogSections(catalog)
            Divider()
            Button("Refresh Models") {
                Task { await chatViewModel.refreshModelCatalog(force: true) }
            }
        } else {
            staticCatalogButtons
        }
    }

    /// One section per authenticated provider, in the gateway's canonical
    /// order, the current provider's section first. Each row carries its
    /// section's provider slug — a bare model ID resolves against the
    /// gateway's CURRENT provider, so picking from another provider's
    /// section silently failed or mis-routed without it.
    @ViewBuilder
    private func liveCatalogSections(_ catalog: ModelCatalog) -> some View {
        let providers = catalog.selectableProviders
            .sorted { $0.isCurrent && !$1.isCurrent }
        ForEach(providers) { provider in
            Section(provider.name) {
                ForEach(provider.models, id: \.self) { modelID in
                    modelButton(
                        id: modelID,
                        label: AgentModel.displayName(for: modelID),
                        provider: provider.isCurrent ? nil : provider.slug
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var staticCatalogButtons: some View {
        ForEach(AgentModel.catalog) { model in
            modelButton(id: model.id, label: model.label)
        }
    }

    @ViewBuilder
    private func modelButton(id: String, label: String, provider: String? = nil) -> some View {
        Button {
            Task { await chatViewModel.switchModel(id, provider: provider) }
        } label: {
            if AgentModel.normalize(id) == AgentModel.normalize(currentModel) {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
    }

    private func badge(withChevron: Bool) -> some View {
        HStack(spacing: 3) {
            Text(badgeLabel)
                .lineLimit(1)
            if withChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
}

/// Unlike the legacy picker, choosing a model here never changes the global default.
internal struct PrivateChatModelMenu: View {
    internal let title: String
    internal let selection: PrivateChatModelChoice?
    internal let catalog: ModelCatalog?
    internal var allowsDefault = false
    internal let select: (PrivateChatModelChoice?) -> Void

    internal var body: some View {
        Menu {
            if allowsDefault {
                Button { select(nil) } label: {
                    if selection == nil { Label("Default", systemImage: "checkmark") } else { Text("Default") }
                }
            }
            if let catalog, !catalog.selectableProviders.isEmpty {
                ForEach(catalog.selectableProviders) { provider in
                    Section(provider.name) {
                        ForEach(provider.models, id: \.self) { id in
                            option(PrivateChatModelChoice(id: id, provider: provider.slug))
                        }
                    }
                }
            } else {
                ForEach(AgentModel.catalog) { model in option(PrivateChatModelChoice(id: model.id)) }
            }
        } label: {
            Label("\(title): \(selection.map { AgentModel.displayName(for: $0.id) } ?? "Default")",
                  systemImage: "cpu")
                .font(.caption)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
    }

    private func option(_ choice: PrivateChatModelChoice) -> some View {
        Button { select(choice) } label: {
            let name = AgentModel.displayName(for: choice.id)
            if choice == selection { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
    }
}
