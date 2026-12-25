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

    @Test("re-registering by stable identity does not create a duplicate")
    internal func duplicateStableSessionKeepsStableSelection() {
        let databaseID = "database-\(UUID().uuidString)"
        let viewModel = SessionListViewModel()
        viewModel.sessions = [Session(id: databaseID, messageCount: 0)]

        viewModel.registerOwnedSession(shortHexID: databaseID)

        #expect(viewModel.sessions.map(\.id) == [databaseID])
        #expect(viewModel.activeSessionID == databaseID)
    }

    @Test("background re-registration cannot steal selection among five mapped sessions")
    internal func backgroundDuplicateKeepsFiveSessionSelection() throws {
        let viewModel = SessionListViewModel()
        let sessions = (1...5).map { index in
            var session = Session(id: "database-\(index)-\(UUID().uuidString)", messageCount: index)
            session.gatewayID = "runtime-\(index)-\(UUID().uuidString)"
            return session
        }
        viewModel.sessions = sessions
        viewModel.activeSessionID = sessions[4].id
        let backgroundGatewayID = try #require(sessions[1].gatewayID)

        viewModel.registerOwnedSession(shortHexID: backgroundGatewayID, select: false)

        #expect(viewModel.sessions.map(\.id) == sessions.map(\.id))
        #expect(viewModel.activeSessionID == sessions[4].id)
    }
}
