import XCTest
@testable import CustomPipelineFeature

@MainActor
final class CustomPipelineModeCoordinatorTests: XCTestCase {
    func testTextAndVoiceAreExclusive() throws {
        let coordinator = ModeCoordinator()
        try coordinator.beginText()
        XCTAssertThrowsError(try coordinator.beginVoice())
        coordinator.streamText(turnID: "turn_1")
        coordinator.reconcile()
        coordinator.idle()
        try coordinator.beginVoice()
        coordinator.voiceReady(runtimeID: "runtime_1")
        XCTAssertThrowsError(try coordinator.beginText())
    }
}
