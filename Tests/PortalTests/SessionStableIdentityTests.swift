import Foundation
import Testing
@testable import Portal

@Suite("Stable session identity")
@MainActor
internal struct SessionStableIdentityTests {
    @Test("re-registering a mapped runtime session selects its stable identity")
    internal func duplicateOwnedSessionKeepsStableSelection() {
        let databaseID = "database-\(UUID().uuidString)"
        let gatewayID = "runtime-\(UUID().uuidString)"
        let viewModel = SessionListViewModel()
        var existing = Session(id: databaseID, messageCount: 0)
        existing.gatewayID = gatewayID
        viewModel.sessions = [existing]

        viewModel.registerOwnedSession(shortHexID: gatewayID)

        #expect(viewModel.sessions.map(\.id) == [databaseID])
        #expect(viewModel.activeSessionID == databaseID)
    }
}
