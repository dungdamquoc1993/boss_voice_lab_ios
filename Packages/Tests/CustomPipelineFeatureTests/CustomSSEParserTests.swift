import XCTest
@testable import CustomPipelineFeature

final class CustomPipelineSSEParserTests: XCTestCase {
    func testParsesMultilineEvent() {
        var parser = SSEParser()
        XCTAssertNil(parser.consume(line: "id: 8"))
        XCTAssertNil(parser.consume(line: "event: response.text.delta"))
        XCTAssertNil(parser.consume(line: "data: {\"first\":1}"))
        XCTAssertNil(parser.consume(line: "data: tail"))
        XCTAssertEqual(parser.consume(line: ""), SSEEvent(id: 8, type: "response.text.delta", data: "{\"first\":1}\ntail"))
    }
}
