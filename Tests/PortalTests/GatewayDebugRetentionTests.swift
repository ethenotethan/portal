import Testing
@testable import Portal

@MainActor
@Suite("Gateway debug retention")
internal struct GatewayDebugRetentionTests {
    @Test("recent transport events retain only the newest bounded tail")
    internal func recentEventsAreBounded() {
        let client = GatewayClient()

        for index in 0..<45 {
            client.recordDebugEvent(.inbound, name: "event-\(index)")
        }

        let events = client.diagnosticSnapshot().recentEvents
        #expect(events.count == 40)
        #expect(events.first?.name == "event-5")
        #expect(events.last?.name == "event-44")
    }

    @Test("drop diagnostics retain recent categories and aggregate repeats")
    internal func droppedReasonsAreBoundedAndAggregated() {
        let client = GatewayClient()

        for index in 0..<13 {
            client.recordDebugEvent(.dropped, name: "message.delta", detail: "reason-\(index)")
        }
        client.recordDebugEvent(.dropped, name: "message.delta", detail: "reason-12")

        let reasons = client.diagnosticSnapshot().droppedEventReasons
        #expect(reasons.count == 12)
        #expect(reasons.first?.reason == "reason-12")
        #expect(reasons.first?.count == 2)
        #expect(!reasons.contains { $0.reason == "reason-0" })
    }
}
