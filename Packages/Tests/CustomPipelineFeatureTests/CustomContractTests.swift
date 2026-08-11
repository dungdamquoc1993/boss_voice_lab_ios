import XCTest
@testable import CustomPipelineFeature

final class CustomPipelineContractTests: XCTestCase {
    func testDecodesSharedRuntimeFixture() throws {
        let fixture = Data("""
        {
          "protocol_version": 1,
          "session_id": "sess_fixture",
          "runtime_id": "vrun_fixture",
          "turn_id": "turn_fixture",
          "event_id": 7,
          "generation": 2,
          "type": "response.text.delta",
          "payload": {"delta": "Xin chào"}
        }
        """.utf8)
        let event = try JSONDecoder().decode(RuntimeEnvelope.self, from: fixture)
        XCTAssertEqual(event.protocolVersion, 1)
        XCTAssertEqual(event.runtimeID, "vrun_fixture")
        XCTAssertEqual(event.payload["delta"]?.string, "Xin chào")
    }
}
