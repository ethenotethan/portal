import Foundation
import Testing
@testable import Portal

@Suite("Durable commitments")
internal struct PromptCommitmentTests {
    @Test("Wire commitment preserves source and evidence gating")
    internal func decodeCommitment() throws {
        let data = Data("""
        {"commitment_id":"o1","source_session_id":"durable-a","desired_result":"Build timer",
        "completion_evidence":"","completion_criteria":"Timer runs","next_action":"Run tests","next_actor":"assistant",
        "revisit_rule":"tomorrow","scope":"request only","status":"working",
        "revisit_at":100,"revision":1,"created_at":1,"updated_at":1}
        """.utf8)
        let item = try JSONDecoder().decode(PromptCommitment.self, from: data)
        #expect(item.sourceSessionID == "durable-a")
        #expect(!item.canClose)
        #expect(item.status.label == "Working")
        var edited = item
        edited.completionEvidence = """
            Review https://example.com/project/pull/93 and https://example.com/project/pull/97.
            Duplicate https://example.com/project/pull/93; not http://example.com/unsafe.
            """
        #expect(edited.evidenceLinks.map(\.absoluteString) == [
            "https://example.com/project/pull/93", "https://example.com/project/pull/97"
        ])
    }
}
