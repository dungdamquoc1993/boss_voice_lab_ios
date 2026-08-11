import Foundation
import SharedBetaCore

actor WebSocketVoiceTransport: VoiceTransport {
    private let handshakeRequest: URLRequest
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var continuation: AsyncThrowingStream<VoiceIncoming, Error>.Continuation?

    nonisolated let capabilities = VoiceTransportCapabilities(
        name: "websocket",
        reliableOrderedControl: true,
        // Audio and control share one socket; the lane field is logical, not physical.
        independentAudioChannel: false,
        clientAudioClock: true,
        serverAudioClock: false,
        supportsBackpressure: true,
        ownsMicrophone: false
    )

    init(
        baseURL: URL,
        sessionID: String,
        token: String,
        requestContext: BetaRequestContext,
        session: URLSession = .shared
    ) {
        handshakeRequest = Self.makeHandshakeRequest(
            baseURL: baseURL,
            sessionID: sessionID,
            token: token,
            requestContext: requestContext
        )
        self.session = session
    }

    nonisolated static func makeHandshakeRequest(
        baseURL: URL,
        sessionID: String,
        token: String,
        requestContext: BetaRequestContext
    ) -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        components.path = "/v1/sessions/\(sessionID)/voice/ws"
        components.queryItems = nil
        return AuthenticatedRequestBuilder(context: requestContext).authenticated(
            URLRequest(url: components.url!),
            bearerToken: token
        )
    }

    func connect() -> AsyncThrowingStream<VoiceIncoming, Error> {
        let (stream, continuation) = AsyncThrowingStream<VoiceIncoming, Error>.makeStream()
        self.continuation = continuation
        let socket = session.webSocketTask(with: handshakeRequest)
        self.socket = socket
        socket.resume()
        receiveTask = Task { await receiveLoop() }
        return stream
    }

    func send(_ control: ClientControl) async throws {
        guard let socket else { throw URLError(.notConnectedToInternet) }
        let text = String(decoding: try JSONEncoder().encode(control), as: UTF8.self)
        try await socket.send(.string(text))
    }

    func send(frame: AudioFrameV1) async throws {
        guard let socket else { throw URLError(.notConnectedToInternet) }
        try await socket.send(.data(try frame.encode()))
    }

    func close() {
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        continuation?.finish()
        continuation = nil
    }

    private func receiveLoop() async {
        guard let socket else { return }
        do {
            while !Task.isCancelled {
                switch try await socket.receive() {
                case .string(let text):
                    let envelope = try JSONDecoder().decode(RuntimeEnvelope.self, from: Data(text.utf8))
                    continuation?.yield(.event(envelope))
                case .data(let data):
                    continuation?.yield(.audio(try AudioFrameV1.decode(data)))
                @unknown default:
                    continue
                }
            }
            continuation?.finish()
        } catch is CancellationError {
            continuation?.finish()
        } catch {
            continuation?.finish(throwing: error)
        }
    }
}
