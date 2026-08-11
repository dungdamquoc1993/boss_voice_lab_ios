import XCTest
@testable import CustomPipelineFeature

@MainActor
final class PlaybackLedgerTests: XCTestCase {
    func testCursorIsMonotonicAndBounded() throws {
        let ledger = PlaybackLedger()
        ledger.begin(responseID: "r1")
        try ledger.schedule(start: 0, count: 100)
        ledger.progress(80)
        ledger.progress(20)
        XCTAssertEqual(ledger.playedThroughSample, 80)
        ledger.progress(1_000)
        XCTAssertEqual(ledger.playedThroughSample, 100)
    }

    func testStopForResponseBeforeFirstAudioResetsStaleCursor() throws {
        let ledger = PlaybackLedger()
        ledger.begin(responseID: "old-response")
        try ledger.schedule(start: 0, count: 4_800)
        ledger.progress(2_400)

        let stopped = ledger.stop(
            responseID: "new-response-without-audio",
            renderedThroughSample: 2_400
        )

        XCTAssertEqual(stopped, 0)
        XCTAssertEqual(ledger.responseID, "new-response-without-audio")
        XCTAssertEqual(ledger.scheduledThroughSample, 0)
        XCTAssertEqual(ledger.playedThroughSample, 0)
    }

    @MainActor
    func testInterruptionFenceRejectsOldGenerationAndBuildsAckImmediately() throws {
        let fence = InterruptionFence()
        let started = ContinuousClock.now
        let control = fence.stopControl(
            eventGeneration: 4,
            responseID: "resp_old",
            playedThroughSample: 2400,
            clientMonotonicMS: 10
        )
        XCTAssertEqual(control.type, "playback.stopped")
        XCTAssertFalse(fence.accepts(generation: 3))
        XCTAssertTrue(fence.accepts(generation: 4))
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(250))
    }
}
