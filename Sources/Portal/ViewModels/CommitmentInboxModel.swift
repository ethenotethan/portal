import Combine
import Foundation

@MainActor
internal final class CommitmentInboxModel: ObservableObject {
    @Published internal private(set) var items: [PromptCommitment] = []
    @Published internal private(set) var unsupported = false
    @Published internal private(set) var busy = false
    @Published internal var error: String?
    private var gateway: (any CommitmentGateway)?

    internal func connect(_ gateway: (any CommitmentGateway)?) async {
        self.gateway = gateway
        await refresh()
    }

    internal func refresh() async {
        guard let gateway else { return }
        do {
            let result = try await gateway.commitmentList()
            unsupported = result == nil
            items = result ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    internal func update(_ item: PromptCommitment, changes: [String: AnyCodable]) async -> Bool {
        guard let gateway, !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            _ = try await gateway.commitmentUpdate(item, changes: changes)
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            await refreshPreservingError()
            return false
        }
    }

    private func refreshPreservingError() async {
        let saved = error
        await refresh()
        error = saved
    }
}
