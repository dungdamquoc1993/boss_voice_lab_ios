import Foundation

@MainActor
final class PlaybackLedger {
    private(set) var responseID: String?
    private(set) var scheduledThroughSample: UInt64 = 0
    private(set) var playedThroughSample: UInt64 = 0

    func begin(responseID: String) {
        self.responseID = responseID
        scheduledThroughSample = 0
        playedThroughSample = 0
    }

    func schedule(start: UInt64, count: UInt32) throws {
        guard start == scheduledThroughSample else { throw PlaybackError.nonContiguous }
        scheduledThroughSample += UInt64(count)
    }

    func progress(_ sample: UInt64) {
        playedThroughSample = min(scheduledThroughSample, max(playedThroughSample, sample))
    }

    /// Resolve the cursor for a server-requested stop. A response can be interrupted
    /// before its first audio chunk reaches the client; in that case this ledger still
    /// describes the previous response and none of its cursor is valid for the new one.
    func stop(responseID: String, renderedThroughSample: UInt64) -> UInt64 {
        if self.responseID != responseID {
            begin(responseID: responseID)
            return 0
        }
        progress(renderedThroughSample)
        return playedThroughSample
    }

    enum PlaybackError: Error { case nonContiguous }
}

@MainActor
final class InterruptionFence {
    private(set) var generationFloor = 0

    func reset() { generationFloor = 0 }

    func accepts(generation: Int) -> Bool { generation >= generationFloor }

    func stopControl(
        eventGeneration: Int,
        responseID: String,
        playedThroughSample: UInt64,
        clientMonotonicMS: Double
    ) -> ClientControl {
        generationFloor = max(generationFloor, eventGeneration)
        return ClientControl(type: "playback.stopped", payload: [
            "response_id": .string(responseID),
            "played_through_sample": .number(Double(playedThroughSample)),
            "client_monotonic_ms": .number(clientMonotonicMS)
        ])
    }
}
