import Foundation

internal struct CommitmentAssociation: Sendable {
    internal let sourceID: String
    internal let project: String
    internal let outcome: String
    internal let pullRequests: [String]

    internal static func validKey(_ key: String) -> Bool {
        key.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,79}/) != nil
    }

    internal static func canonicalPullRequest(_ raw: String) -> String? {
        guard let match = raw.wholeMatch(of: /https:\/\/github\.com\/([a-zA-Z0-9-]{1,39})\/([a-zA-Z0-9_.-]{1,100})\/pull\/([1-9][0-9]{0,9})\/?/),
              match.2 != ".", match.2 != ".." else { return nil }
        return "https://github.com/\(match.1.lowercased())/\(match.2.lowercased())/pull/\(match.3)"
    }
}

internal struct CommitmentThreadSnapshot: Equatable, Sendable {
    internal var commitments: [UUID: [PromptCommitment]] = [:]
    internal var replies: [UUID: [CommitmentThreadReply]] = [:]
}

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
    internal let sourceSessionIDs: [String]?
    internal let projectKey: String?
    internal let outcomeKey: String?
    internal let pullRequests: [String]?
    internal let githubObservedAt: Double?
    internal let blocker: String?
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

    internal var pullRequestLinks: [URL] {
        var seen = Set<URL>()
        return (pullRequests ?? []).compactMap { raw in
            guard let url = URL(string: raw), url.scheme == "https", url.host() == "github.com",
                  url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
                  url.path.wholeMatch(of: /\/[a-zA-Z0-9-]+\/[a-zA-Z0-9_.-]+\/pull\/[1-9][0-9]*/) != nil,
                  seen.insert(url).inserted else { return nil }
            return url
        }
    }

    /// References are opt-in clickouts, never prefetched. Reject non-web schemes and userinfo.
    internal var evidenceLinks: [URL] {
        let detector: NSDataDetector
        do {
            detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        } catch {
            return []
        }
        let range = NSRange(completionEvidence.startIndex..., in: completionEvidence)
        var seen = Set<URL>()
        return detector.matches(in: completionEvidence, range: range).compactMap { match in
            guard let url = match.url, url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil, seen.insert(url).inserted else { return nil }
            return url
        }
    }

    internal enum CodingKeys: String, CodingKey {
        case scope, status, revision, blocker
        case id = "commitment_id"
        case sourceSessionID = "source_session_id"
        case sourceSessionIDs = "source_session_ids"
        case projectKey = "project_key"
        case outcomeKey = "outcome_key"
        case pullRequests = "pull_requests"
        case githubObservedAt = "github_observed_at"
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
