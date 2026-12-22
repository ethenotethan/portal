import Testing
import Foundation
@testable import Portal

@Suite("Activity Item")
internal struct ActivityItemTests {
    @Test("parses gateway activity item with artifact and action")
    internal func parseActivityItem() {
        let payload: [String: AnyCodable] = [
            "id": AnyCodable("act_123"),
            "created_at": AnyCodable(1_700_000_000.0),
            "updated_at": AnyCodable(1_700_000_010.0),
            "kind": AnyCodable("report.generated"),
            "severity": AnyCodable("warning"),
            "source": AnyCodable("cron"),
            "title": AnyCodable("Report ready"),
            "summary": AnyCodable("Open the HTML report"),
            "session_id": AnyCodable("sid123"),
            "read": AnyCodable(false),
            "dismissed": AnyCodable(false),
            "actions": .array([
                .dictionary([
                    "type": AnyCodable("open_session"),
                    "label": AnyCodable("Open session"),
                    "session_id": AnyCodable("sid123"),
                ])
            ]),
            "artifacts": .array([
                .dictionary([
                    "id": AnyCodable("art_123"),
                    "name": AnyCodable("report.html"),
                    "mime_type": AnyCodable("text/html"),
                    "size": AnyCodable(42),
                    "preview": AnyCodable("HTML report"),
                ])
            ]),
            "external_refs": .array([
                .dictionary([
                    "type": AnyCodable("telegram_message"),
                    "url": AnyCodable("https://t.me/c/example"),
                    "label": AnyCodable("Open Telegram"),
                ])
            ]),
        ]

        let item = ActivityItem.from(payload)
        #expect(item?.id == "act_123")
        #expect(item?.severity == .warning)
        #expect(item?.artifacts.first?.typeLabel == "HTML")
        #expect(item?.actions.first?.type == "open_session")
        #expect(item?.actions.first?.id == "open_session-Open session-sid123")
        #expect(item?.externalRefs.first?.label == "Open Telegram")
        #expect(item?.externalRefs.first?.id == "https://t.me/c/example")
    }

    @Test("parses activity.created gateway event")
    internal func parseActivityCreatedGatewayEvent() {
        let activity: [String: AnyCodable] = [
            "id": AnyCodable("act_evt"),
            "created_at": AnyCodable(1_700_000_000.0),
            "kind": AnyCodable("approval.request"),
            "severity": AnyCodable("warning"),
            "source": AnyCodable("approval"),
            "title": AnyCodable("Approval required"),
            "summary": AnyCodable("Run command"),
            "read": AnyCodable(false),
            "dismissed": AnyCodable(false),
        ]

        let event = GatewayEvent.from(type: "activity.created", payload: .dictionary(["activity": .dictionary(activity)]))
        if case .activityCreated(let item) = event {
            #expect(item.id == "act_evt")
            #expect(item.title == "Approval required")
        } else {
            Issue.record("Expected activityCreated event")
        }
    }

    @Test("parses dismissed and read flag aliases from gateway payloads")
    internal func parsesReadDismissedAliases() {
        let payload: [String: AnyCodable] = [
            "id": AnyCodable("act_aliases"),
            "is_read": AnyCodable(true),
            "is_dismissed": AnyCodable(true),
        ]

        let item = ActivityItem.from(payload)
        #expect(item?.isRead == true)
        #expect(item?.isDismissed == true)
    }

    @Test("minimal activity payload uses safe defaults and drops malformed children")
    internal func minimalPayloadDefaultsAndFiltering() throws {
        let item = try #require(ActivityItem.from([
            "id": AnyCodable("act_minimal"),
            "severity": AnyCodable("future-severity"),
            "session_id": AnyCodable(""),
            "actions": .array([.dictionary(["label": AnyCodable("Missing type")])]),
            "artifacts": .array([.dictionary(["id": AnyCodable("")])]),
            "external_refs": .array([.dictionary(["label": AnyCodable("Missing URL")])]),
        ]))

        #expect(item.kind == "activity")
        #expect(item.severity == .info)
        #expect(item.source == "gateway")
        #expect(item.title == "Activity")
        #expect(item.summary.isEmpty)
        #expect(item.sessionID == nil)
        #expect(!item.isRead)
        #expect(!item.isDismissed)
        #expect(item.actions.isEmpty)
        #expect(item.artifacts.isEmpty)
        #expect(item.externalRefs.isEmpty)
        #expect(ActivityItem.from([:]) == nil)
        #expect(ActivityItem.from(["id": AnyCodable("")]) == nil)
    }

    @Test("activity child links use safe labels and stable fallback identities")
    internal func childLinkDefaultsAndIdentities() throws {
        let artifactAction = try #require(ActivityAction.from([
            "type": AnyCodable("open_artifact"),
            "artifact_id": AnyCodable("artifact-1"),
        ]))
        let urlAction = try #require(ActivityAction.from([
            "type": AnyCodable("open_url"),
            "url": AnyCodable("https://example.com/report"),
        ]))
        let externalRef = try #require(ActivityExternalRef.from([
            "url": AnyCodable("https://example.com/source"),
        ]))

        #expect(artifactAction.label == "open_artifact")
        #expect(artifactAction.id == "open_artifact-open_artifact-artifact-1")
        #expect(urlAction.id == "open_url-open_url-https://example.com/report")
        #expect(externalRef.type == "link")
        #expect(externalRef.label == "https://example.com/source")
        #expect(externalRef.id == "https://example.com/source")
    }

    @Test("activity presentation exposes readable status and severity cues")
    internal func presentationCues() {
        var item = ActivityItem(
            id: "act_presentation",
            createdAt: Date(timeIntervalSinceNow: -3_600),
            updatedAt: nil,
            kind: "activity",
            severity: .info,
            source: "gateway",
            title: "Activity",
            summary: "",
            sessionID: nil,
            isRead: false,
            isDismissed: false,
            actions: [],
            artifacts: [],
            externalRefs: []
        )

        #expect(!item.relativeTimestamp.isEmpty)
        #expect(item.unreadBadgeAccessibilityLabel == "Unread")
        item.isRead = true
        #expect(item.unreadBadgeAccessibilityLabel == "Read")

        #expect(ActivitySeverity.info.icon == "bell.fill")
        #expect(ActivitySeverity.warning.icon == "exclamationmark.triangle.fill")
        #expect(ActivitySeverity.error.icon == "xmark.octagon.fill")
    }

    @Test("artifact type labels recognize MIME types and filename fallbacks")
    internal func artifactTypeLabels() {
        let cases: [(name: String, mimeType: String, expected: String)] = [
            ("notes", "text/markdown", "MD"),
            ("report.PDF", "application/octet-stream", "PDF"),
            ("photo", "image/png", "IMG"),
            ("server.LOG", "application/octet-stream", "LOG"),
            ("readme", "text/plain", "TXT"),
            ("archive.zip", "application/octet-stream", "ZIP"),
            ("README", "application/octet-stream", "README"),
        ]

        for testCase in cases {
            let artifact = ActivityArtifact(
                id: testCase.name,
                name: testCase.name,
                mimeType: testCase.mimeType,
                size: 0,
                preview: nil
            )
            #expect(artifact.typeLabel == testCase.expected)
        }
    }

    @Test("artifact content payloads parse fields and apply gateway defaults")
    internal func parseArtifactContent() {
        let content = ActivityArtifactContent.from([
            "id": AnyCodable("art_123"),
            "name": AnyCodable("report.html"),
            "mime_type": AnyCodable("text/html"),
            "encoding": AnyCodable("base64"),
            "content": AnyCodable("<h1>Report</h1>"),
            "content_base64": AnyCodable("PGgxPlJlcG9ydDwvaDE+"),
        ])
        let defaults = ActivityArtifactContent.from(["id": AnyCodable("art_default")])

        #expect(content?.id == "art_123")
        #expect(content?.name == "report.html")
        #expect(content?.mimeType == "text/html")
        #expect(content?.encoding == "base64")
        #expect(content?.content == "<h1>Report</h1>")
        #expect(content?.contentBase64 == "PGgxPlJlcG9ydDwvaDE+")
        #expect(defaults?.name == "artifact")
        #expect(defaults?.mimeType == "application/octet-stream")
        #expect(defaults?.encoding == "utf-8")
        #expect(ActivityArtifactContent.from([:]) == nil)
    }

    @Test("activity events parse direct payloads as well as nested activity payloads")
    internal func parseDirectActivityPayloadGatewayEvent() {
        let direct = GatewayEvent.from(type: "activity.created", payload: .dictionary([
            "id": AnyCodable("act_direct"),
            "title": AnyCodable("Direct activity"),
        ]))
        let nested = GatewayEvent.from(type: "activity.updated", payload: .dictionary([
            "activity": .dictionary([
                "id": AnyCodable("act_nested"),
                "title": AnyCodable("Nested activity"),
            ])
        ]))

        if case .activityCreated(let directItem) = direct {
            #expect(directItem.id == "act_direct")
        } else {
            Issue.record("Expected direct activity.created event")
        }

        if case .activityUpdated(let nestedItem) = nested {
            #expect(nestedItem.id == "act_nested")
        } else {
            Issue.record("Expected nested activity.updated event")
        }
    }
}
