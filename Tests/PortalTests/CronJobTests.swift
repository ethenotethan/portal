import Foundation
import Testing
@testable import Portal

@Suite("Cron job identity")
internal struct CronJobTests {
    @Test("refreshed wire fields do not change job identity or hashing")
    internal func refreshedFieldsPreserveIdentity() {
        let listed = CronJob(
            id: "daily-report",
            name: "Daily report",
            schedule: "every 24h",
            nextRunAt: Date(timeIntervalSince1970: 100),
            lastRunAt: nil,
            lastStatus: nil,
            enabled: true,
            state: "scheduled",
            deliver: "local",
            promptPreview: "Build the report...",
            prompt: nil,
            lastError: nil
        )
        let refreshed = CronJob(
            id: listed.id,
            name: "Renamed report",
            schedule: "every 12h",
            nextRunAt: Date(timeIntervalSince1970: 200),
            lastRunAt: Date(timeIntervalSince1970: 150),
            lastStatus: "error",
            enabled: false,
            state: "paused",
            deliver: "telegram:alerts",
            promptPreview: "Build the report and publish it...",
            prompt: "Build the report and publish it to the team.",
            lastError: "Gateway unavailable"
        )
        var jobs: Set<CronJob> = [listed]

        #expect(listed == refreshed)
        #expect(jobs.contains(refreshed))
        jobs.insert(refreshed)
        #expect(jobs.count == 1)
    }

    @Test("different job IDs remain distinct in equality and sets")
    internal func differentIDsRemainDistinct() {
        func job(id: String) -> CronJob {
            CronJob(
                id: id,
                name: "Daily report",
                schedule: "every 24h",
                nextRunAt: nil,
                lastRunAt: nil,
                lastStatus: nil,
                enabled: true,
                state: "scheduled",
                deliver: "local",
                promptPreview: nil,
                prompt: nil,
                lastError: nil
            )
        }

        let first = job(id: "daily-report")
        let second = job(id: "weekly-report")

        #expect(first != second)
        #expect(Set([first, second]).count == 2)
    }

    @Test("prompt truncation reflects previews until a full prompt is fetched")
    internal func promptTruncationState() {
        func job(preview: String?, prompt: String? = nil) -> CronJob {
            CronJob(
                id: "daily-report",
                name: "Daily report",
                schedule: "every 24h",
                nextRunAt: nil,
                lastRunAt: nil,
                lastStatus: nil,
                enabled: true,
                state: "scheduled",
                deliver: "local",
                promptPreview: preview,
                prompt: prompt,
                lastError: nil
            )
        }

        #expect(!job(preview: nil).isPromptTruncated)
        #expect(!job(preview: "Build the report").isPromptTruncated)
        #expect(job(preview: "Build the report...").isPromptTruncated)
        #expect(job(preview: "Build the report…").isPromptTruncated)
        #expect(job(preview: "Build the report...", prompt: "Build the report...").isPromptTruncated)
        #expect(!job(preview: "Build the report...", prompt: "Build the report and publish it").isPromptTruncated)
    }

    @Test("full prompts match only exact or non-empty truncated previews")
    internal func previewMatching() {
        let full = "Build the report and publish it"

        #expect(CronJob.previewMatches(full: full, preview: nil))
        #expect(CronJob.previewMatches(full: full, preview: full))
        #expect(CronJob.previewMatches(full: full, preview: "Build the report..."))
        #expect(CronJob.previewMatches(full: full, preview: "Build the report…"))
        #expect(!CronJob.previewMatches(full: full, preview: "Build another report"))
        #expect(!CronJob.previewMatches(full: full, preview: "Publish the report..."))
        #expect(!CronJob.previewMatches(full: full, preview: "..."))
        #expect(!CronJob.previewMatches(full: full, preview: "…"))
    }
}
