import XCTest
@testable import CustomPipelineFeature

final class AudioFrameTests: XCTestCase {
    func testNetworkOrderRoundTrip() throws {
        let frame = AudioFrameV1(
            lane: 2,
            flags: 3,
            streamEpoch: 0x0102_0304,
            sequence: 0x0102_0304_0506_0708,
            clockOrStartSample: 42,
            sampleCount: 2,
            pcm: Data([0, 1, 2, 3])
        )
        let encoded = try frame.encode()
        XCTAssertEqual(encoded.count, 36)
        XCTAssertEqual(encoded.prefix(4), Data("VAF1".utf8))
        XCTAssertEqual(try AudioFrameV1.decode(encoded), frame)
    }

    func testRejectsLengthMismatch() {
        XCTAssertThrowsError(try AudioFrameV1(
            lane: 1, streamEpoch: 1, sequence: 1, clockOrStartSample: 0,
            sampleCount: 2, pcm: Data([0, 1])
        ).encode())
    }
}
