import Foundation
import Testing
@testable import Portal

@Suite("Attached run lifecycle")
internal struct AttachedRunTests {
    private func spawn(_ id: String) -> GatewayEvent {
        .subagentSpawnRequested(payload: SubagentPayload(
            goal: "Worker \(id)",
            taskCount: 1,
            taskIndex: 0,
            subagentID: id,
            parentID: "parent",
            depth: 1,
            model: "test-model",
            childSessionID: "child-\(id)"
        ))
    }

    private func tool(_ id: String, preview: String) -> GatewayEvent {
        .subagentTool(payload: SubagentToolPayload(
            goal: "",
            taskCount: 1,
            taskIndex: 0,
            subagentID: id,
            toolName: "read_file",
            toolPreview: preview,
            text: nil
        ))
    }

    @Test("a turn retains at most 64 workers without evicting existing identities")
    internal func workerHistoryIsBounded() {
        var runs: [AttachedRun] = []

        for index in 0..<64 {
            #expect(AttachedRun.apply(spawn("worker-\(index)"), to: &runs))
        }
        #expect(runs.count == 64)
        #expect(!AttachedRun.apply(spawn("worker-overflow"), to: &runs))
        #expect(runs.map(\.id) == (0..<64).map { "worker-\($0)" })
    }

    @Test("a live worker retains only its newest 12 tool observations")
    internal func toolActivityIsBounded() throws {
        var runs: [AttachedRun] = []
        #expect(AttachedRun.apply(spawn("worker"), to: &runs))

        for index in 0..<14 {
            #expect(AttachedRun.apply(tool("worker", preview: "step-\(index)"), to: &runs))
        }

        let run = try #require(runs.first)
        #expect(run.activity.count == 12)
        #expect(run.activity.map(\.preview) == (2..<14).map { "step-\($0)" })
        #expect(run.activity.allSatisfy { $0.observedAt != nil && $0.observationID != nil })
    }
}
