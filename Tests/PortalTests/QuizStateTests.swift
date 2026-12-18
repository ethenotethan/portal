import Testing
@testable import Portal

@Suite("Quiz runtime state")
internal struct QuizStateTests {
    private static let questions = [
        QuizQuestion(
            q: "Capital of Thailand?",
            options: ["Bangkok", "Chiang Mai", "Phuket", "Khon Kaen"],
            correct: "A",
            explanation: "Bangkok is the capital.",
            id: "q-1"
        ),
        QuizQuestion(
            q: "Two plus two?",
            options: ["Three", "Four", "Five", "Six"],
            correct: "B",
            explanation: "2 + 2 = 4.",
            id: "q-2"
        ),
    ]

    @Test("correct answers resolve to option text and malformed keys stay visible")
    internal func correctAnswerResolution() {
        #expect(Self.questions[0].correctAnswer == "Bangkok")

        let malformed = QuizQuestion(
            q: "Malformed",
            options: ["Only option"],
            correct: "Z",
            explanation: "Invalid fixture",
            id: "malformed"
        )
        #expect(malformed.correctAnswer == "Z")
    }

    @Test("an unknown question cannot mutate score or answer history")
    internal func unknownQuestionIsRejectedWithoutMutation() {
        var state = QuizState(questions: Self.questions, topic: "Basics")

        let accepted = state.answer(questionID: "missing", option: "A")
        #expect(!accepted)
        #expect(state.score == 0)
        #expect(state.selectedAnswers.isEmpty)
        #expect(state.answeredQuestions.isEmpty)
        #expect(state.progress == (current: 1, total: 2))
    }

    @Test("answers, progress, review data, and completion advance together")
    internal func sessionLifecycle() throws {
        var state = QuizState(questions: Self.questions, topic: "Basics")

        #expect(state.currentQuestion?.id == "q-1")
        let firstWasCorrect = state.answer(questionID: "q-1", option: "B")
        #expect(!firstWasCorrect)
        #expect(state.progress == (current: 2, total: 2))
        state.advance()

        #expect(state.currentQuestion?.id == "q-2")
        let secondWasCorrect = state.answer(questionID: "q-2", option: "B")
        #expect(secondWasCorrect)
        #expect(state.score == 1)
        let wrong = try #require(state.wrongAnswers.first)
        #expect(wrong.question.id == "q-1")
        #expect(wrong.selected == "B")

        state.advance()
        #expect(state.currentQuestion == nil)
        #expect(state.isComplete)
    }
}
