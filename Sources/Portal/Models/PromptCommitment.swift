import Foundation

/// Display-only projection of a durable occurrence, not a model turn.
internal struct CommitmentThreadReply: Identifiable, Codable, Equatable, Sendable {
    internal enum ID: Hashable, Codable, Sendable {
        case reminder(commitmentID: String, due: Double)
        case progress(commitmentID: String, updateID: String)

        internal var commitmentID: String {
            switch self {
            case let .reminder(id, _), let .progress(id, _): id
            }
        }

        internal var due: Double? {
            if case let .reminder(_, due) = self { return due }
            return nil
        }

        internal var updateID: String? {
            if case let .progress(_, updateID) = self { return updateID }
            return nil
        }
    }

    internal let id: ID
    internal let createdAt: Double
    internal let text: String

    internal var isReminder: Bool { id.due != nil }
}

/// A durable result contract, independent of an assistant turn's lifetime.
internal struct PromptCommitment: Codable, Identifiable, Equatable, Sendable {
    internal enum Status: String, Codable, CaseIterable, Sendable {
        case needsYou = "needs_you"
        case working, waiting, stalled, closed, dropped

        internal var label: String {
            switch self {
            case .needsYou: "Needs you"
            case .working: "Working"
            case .waiting: "Waiting"
            case .stalled: "Stalled"
            case .closed: "Closed"
            case .dropped: "Dropped"
            }
        }
    }

    internal let id: String
    internal let sourceSessionID: String
    internal var desiredResult: String
    internal var completionEvidence: String
    internal var completionCriteria: String
    internal var nextAction: String
    internal var nextActor: String
    internal var revisitRule: String
    internal var scope: String
    internal var status: Status
    internal var revisitAt: Double?
    internal let revision: Int
    internal let createdAt: Double
    internal let updatedAt: Double

    internal var canClose: Bool { !completionEvidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    internal enum CodingKeys: String, CodingKey {
        case scope, status, revision
        case id = "commitment_id"
        case sourceSessionID = "source_session_id"
        case desiredResult = "desired_result"
        case completionEvidence = "completion_evidence"
        case completionCriteria = "completion_criteria"
        case nextAction = "next_action"
        case nextActor = "next_actor"
        case revisitRule = "revisit_rule"
        case revisitAt = "revisit_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}
