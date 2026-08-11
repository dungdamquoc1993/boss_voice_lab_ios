import Testing
@testable import OpenAIRealtimeFeature

struct SSEParserTests {
    @Test
    func parsesMultilineDataAndResets() {
        var parser = SSEParser()
        #expect(parser.consume(line: "id: 105") == nil)
        #expect(parser.consume(line: "event: message.delta") == nil)
        #expect(parser.consume(line: "data: first") == nil)
        #expect(parser.consume(line: "data: second") == nil)
        let event = parser.consume(line: "")
        #expect(
            event == SSEEvent(
                id: 105,
                type: "message.delta",
                data: "first\nsecond"
            )
        )
        #expect(parser.consume(line: ": keepalive") == nil)
    }
}
