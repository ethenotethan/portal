import Foundation
import SwiftUI
import Testing
@testable import Portal

internal struct PrivateThreadRichReplyTests {
    @MainActor
    @Test internal func resumedThreadCanDownloadItsRemoteVideoOnDemand() async throws {
        let url = try #require(URL(string: "https://gateway.example/v1/files/thread/clip.mp4"))
        let backend = VoiceBackendSpy()
        backend.resumedMessages = [
            ["role": AnyCodable("user"), "text": AnyCodable("Show me the clip")],
            ["role": AnyCodable("assistant"), "text": AnyCodable("Proof\nMEDIA:\(url.absoluteString)")]
        ]
        let chat = ChatViewModel()
        chat.setGatewayClient(backend)

        #expect(await chat.selectPrivateThread(key: "thread", freshRuntime: nil))
        let message = try #require(chat.messages.last { $0.role == .assistant })
        let attachment = try #require(message.attachments.first)
        #expect(attachment.downloadState == .notStarted)

        await chat.downloadRemoteAttachment(attachmentID: attachment.id)

        #expect(backend.downloadedURLs == [url])
        let downloaded = try #require(chat.messages.last { $0.id == message.id }?.attachments.first)
        guard case .ready(let data) = downloaded.downloadState else {
            Issue.record("Expected the resumed thread video to become ready")
            return
        }
        #expect(data == backend.downloadedData)
        let cachedURL = try #require(downloaded.previewFileURL)
        #expect(try Data(contentsOf: cachedURL) == backend.downloadedData)

        await chat.downloadRemoteAttachment(attachmentID: attachment.id)
        #expect(backend.downloadedURLs == [url])
        downloaded.clearDiskCache()
    }

    @Test internal func standaloneReferencesReuseTheArtifactAndGitHubContracts() throws {
        let artifact = try #require(PrivateThreadRichReference(paragraph: "[Open the plan](artifact:release-plan)"))
        #expect(artifact == .artifact(title: "Open the plan", id: "release-plan"))
        let github = try #require(PrivateThreadRichReference(paragraph: "[Review the PR](https://github.com/example/portal/pull/42)"))
        guard case .github(let link) = github else { Issue.record("Expected a GitHub card"); return }
        #expect(link.kind == .pullRequest)
        #expect(link.detail == "#42")
    }

    @Test internal func externalImagesAreExplicitAndUnsafeReferencesDoNotBecomeCards() throws {
        let url = try #require(URL(string: "https://example.com/diagram.png?size=2"))
        #expect(PrivateThreadRichReference(paragraph: "![System diagram](<\(url.absoluteString)>)") ==
                .image(alt: "System diagram", url: url))
        for paragraph in [
            "![Local](file:///tmp/image.png)", "![Cleartext](http://example.com/image.png)",
            "![Credentials](https://user@example.com/image.png)", "[Broken](artifact:../secret)",
            "See [the plan](artifact:release-plan) tomorrow.",
            "[Impostor](https://github.com.example.com/example/portal/pull/42)"
        ] {
            #expect(PrivateThreadRichReference(paragraph: paragraph) == nil)
        }
    }

    @MainActor
    @Test internal func mixedReplySurvivesHistoryResumeAndRendersWithoutExternalRequests() throws {
        let text = """
        ## Release notes

        ![System diagram](https://example.com/diagram.png)

        [Open the plan](artifact:release-plan)

        https://github.com/example/portal/pull/42
        """
        let history = ChatViewModel.parseHistoryMessages([
            ["role": AnyCodable("user"), "text": AnyCodable("Root")],
            ["role": AnyCodable("assistant"), "text": AnyCodable(text)]
        ])
        let reply = try #require(PrivateChatThreads.replies(in: history).first)
        #expect(reply.content == text)
        let blocks = MarkdownParser.parse(reply.content)
        let references = blocks.compactMap { block -> PrivateThreadRichReference? in
            guard case .paragraph(let paragraph) = block else { return nil }
            return PrivateThreadRichReference(paragraph: paragraph)
        }
        #expect(references.count == 3)
        #expect(ImageRenderer(content: PrivateThreadRichReply(message: reply).frame(width: 360)).cgImage != nil)
    }

    @Test internal func attachmentsOnlyRepliesAreVisibleWithoutLeakingMediaMarkers() throws {
        let url = try #require(URL(string: "https://example.com/v1/files/thread/snapshot.png"))
        var message = ChatMessage(role: .assistant, content: "MEDIA:\(url.absoluteString)")
        message.attachments = [FileAttachment(remoteURL: url)]
        let reply = PrivateThreadRichReply.Presentation(message: message)
        #expect(reply.isVisible)
        #expect(reply.markdown.isEmpty)
        #expect(reply.attachments.map(\.fileName) == ["snapshot.png"])
        #expect(!PrivateThreadRichReply.Presentation(message: ChatMessage(role: .assistant, content: "  ")).isVisible)
        message.isStreaming = true
        let streaming = PrivateThreadRichReply.Presentation(message: message)
        #expect(!streaming.isVisible)
        #expect(streaming.attachments.isEmpty)
    }
}
