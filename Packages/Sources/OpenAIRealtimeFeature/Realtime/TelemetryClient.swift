import Foundation
import SharedBetaCore

actor TelemetryClient {
    enum State: Sendable {
        case disconnected
        case connected
        case failed(String)
    }

    private let session: URLSession
    private let requestBuilder: AuthenticatedRequestBuilder
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var endpoint: URL?
    private var outbox: [String: TelemetryEnvelope] = [:]
    private var sequence = 0
    private(set) var state: State = .disconnected

    init(requestContext: BetaRequestContext, session: URLSession = .shared) {
        requestBuilder = AuthenticatedRequestBuilder(context: requestContext)
        self.session = session
    }

    func connect(baseURL: URL, sessionID: String, runtimeID: String) async {
        AppLog.telemetryInfo(
            "event=telemetry.connect.started session_id=\(sessionID) "
                + "runtime_id=\(runtimeID)"
        )
        await disconnect()
        guard
            var components = URLComponents(
                url: baseURL, resolvingAgainstBaseURL: false
            )
        else {
            state = .failed("Invalid backend URL")
            return
        }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path =
            "/api/sessions/\(sessionID)/realtime-sessions/\(runtimeID)/telemetry"
        guard let url = components.url else {
            state = .failed("Invalid telemetry URL")
            AppLog.telemetryError(
                "event=telemetry.connect.failed reason=invalid_url"
            )
            return
        }
        endpoint = url
        receiveTask = Task { [weak self] in
            await self?.connectionLoop()
        }
        AppLog.telemetryInfo(
            "event=telemetry.connect.scheduled endpoint=\(url.path)"
        )
    }

    @discardableResult
    func sendPlayback(
        playedMS: Int,
        itemID: String?,
        responseID: String?
    ) async -> String {
        sequence += 1
        let event = TelemetryEnvelope(
            eventID: UUID().uuidString,
            clientSeq: sequence,
            recordedAt: .now,
            type: "playback.position",
            providerEventID: nil,
            providerItemID: itemID,
            providerResponseID: responseID,
            payload: ["played_ms": .number(Double(playedMS))]
        )
        outbox[event.eventID] = event
        AppLog.telemetryDebug(
            "event=telemetry.playback.queued event_id=\(event.eventID) "
                + "client_seq=\(sequence) played_ms=\(playedMS) "
                + "item_id=\(itemID ?? "none") "
                + "response_id=\(responseID ?? "none") "
                + "outbox=\(outbox.count)"
        )
        await transmit(event)
        return event.eventID
    }

    func flush() async {
        AppLog.telemetryInfo(
            "event=telemetry.flush.started outbox=\(outbox.count)"
        )
        for event in outbox.values {
            await transmit(event)
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !outbox.isEmpty, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        AppLog.telemetryInfo(
            "event=telemetry.flush.completed pending=\(outbox.count) "
                + "acked=\(outbox.isEmpty)"
        )
    }

    func disconnect() async {
        AppLog.telemetryInfo(
            "event=telemetry.disconnect.started pending=\(outbox.count)"
        )
        receiveTask?.cancel()
        receiveTask = nil
        endpoint = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        state = .disconnected
        AppLog.telemetryInfo("event=telemetry.disconnect.completed")
    }

    private func transmit(_ event: TelemetryEnvelope) async {
        guard let task else {
            AppLog.telemetryDebug(
                "event=telemetry.send.deferred event_id=\(event.eventID) "
                    + "reason=no_socket"
            )
            return
        }
        do {
            let data = try JSONEncoder.backend.encode(event)
            // The backend uses Starlette's text-mode receive_json(). Sending
            // Data here creates a binary WebSocket frame, which Starlette
            // cannot decode in that mode and closes the telemetry socket.
            try await task.send(.string(String(decoding: data, as: UTF8.self)))
            AppLog.telemetryDebug(
                "event=telemetry.send.completed event_id=\(event.eventID) "
                    + "bytes=\(data.count)"
            )
        } catch {
            state = .failed(error.localizedDescription)
            AppLog.telemetryError(
                "event=telemetry.send.failed event_id=\(event.eventID) "
                    + "type=\(String(describing: type(of: error))) "
                    + "detail=\(error.localizedDescription)"
            )
        }
    }

    private func connectionLoop() async {
        var retryIndex = 0
        while !Task.isCancelled, let endpoint {
            let request = Self.makeHandshakeRequest(
                endpoint: endpoint,
                requestContext: requestBuilder.context
            )
            let socket = session.webSocketTask(with: request)
            task = socket
            socket.resume()
            state = .connected
            AppLog.telemetryInfo(
                "event=telemetry.socket.connected endpoint=\(endpoint.path) "
                    + "attempt=\(retryIndex) pending=\(outbox.count)"
            )
            for event in outbox.values {
                await transmit(event)
            }
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    let data: Data
                    switch message {
                    case let .data(value): data = value
                    case let .string(value): data = Data(value.utf8)
                    @unknown default: continue
                    }
                    if
                        let object = try JSONSerialization.jsonObject(with: data)
                            as? [String: Any],
                        object["type"] as? String == "telemetry.ack",
                        let eventID = object["event_id"] as? String
                    {
                        outbox[eventID] = nil
                        AppLog.telemetryDebug(
                            "event=telemetry.ack.received event_id=\(eventID) "
                                + "pending=\(outbox.count)"
                        )
                    }
                    retryIndex = 0
                }
            } catch {
                guard !Task.isCancelled, self.endpoint != nil else { return }
                state = .failed(error.localizedDescription)
                AppLog.telemetryError(
                    "event=telemetry.socket.failed endpoint=\(endpoint.path) "
                        + "attempt=\(retryIndex) "
                        + "type=\(String(describing: type(of: error))) "
                        + "detail=\(error.localizedDescription)"
                )
                socket.cancel(with: .goingAway, reason: nil)
                task = nil
                let delays: [Duration] = [
                    .milliseconds(500), .seconds(1), .seconds(2),
                    .seconds(4), .seconds(5),
                ]
                let delay = delays[min(retryIndex, delays.count - 1)]
                retryIndex = min(retryIndex + 1, delays.count - 1)
                try? await Task.sleep(for: delay)
            }
        }
    }

    nonisolated static func makeHandshakeRequest(
        endpoint: URL,
        requestContext: BetaRequestContext
    ) -> URLRequest {
        AuthenticatedRequestBuilder(context: requestContext)
            .authenticated(URLRequest(url: endpoint))
    }
}
