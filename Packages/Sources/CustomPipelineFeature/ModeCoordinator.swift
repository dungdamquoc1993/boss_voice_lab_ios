import Foundation
import Observation

@MainActor
@Observable
final class ModeCoordinator {
    enum State: Equatable, Sendable {
        case idleText
        case submittingText
        case streamingText(String)
        case openingVoice
        case voiceReady(String)
        case capturing
        case voiceBusy(String)
        case closingVoice
        case reconciling
        case failed(String)

        var voiceActive: Bool {
            switch self {
            case .openingVoice, .voiceReady, .capturing, .voiceBusy, .closingVoice: true
            default: false
            }
        }
    }

    private(set) var state: State = .idleText

    func beginText() throws {
        try enterExclusiveWork()
        state = .submittingText
    }

    func streamText(turnID: String) { state = .streamingText(turnID) }

    func beginVoice() throws {
        try enterExclusiveWork()
        state = .openingVoice
    }

    /// `.failed` is terminal for the previous attempt, not an active mode — allow retry.
    private func enterExclusiveWork() throws {
        switch state {
        case .idleText, .failed:
            break
        default:
            throw Conflict.activeMode
        }
    }

    func voiceReady(runtimeID: String) { state = .voiceReady(runtimeID) }

    func beginCapture() throws {
        switch state {
        case .voiceReady:
            state = .capturing
        case .openingVoice:
            throw Conflict.voiceNotReady
        default:
            throw Conflict.activeMode
        }
    }

    func voiceState(_ value: String, runtimeID: String) {
        state = value == "idle" || value == "ready" ? .voiceReady(runtimeID) : .voiceBusy(value)
    }

    func beginCloseVoice() { state = .closingVoice }
    func reconcile() { state = .reconciling }
    func idle() { state = .idleText }
    func fail(_ error: Error) { state = .failed(error.localizedDescription) }

    enum Conflict: LocalizedError {
        case activeMode
        case voiceNotReady

        var errorDescription: String? {
            switch self {
            case .activeMode: "Text and voice modes are exclusive."
            case .voiceNotReady: "Voice is still connecting — wait for ready, then try again."
            }
        }
    }
}
