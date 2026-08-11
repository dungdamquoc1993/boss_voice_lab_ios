import Foundation
import SharedBetaCore

/// Everything the app can receive from a voice runtime, regardless of how it arrived.
enum VoiceIncoming: Sendable {
    case event(RuntimeEnvelope)
    case audio(AudioFrameV1)
}

/// Mirrors `TransportCapabilities` on the server so both sides describe the same seam.
struct VoiceTransportCapabilities: Equatable, Sendable {
    let name: String
    let reliableOrderedControl: Bool
    let independentAudioChannel: Bool
    /// True when the app schedules playback itself and therefore owns playback truth.
    let clientAudioClock: Bool
    let serverAudioClock: Bool
    let supportsBackpressure: Bool
    /// Client-side only: true when the transport captures and uploads the microphone
    /// itself, so `AudioIOController` must not tap the input node or send frames.
    let ownsMicrophone: Bool
}

/// The seam that keeps `AppStore` from knowing whether it is talking over WebSocket or WebRTC.
///
/// Implementations must emit the same `VoiceIncoming` values for the same runtime events,
/// which is what the backend transport conformance suite asserts from the other side.
protocol VoiceTransport: Actor {
    nonisolated var capabilities: VoiceTransportCapabilities { get }

    func connect() -> AsyncThrowingStream<VoiceIncoming, Error>
    func send(_ control: ClientControl) async throws
    func send(frame: AudioFrameV1) async throws
    func close()
}

/// Which transport the user picked. Kept separate from `VoiceTransport` so the picker,
/// the factory and telemetry all agree on one spelling.
enum VoiceTransportKind: String, CaseIterable, Identifiable, Sendable {
    case websocket
    case webrtc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .websocket: "WebSocket"
        case .webrtc: "WebRTC"
        }
    }
}

@Sendable
func makeVoiceTransport(
    kind: VoiceTransportKind,
    baseURL: URL,
    sessionID: String,
    token: String,
    requestContext: BetaRequestContext
) -> any VoiceTransport {
    switch kind {
    case .websocket:
        WebSocketVoiceTransport(
            baseURL: baseURL,
            sessionID: sessionID,
            token: token,
            requestContext: requestContext
        )
    case .webrtc:
        WebRTCVoiceTransport(
            baseURL: baseURL,
            sessionID: sessionID,
            token: token,
            requestContext: requestContext
        )
    }
}
