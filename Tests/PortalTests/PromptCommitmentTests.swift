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

    @Test("Thread reply identity distinguishes reminders from progress")
    internal func threadReplyIdentity() {
        let reminder = CommitmentThreadReply(
            id: .reminder(commitmentID: "o1", due: 120),
            createdAt: 100,
            text: "Due soon"
        )
        let progress = CommitmentThreadReply(
            id: .progress(commitmentID: "o1", updateID: "update-7"),
            createdAt: 110,
            text: "Still working"
        )

        #expect(reminder.id.commitmentID == "o1")
        #expect(reminder.id.due == 120)
        #expect(reminder.id.updateID == nil)
        #expect(reminder.isReminder)
        #expect(progress.id.commitmentID == "o1")
        #expect(progress.id.due == nil)
        #expect(progress.id.updateID == "update-7")
        #expect(!progress.isReminder)
    }
}
