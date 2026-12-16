import Combine
import Foundation

@MainActor
internal final class CommitmentInboxModel: ObservableObject {
    @Published internal private(set) var items: [PromptCommitment] = []
    @Published internal private(set) var unsupported = false
    @Published internal private(set) var error: String?
    private var gateway: (any CommitmentGateway)?
    private var readGeneration = UUID()

    internal func connect(_ gateway: (any CommitmentGateway)?) async {
        readGeneration = UUID()
        self.gateway = gateway
        items = []
        error = nil
        unsupported = false
        await refresh()
    }

    internal func refresh() async {
        guard let gateway else { return }
        let generation = UUID()
        readGeneration = generation
        do {
            let result = try await gateway.commitmentList()
            guard !Task.isCancelled, generation == readGeneration else { return }
            unsupported = result == nil
            items = result ?? []
            error = nil
        } catch {
            guard !Task.isCancelled, generation == readGeneration else { return }
            self.error = error.localizedDescription
        }
    }

    internal func currentDetail(for target: PromptCommitment) -> PromptCommitment? {
        let matches = items.filter { $0.id == target.id && $0.sourceSessionID == target.sourceSessionID }
        return matches.count == 1 ? matches.first : nil
    }
}
