import Testing
@testable import Portal

@Suite("Five-session quiz presentation isolation")
internal struct FiveSessionQuizIsolationTests {
    private static let quizJSON = """
        {"questions":[
        {"q":"q1","options":["A) a","B) b","C) c","D) d"],"correct":"A","explanation":"e"},
        {"q":"q2","options":["A) a","B) b","C) c","D) d"],"correct":"B","explanation":"e"},
        {"q":"q3","options":["A) a","B) b","C) c","D) d"],"correct":"C","explanation":"e"}]}
        """

    private static func completeQuiz() -> GatewayEvent {
        .messageComplete(payload: MessageCompletePayload(
            text: quizJSON,
            status: "complete",
            usage: nil,
            reasoning: nil,
            rendered: nil,
            warning: nil
        ))
    }

    @Test("five sessions never inherit another session's quiz sheet")
    @MainActor
    internal func fiveSessionQuizSheetsRemainIsolated() {
        let vm = ChatViewModel()
        let sessionIDs = (1...5).map { "quiz-session-\($0)" }

        for sessionID in sessionIDs {
            _ = vm.beginSwitchToSession(key: sessionID)
            #expect(vm.quizQuestions == nil)
            vm.receiveGatewayEventForTesting(.messageStart, sessionID: sessionID)
            vm.receiveGatewayEventForTesting(Self.completeQuiz(), sessionID: sessionID)
            #expect(vm.quizQuestions?.count == 3)
        }

        _ = vm.beginSwitchToSession(key: sessionIDs[0])
        #expect(vm.quizQuestions == nil)
    }
}
