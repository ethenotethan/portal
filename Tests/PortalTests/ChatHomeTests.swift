import Foundation
import Testing
@testable import Portal

@Suite("Chat home persistence")
internal struct ChatHomeTests {
    @Test internal func onlyAConfirmedHomeIsRestoredForItsBackend() throws {
        let suite = "ChatHomeTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ChatHomeStore(defaults: defaults)
        let alpha = ChatHomeScope(gatewayID: UUID(), address: "https://alpha.example")
        let beta = ChatHomeScope(gatewayID: UUID(), address: "https://beta.example")
        let edited = ChatHomeScope(gatewayID: alpha.gatewayID, address: beta.address)

        #expect(first.sessionID(for: alpha) == nil)
        first.remember("db-home", for: alpha)
        let reopened = ChatHomeStore(defaults: defaults)
        #expect(reopened.sessionID(for: alpha) == "db-home")
        #expect(reopened.sessionID(for: beta) == nil)
        #expect(reopened.sessionID(for: edited) == nil)
    }

    @Test("private threads stay scoped to both gateway identity and address")
    internal func privateThreadsDoNotBleedAcrossBackends() throws {
        let suite = "ChatHomeTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gatewayID = UUID()
        let scope = ChatHomeScope(gatewayID: gatewayID, address: "https://shared.example")
        let otherGateway = ChatHomeScope(gatewayID: UUID(), address: scope.address)
        let editedAddress = ChatHomeScope(gatewayID: gatewayID, address: "https://edited.example")
        let store = PrivateChatThreadStore(defaults: defaults)
        var threads = PrivateChatThreads()
        let root = threads.addRoot("Gateway-specific thread")
        _ = try #require(root)

        store.save(threads, for: scope)

        #expect(store.load(for: scope).roots.count == 1)
        #expect(store.load(for: otherGateway).roots.isEmpty)
        #expect(store.load(for: editedAddress).roots.isEmpty)
    }

    @Test internal func homeCandidateIgnoresNewerExternalArchivedAndUnresolvedSessions() {
        let home = Session(id: "home", source: "tui", messageCount: 2,
                           lastActive: Date(timeIntervalSince1970: 1), gatewayID: "home-runtime")
        let newer = Date(timeIntervalSince1970: 2)
        let cron = Session(id: "cron", source: "cron", messageCount: 1, lastActive: newer, gatewayID: "run")
        let telegram = Session(id: "telegram", source: "telegram", messageCount: 2, lastActive: newer)
        let unresolved = Session(id: "pending", source: "tui", messageCount: 2, lastActive: newer, gatewayID: "pending")
        let local = Session(id: "local", messageCount: 2, lastActive: newer, gatewayID: "local-runtime")
        var archived = home
        archived.id = "archived"
        archived.lastActive = newer
        archived.isArchived = true

        let other = [cron, telegram, unresolved, local, archived]
        #expect(ChatHomeStore.existingConversation(in: other) == nil)
        #expect(ChatHomeStore.existingConversation(in: other + [home])?.id == home.id)
    }

    @Test internal func homeCandidateUsesRecencyWithADeterministicTieBreak() {
        let recent = Date(timeIntervalSince1970: 3)
        let older = Session(id: "older", source: "portal", messageCount: 2,
                            lastActive: Date(timeIntervalSince1970: 1), gatewayID: "older-runtime")
        let alpha = Session(id: "alpha", source: "tui", messageCount: 2,
                            startedAt: recent, gatewayID: "alpha-runtime")
        let zulu = Session(id: "zulu", source: "portal", messageCount: 2,
                           lastActive: recent, gatewayID: "zulu-runtime")

        #expect(ChatHomeStore.existingConversation(in: [zulu, older, alpha])?.id == "zulu")
        #expect(ChatHomeStore.existingConversation(in: [older, alpha])?.id == "alpha")
    }
}
