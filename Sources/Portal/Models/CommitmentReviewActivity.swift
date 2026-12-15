import Foundation

/// Durable evidence of scheduled dispatch, separate from the live session graph.
internal struct CommitmentReviewActivity: Decodable, Identifiable, Equatable, Sendable {
    internal enum State: String, Decodable, Sendable {
        case dispatched
        case progressPublished = "progress_published"
        case finishedWithoutProgress = "finished_without_progress"
        case authorizationLost = "authorization_lost"
        case failed

        internal var label: String {
            switch self {
            case .dispatched: "Dispatched · Outcome unknown"
            case .progressPublished: "Progress published"
            case .finishedWithoutProgress: "Finished without progress"
            case .authorizationLost: "Authorization lost"
            case .failed: "Review failed"
            }
        }
    }

    internal let id: String
    internal let commitmentID: String
    internal let sourceSessionID: String
    internal let due: Double
    internal let startedAt: Double
    internal let finishedAt: Double?
    internal let state: State
    internal private(set) var progressUpdateID: String?

    private enum CodingKeys: String, CodingKey {
        case id, due, state
        case commitmentID = "commitment_id"
        case sourceSessionID = "source_session_id"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case progressUpdateID = "progress_update_id"
    }

    internal static func project(_ fields: [String: AnyCodable], source: String) -> [Self] {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let progress = Set((fields["progress_updates"]?.arrayValue ?? []).compactMap { value -> CommitmentThreadReply.ID? in
            guard let row = value.dictionaryValue, row["source_session_id"]?.stringValue == source,
                  let commitment = row["commitment_id"]?.stringValue,
                  let update = row["update_id"]?.stringValue else { return nil }
            return .progress(commitmentID: commitment, updateID: update)
        })
        var seen = Set<String>()
        return (fields["idle_attempts"]?.arrayValue ?? []).prefix(100).compactMap { value in
            var row: Self
            do {
                row = try decoder.decode(Self.self, from: encoder.encode(value))
            } catch {
                // An unknown or malformed row must not hide the rest of the scoped snapshot.
                return nil
            }
            guard row.sourceSessionID == source, !row.id.isEmpty, !row.commitmentID.isEmpty,
                  row.due.isFinite, row.startedAt.isFinite, row.finishedAt?.isFinite != false,
                  (row.state == .dispatched) == (row.finishedAt == nil),
                  seen.insert(row.id).inserted else { return nil }
            if row.progressUpdateID != row.id || !progress.contains(.progress(commitmentID: row.commitmentID, updateID: row.id)) {
                row.progressUpdateID = nil
            }
            return row
        }
    }
}
