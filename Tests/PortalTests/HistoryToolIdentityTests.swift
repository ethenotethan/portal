import Foundation
import Testing
@testable import Portal

/// Gateway history carries no tool_call_id, so `parseHistoryMessages` synthesizes
/// one — and that synthetic id becomes SwiftUI's `ForEach` identity in the tool
/// trail. It used to be derived from the message count, which is constant across
/// a run of consecutive tool entries, so every tool in a resumed turn shared an
/// id. SwiftUI logged "the ID hist_3 occurs multiple times" hundreds of times and
/// rebuilt rows instead of diffing them, pinning the main thread for as long as
/// the transcript was on screen. These tests pin the identity contract.
@Suite("Synthetic tool identity in resumed history")
internal struct HistoryToolIdentityTests {
    private func tool(_ name: String, context: String? = nil) -> [String: AnyCodable] {
        var raw: [String: AnyCodable] = ["role": AnyCodable("tool"), "name": AnyCodable(name)]
        if let context { raw["context"] = AnyCodable(context) }
        return raw
    }

    private func assistant(_ text: String) -> [String: AnyCodable] {
        ["role": AnyCodable("assistant"), "text": AnyCodable(text)]
    }

    private func user(_ text: String) -> [String: AnyCodable] {
        ["role": AnyCodable("user"), "text": AnyCodable(text)]
    }

    @Test("Consecutive tool entries in one turn each get a distinct id")
    internal func consecutiveToolsAreUniquelyIdentified() throws {
        let raw = [
            user("go"),
            assistant("Working"),
            tool("Read"),
            tool("Grep"),
            tool("Edit"),
            tool("Bash"),
            assistant("Done")
        ]

        let messages = ChatViewModel.parseHistoryMessages(raw)
        let trail = try #require(messages.first(where: { !$0.toolCalls.isEmpty })).toolCalls
        #expect(trail.count == 4)
        #expect(Set(trail.map(\.id)).count == 4)
    }

    @Test("Ids stay unique across turns, not just within one")
    internal func idsAreUniqueAcrossTurns() {
        let raw = [
            assistant("First"),
            tool("Read"),
            tool("Grep"),
            assistant("Second"),
            tool("Read"),
            tool("Grep"),
            assistant("Third")
        ]

        let allIDs = ChatViewModel.parseHistoryMessages(raw).flatMap { $0.toolCalls.map(\.id) }
        #expect(allIDs.count == 4)
        #expect(Set(allIDs).count == 4)
    }

    @Test("The trail keeps history order and the entries' own detail")
    internal func trailPreservesOrderAndContext() throws {
        let raw = [
            assistant("Working"),
            tool("Read", context: "ChatViewModel.swift"),
            tool("Edit", context: "ConversationPanel.swift"),
            assistant("Done")
        ]

        let trail = try #require(ChatViewModel.parseHistoryMessages(raw).first).toolCalls
        #expect(trail.map(\.name) == ["Read", "Edit"])
        #expect(trail.map(\.context) == ["ChatViewModel.swift", "ConversationPanel.swift"])
        #expect(trail.allSatisfy { $0.isComplete })
    }

    @Test("Worker cards restore onto their exact authored rows without a local cache")
    internal func restoresWorkerCardsByParentRow() throws {
        let raw = try JSONDecoder().decode([[String: AnyCodable]].self, from: Data("""
        [
          {"role":"user","row_id":11,"text":"Same prompt"},
          {"role":"tool","name":"delegate_task","parent_turn_row_id":11,"attached_runs":[
            {"task_index":0,"subagent_id":"worker-a","child_session_id":"stored-a"}]},
          {"role":"assistant","text":"Same reply"},
          {"role":"user","row_id":12,"text":"Same prompt"},
          {"role":"user","row_id":13,"display_kind":"steer","text":"Steer"},
          {"role":"tool","name":"delegate_task","parent_turn_row_id":12,"attached_runs":[
            {"task_index":0,"subagent_id":"worker-b","child_session_id":"stored-b"},
            {"task_index":0,"subagent_id":"worker-b","child_session_id":"duplicate"},
            {"task_index":1,"subagent_id":"missing-child"},
            {"task_index":2,"subagent_id":"empty-child","child_session_id":" "},
            {"task_index":-1,"subagent_id":"bad-index","child_session_id":"stored-bad"},
            {"task_index":3,"subagent_id":"worker-c","child_session_id":"stored-c"}]},
          {"role":"assistant","text":"Same reply"},
          {"role":"user","row_id":14,"display_kind":"hidden","text":"Hidden"},
          {"role":"tool","name":"delegate_task","parent_turn_row_id":14,"attached_runs":[
            {"task_index":0,"subagent_id":"hidden-worker","child_session_id":"hidden-child"}]},
          {"role":"tool","name":"delegate_task","parent_turn_row_id":13,"attached_runs":[
            {"task_index":0,"subagent_id":"steer-worker","child_session_id":"steer-child"}]},
          {"role":"tool","name":"delegate_task","parent_turn_row_id":99,"attached_runs":[
            {"task_index":0,"subagent_id":"orphan-worker","child_session_id":"orphan-child"}]},
          {"role":"tool","name":"read_file","parent_turn_row_id":12,"attached_runs":[
            {"task_index":0,"subagent_id":"wrong-tool","child_session_id":"wrong-child"}]},
          {"role":"tool","name":"delegate_task","args":{"tasks":[{"goal":"Legacy"}]}}
        ]
        """.utf8))

        let messages = ChatViewModel.parseHistoryMessages(raw)
        #expect(messages.map(\.content) == ["Same prompt", "Same reply", "Same prompt", "Steer", "Same reply"])
        #expect(messages.map { $0.attachedRuns.map(\.id) } == [[], ["worker-a"], [], [], ["worker-b", "worker-c"]])
        let runs = messages.flatMap(\.attachedRuns)
        #expect(runs.compactMap(\.childSessionID) == ["stored-a", "stored-b", "stored-c"])
        #expect(runs.allSatisfy { !$0.status.isLive && $0.statusLabel(parentIsStreaming: false) == "Status unavailable" })
        #expect(runs.allSatisfy { $0.ownerSessionID == nil && $0.summary == nil })
    }

    @Test("Cache enrichment cannot replace or duplicate a gateway worker locator")
    internal func mergeKeepsGatewayWorkerLocators() throws {
        var prompt = ChatMessage(role: .user, content: "Dispatch")
        let gatewayRun = AttachedRun(id: "worker-a", childSessionID: "stored-a", status: .unknown)
        let secondRun = AttachedRun(id: "worker-b", childSessionID: "stored-b", status: .unknown)
        prompt.attachedRuns = [gatewayRun, secondRun]
        let reply = ChatMessage(role: .assistant, content: "Sent")

        var cachedReply = reply
        cachedReply.attachedRuns = [
            AttachedRun(id: "worker-a", ownerSessionID: "old-runtime", goal: "Review",
                        childSessionID: "stored-a", status: .completed, summary: "Review done"),
            AttachedRun(id: "worker-b", childSessionID: "stale-child", status: .failed, summary: "Wrong child")
        ]
        let merged = ChatViewModel.mergeHistory(gateway: [prompt, reply], local: [cachedReply])
        let runs = try #require(merged.first).attachedRuns
        #expect(runs.map(\.id) == ["worker-a", "worker-b"])
        #expect(runs.first?.childSessionID == "stored-a")
        #expect(runs.first?.summary == "Review done")
        #expect(runs.first?.status == .completed)
        #expect(runs.first?.ownerSessionID == nil)
        #expect(runs.last == secondRun)
        #expect(merged.last?.attachedRuns.isEmpty == true)
    }

    @Test("Resume keeps newer in-memory completion metadata over a stale disk snapshot")
    internal func resumeMergeKeepsLiveCompletionTimestamp() throws {
        let completedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let gateway = ChatMessage(role: .assistant, content: "Finished", sentAt: nil)
        let staleDisk = ChatMessage(role: .assistant, content: "Finished", sentAt: nil)
        let liveMemory = ChatMessage(role: .assistant, content: "Finished", sentAt: completedAt)

        let merged = ChatViewModel.mergeResumeHistory(
            gateway: [gateway], disk: [staleDisk], memory: [liveMemory]
        )

        #expect(try #require(merged.first).sentAt == completedAt)
    }

    @Test("Resume replacement re-reads a completion that settled after its first snapshot")
    internal func resumeReplacementKeepsLateCompletionTimestamp() throws {
        let completedAt = Date(timeIntervalSince1970: 1_800_000_001)
        let resumed = ChatMessage(role: .assistant, content: "Finished", sentAt: nil)
        let completed = ChatMessage(role: .assistant, content: "Finished", sentAt: completedAt)

        let whileStreaming = ChatViewModel.mergeSettledResumeHistory(
            gateway: [resumed], latestMessages: [completed], latestIsSettled: false
        )
        #expect(try #require(whileStreaming.first).sentAt == nil)

        let atReplacement = ChatViewModel.mergeSettledResumeHistory(
            gateway: whileStreaming, latestMessages: [completed], latestIsSettled: true
        )
        #expect(try #require(atReplacement.first).sentAt == completedAt)
    }

    @Test("Tools trailing the transcript still land on the last assistant turn")
    internal func trailingToolsAreFlushed() throws {
        let raw = [assistant("Working"), tool("Read"), tool("Grep")]
        let last = try #require(ChatViewModel.parseHistoryMessages(raw).last)
        #expect(Set(last.toolCalls.map(\.id)).count == 2)
    }

    @MainActor
    @Test internal func toolOnlyTurnCannotBorrowAnAdjacentReply() {
        let raw = [user("First prompt"), assistant("First answer"),
                   user("Work without a reply"), tool("Read"), tool("Grep"),
                   user("Third prompt"), assistant("Third answer")]
        let gateway = ChatViewModel.parseHistoryMessages(raw)
        let cached = [ChatMessage(role: .assistant, content: "First answer, cached in full"),
                      ChatMessage(role: .assistant, content: "Third answer, cached in full")]
        let merged = ChatViewModel.mergeHistory(gateway: gateway, local: cached)
        #expect(merged.filter { $0.role == .assistant }.map(\.content) ==
                ["First answer, cached in full", "", "Third answer, cached in full"])
        let activity = PrivateThreadActivity(messages: merged, tools: [], streamingMessageID: nil, live: false).graph
        #expect(activity.turns.map(\.prompt) == ["Work without a reply"])
        #expect(activity.turns.flatMap(\.nodes).map(\.name) == ["Read", "Grep"])
    }
}
