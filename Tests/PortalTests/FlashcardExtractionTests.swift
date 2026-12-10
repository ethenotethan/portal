import Testing
@testable import Portal

@Suite("Flashcard extraction")
internal struct FlashcardExtractionTests {

    @Test("Strict JSON inside a markdown fence produces a deck")
    internal func extractsStrictFencedJSON() throws {
        let deck = try #require(FlashcardResponse.extract(from: """
        Here are the cards:
        ```json
        {"flashcards":[{"front":"Capital of Thailand?","back":"Bangkok","explanation":"Bangkok is Thailand's capital.","category":"Geography","tags":["thailand"]}]}
        ```
        """))

        #expect(deck.topic == "Geography")
        #expect(deck.cards.count == 1)
        #expect(deck.cards[0].front == "Capital of Thailand?")
        #expect(deck.cards[0].tags == ["thailand"])
    }

    @Test("Lenient fallback preserves cards when optional fields have invalid types")
    internal func extractsLenientJSON() throws {
        let deck = try #require(FlashcardResponse.extract(from: """
        {"flashcards":[{"front":"Question","back":"Answer","tags":"not-an-array"}]}
        """))

        #expect(deck.topic == "Flashcards")
        #expect(deck.cards.count == 1)
        #expect(deck.cards[0].explanation == "Answer")
        #expect(deck.cards[0].tags.isEmpty)
    }

    @Test("Malformed JSON produces no deck")
    internal func rejectsMalformedJSON() {
        #expect(FlashcardResponse.extract(from: "```json\n{not json\n```") == nil)
    }
}

@Suite("Flashcard deck state")
internal struct FlashcardDeckStateTests {
    @Test("Recall qualities keep their user-facing labels and symbols")
    internal func qualityPresentation() {
        #expect(SRSQuality.allCases.map(\.label) == ["Didn't know", "Almost", "Good", "Knew it"])
        #expect(SRSQuality.allCases.map(\.emoji) == ["🔴", "🟡", "🟢", "⭐"])
    }

    @Test("Deck summaries distinguish due, learned, and future cards")
    internal func deckSummaries() {
        let overdue = Flashcard(front: "Overdue", back: "A", explanation: "", id: "overdue")
        let untracked = Flashcard(front: "New", back: "B", explanation: "", id: "new")
        let learned = Flashcard(front: "Learned", back: "C", explanation: "", id: "learned")
        let future = Flashcard(front: "Future", back: "D", explanation: "", id: "future")
        var deck = FlashcardDeck(topic: "State", cards: [future, learned, untracked, overdue])

        deck.srsStates.removeValue(forKey: untracked.id)
        deck.srsStates[overdue.id]?.nextReviewDate = .distantPast.addingTimeInterval(1)
        deck.srsStates[learned.id]?.nextReviewDate = .distantPast.addingTimeInterval(2)
        deck.srsStates[learned.id]?.repetitions = 3
        deck.srsStates[learned.id]?.easeFactor = 2.5
        deck.srsStates[future.id]?.nextReviewDate = .distantFuture
        deck.srsStates[future.id]?.repetitions = 3
        deck.srsStates[future.id]?.easeFactor = 2.49

        #expect(deck.totalCount == 4)
        #expect(deck.dueCount == 3)
        #expect(deck.learnedCount == 1)
        #expect(deck.dueCards.map(\.id) == [untracked.id, overdue.id, learned.id])
    }
}
