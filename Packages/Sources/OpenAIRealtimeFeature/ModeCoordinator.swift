import Foundation
import Observation

@MainActor
@Observable
final class ModeCoordinator {
    enum State: Equatable, Sendable {
        case idleText
        case submittingText
        case streamingText(turnID: String)
        case openingRealtime
        case realtimeReady(runtimeID: String)
        case closingRealtime
        case reconciling
        case failed(String)

        var isTransitioning: Bool {
            switch self {
            case .submittingText, .openingRealtime, .closingRealtime, .reconciling:
                true
            default:
                false
            }
        }
    }

    private(set) var state: State = .idleText

    func beginTextSubmission() throws {
        guard case .idleText = state else { throw Conflict.current(state) }
        transition(to: .submittingText, event: "text_submission.begin")
    }

    func textStreaming(turnID: String) {
        transition(
            to: .streamingText(turnID: turnID),
            event: "text_stream.started"
        )
    }

    func beginRealtimeOpen() throws {
        switch state {
        case .idleText, .streamingText:
            transition(to: .openingRealtime, event: "realtime_open.begin")
        default:
            throw Conflict.current(state)
        }
    }

    func realtimeReady(runtimeID: String) {
        transition(
            to: .realtimeReady(runtimeID: runtimeID),
            event: "realtime_open.ready"
        )
    }

    func beginRealtimeClose() {
        transition(to: .closingRealtime, event: "realtime_close.begin")
    }

    func beginReconciliation() {
        transition(to: .reconciling, event: "realtime_reconciliation.begin")
    }

    func idle() {
        transition(to: .idleText, event: "mode.idle")
    }

    func fail(_ error: Error) {
        transition(
            to: .failed(error.localizedDescription),
            event: "mode.failed"
        )
        AppLog.realtimeError(
            "event=mode.error type=\(String(describing: type(of: error))) "
                + "detail=\(error.localizedDescription)"
        )
    }

    private func transition(to next: State, event: String) {
        let previous = state
        state = next
        AppLog.lifecycleInfo(
            "event=\(event) from=\(String(describing: previous)) "
                + "to=\(String(describing: next))"
        )
    }

    enum Conflict: LocalizedError {
        case current(State)

        var errorDescription: String? {
            "Another mode operation is already active."
        }
    }
}
