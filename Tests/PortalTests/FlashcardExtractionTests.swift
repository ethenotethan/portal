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
