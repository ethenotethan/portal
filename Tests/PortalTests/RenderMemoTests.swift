import Testing
@testable import Portal

@Suite("Render memo")
internal struct RenderMemoTests {

    @Test("Repeated keys reuse the first computed value")
    internal func reusesCachedValue() {
        let memo = RenderMemo<Int>()
        var computations = 0

        let first = memo.value(for: "same") {
            computations += 1
            return computations
        }
        let second = memo.value(for: "same") {
            computations += 1
            return computations
        }

        #expect(first == 1)
        #expect(second == 1)
        #expect(computations == 1)
    }

    @Test("The oldest inserted key is evicted at the configured limit")
    internal func evictsInFirstInFirstOutOrder() {
        let memo = RenderMemo<String>(limit: 2)

        #expect(memo.value(for: "first") { "first-v1" } == "first-v1")
        #expect(memo.value(for: "second") { "second-v1" } == "second-v1")
        #expect(memo.value(for: "first") { "unexpected" } == "first-v1")
        #expect(memo.value(for: "third") { "third-v1" } == "third-v1")

        #expect(memo.value(for: "second") { "unexpected" } == "second-v1")
        #expect(memo.value(for: "first") { "first-v2" } == "first-v2")
    }
}
