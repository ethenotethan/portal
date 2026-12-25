import Foundation
import Testing
@testable import Portal

@Suite("Thinking Trace")
internal struct ThinkingTraceTests {
    @Test("contiguous deltas merge while kinds and labelled blocks stay distinct")
    internal func preservesStreamingBlockBoundaries() throws {
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)
        var trace = ThinkingTrace(isStreaming: true, updatedAt: startedAt)

        trace.append("first ", kind: .thinking)
        trace.append("second", kind: .thinking)
        trace.append("reason", kind: .reasoning)
        trace.appendDiscreteBlock("reference", kind: .moaReference, label: "model-a")
        trace.append("tail", kind: .moaReference)

        #expect(trace.blocks.count == 4)
        #expect(trace.blocks[0].kind == .thinking)
        #expect(trace.blocks[0].text == "first second")
        #expect(trace.blocks[1].kind == .reasoning)
        #expect(trace.blocks[2].label == "model-a")
        #expect(trace.blocks[3].text == "tail")
        #expect(trace.fullText == "first second\nreason\nreference\ntail")
        #expect(trace.characterCount == 31)
        #expect(trace.isStreaming)
        #expect(trace.updatedAt >= startedAt)

        trace.finish()

        #expect(!trace.isStreaming)
        #expect(trace.updatedAt >= trace.blocks.last?.updatedAt ?? .distantPast)
    }
}
