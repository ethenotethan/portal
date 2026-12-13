import Combine
import Foundation
import Testing
@testable import Portal

/// A backend that records what was submitted and how. Shared with the local
/// discussion tests, which need to see that a handoff is a tool-enabled turn.
@MainActor
internal final class VoiceBackendSpy: PrivateThreadBusyBackend {
    internal private(set) var busyReplies: [(String, String, PrivateThreadBusyAction)] = []

    internal func submitBusyReply(sessionID: String, text: String,
                                  action: PrivateThreadBusyAction) async throws -> PrivateThreadBusyReceipt {
        busyReplies.append((sessionID, text, action))
        return action == .steer ? .steerAccepted : .queued
    }

    private enum StubError: Error {
        case expected
    }

    internal let eventStream = PassthroughSubject<(GatewayEvent, String?), Never>()
    internal let connectionStatePublisher = Just(GatewayClient.ConnectionState.connected).eraseToAnyPublisher()
    internal var connectionState: GatewayClient.ConnectionState = .connected
    internal let reconnected = PassthroughSubject<Void, Never>()
    internal var reconnectedPublisher: AnyPublisher<Void, Never> { reconnected.eraseToAnyPublisher() }
    internal let apiKey = ""
    internal var activeSessionID: String? = "voice-session"

    internal private(set) var voiceActions: [String] = []
    internal private(set) var recordActions: [String] = []
    internal private(set) var submittedPrompts: [(sessionID: String, text: String)] = []
    internal private(set) var submittedChatModes: [Bool] = []
    internal private(set) var downloadedURLs: [URL] = []
    internal var resumedMessages: [[String: AnyCodable]] = []
    internal var downloadedData = Data("downloaded attachment".utf8)
    internal var failVoiceToggle = false
    internal var failVoiceRecord = false

    internal func createSession(cols: Int) async throws -> String { "voice-session" }
    internal func resumeSession(key: String) async throws -> (sessionID: String, messages: [[String: AnyCodable]]) {
        (key, resumedMessages)
    }
    internal func sessionHistory(sessionID: String) async throws -> [[String: AnyCodable]] { [] }
    internal func interrupt(sessionID: String) async throws {}

    internal func submitPrompt(sessionID: String, text: String) async throws {
        try await submitPrompt(sessionID: sessionID, text: text, chatMode: false)
    }
    internal func submitPrompt(sessionID: String, text: String, chatMode: Bool) async throws {
        submittedPrompts.append((sessionID, text))
        submittedChatModes.append(chatMode)
    }
    internal func respondApproval(sessionID: String, choice: String, all: Bool) async throws {}
    internal func respondClarify(requestID: String, answer: String) async throws {}

    internal func setConfig(key: String, value: String, sessionID: String?) async throws {}
    internal func setEphemeralPrompt(sessionID: String, prompt: String) async throws {}
    internal func setSessionSkills(sessionID: String, skillNames: [String]) async throws {}

    internal func uploadFile(data: Data, filename: String, mimeType: String, sessionID: String?) async throws -> String {
        filename
    }
    internal func downloadFile(from url: URL, token: String?) async throws -> Data {
        downloadedURLs.append(url)
        return downloadedData
    }
    internal func attachImage(path: String, sessionID: String?) async throws {}

    internal func voiceToggle(action: String) async throws -> [String: AnyCodable]? {
        voiceActions.append(action)
        if failVoiceToggle { throw StubError.expected }
        return [:]
    }

    internal func voiceRecord(action: String) async throws {
        recordActions.append(action)
        if failVoiceRecord { throw StubError.expected }
    }

    internal func recordDroppedEvent(_ event: GatewayEvent, sessionID: String?, reason: String) {}
}

/// Minimal on-device voice stand-in so a conversation can be activated without
/// a microphone or model — just enough for the chat-mode routing tests.
@MainActor
private final class ConvLocalVoiceFake: LocalVoiceControlling {
    var isEnabledAndAvailable = true
    var conversationMode = true
    var isRunning = false
    var onFinalTranscript: ((String) -> Void)?
    var onPartialTranscript: ((String) -> Void)?
    var onAudioLevel: ((Float) -> Void)?

    func start() async { isRunning = true }
    func stop() async { isRunning = false }
    func cancel() async { isRunning = false }
}

@Suite("Chat voice recording")
@MainActor
internal struct ChatVoiceRecordingTests {

    @Test("a conversation turn asks the gateway for the tool-less chat path")
    internal func conversationTurnRequestsChatMode() async {
        let backend = VoiceBackendSpy()
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        _ = viewModel.beginSwitchToSession(key: "voice-session")
        let voice = ConvLocalVoiceFake()
        viewModel.localVoiceService = voice

        await viewModel.startVoiceConversation()
        #expect(viewModel.isConversationActive)

        await viewModel.submitLocalVoiceTranscript("what did you mean by that")
        #expect(backend.submittedChatModes.last == true)
    }

    @Test("a one-shot dictation turn keeps the full tool-enabled agent")
    internal func oneShotTurnKeepsTools() async {
        let backend = VoiceBackendSpy()
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        _ = viewModel.beginSwitchToSession(key: "voice-session")

        await viewModel.submitLocalVoiceTranscript("summarize the readme")
        #expect(backend.submittedChatModes.last == false)
    }

    @Test("start and stop issue the expected voice RPCs")
    internal func startAndStopVoiceRecording() async {
        let backend = VoiceBackendSpy()
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        _ = viewModel.beginSwitchToSession(key: "voice-start-stop")

        await viewModel.startVoiceRecording()
        #expect(backend.voiceActions == ["on"])
        #expect(backend.recordActions == ["start"])

        viewModel.receiveGatewayEventForTesting(
            .voiceStatus(state: "recording"),
            sessionID: "voice-start-stop"
        )
        #expect(viewModel.isVoiceRecording)

        await viewModel.stopVoiceRecording()
        #expect(backend.recordActions == ["start", "stop"])
        #expect(backend.voiceActions == ["on", "off"])
        #expect(!viewModel.isVoiceRecording)
    }

    @Test("transcript cleanup handles RPC failures and still submits speech")
    internal func transcriptCleanupHandlesFailures() async {
        let backend = VoiceBackendSpy()
        backend.failVoiceRecord = true
        backend.failVoiceToggle = true
        let viewModel = ChatViewModel()
        viewModel.setGatewayClient(backend)
        _ = viewModel.beginSwitchToSession(key: "voice-session")

        viewModel.receiveGatewayEventForTesting(
            .voiceTranscript(text: "send this", noSpeechLimit: false),
            sessionID: "voice-session"
        )

        for _ in 0..<100 where backend.submittedPrompts.isEmpty {
            await Task.yield()
        }

        #expect(backend.recordActions == ["stop"])
        #expect(backend.voiceActions == ["off"])
        #expect(backend.submittedPrompts.count == 1)
        #expect(backend.submittedPrompts.first?.sessionID == "voice-session")
        #expect(backend.submittedPrompts.first?.text == "send this")
    }
}
