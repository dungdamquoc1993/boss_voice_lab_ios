import Foundation
import SharedBetaCore

enum BackendAPIError: LocalizedError, Equatable {
    case invalidBaseURL
    case invalidResponse
    case http(status: Int, detail: String)
    case missingHeader(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL: "The backend URL is invalid."
        case .invalidResponse: "The backend returned an invalid response."
        case let .http(status, detail): "Backend \(status): \(detail)"
        case let .missingHeader(name): "Backend response is missing \(name)."
        }
    }

    var isRetryable: Bool {
        switch self {
        case let .http(status, _): status == 408 || status == 429 || status >= 500
        default: false
        }
    }
}

protocol BackendAPI: Sendable {
    func health() async throws -> HealthView
    func listSessions() async throws -> [SessionView]
    func createSession(profileID: String, idempotencyKey: String) async throws -> SessionView
    func session(id: String) async throws -> SessionView
    func items(sessionID: String, after position: Int) async throws -> [ConversationItemView]
    func turn(sessionID: String, turnID: String) async throws -> TurnView
    func createTurn(sessionID: String, request: TurnCreateRequest) async throws -> TurnView
    func cancelTurn(sessionID: String, turnID: String, key: String) async throws -> TurnView
    func uploadArtifact(
        sessionID: String,
        artifactID: String,
        kind: String,
        mimeType: String,
        filename: String,
        data: Data
    ) async throws -> ArtifactUploadView
    func sseEvents(
        sessionID: String,
        turnID: String,
        afterSequence: Int
    ) async throws -> AsyncThrowingStream<SSEEvent, Error>
    func createRealtime(
        sessionID: String,
        offerSDP: String,
        key: String
    ) async throws -> RealtimeSDPAnswer
    func closeRealtime(
        sessionID: String,
        runtimeID: String,
        key: String,
        reason: String
    ) async throws -> RealtimeSessionView
    func export(sessionID: String) async throws -> Data
}

actor BackendAPIClient: BackendAPI {
    private let baseURL: URL
    private let session: URLSession
    private let requestBuilder: AuthenticatedRequestBuilder

    init(
        baseURL: URL,
        requestContext: BetaRequestContext,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        requestBuilder = AuthenticatedRequestBuilder(context: requestContext)
        self.session = session
    }

    func health() async throws -> HealthView {
        try await json(path: "/health", method: "GET")
    }

    func listSessions() async throws -> [SessionView] {
        try await json(path: "/api/sessions", method: "GET")
    }

    func createSession(
        profileID: String,
        idempotencyKey: String
    ) async throws -> SessionView {
        try await json(
            path: "/api/sessions",
            method: "POST",
            body: ["agent_profile_id": profileID],
            idempotencyKey: idempotencyKey
        )
    }

    func session(id: String) async throws -> SessionView {
        try await json(path: "/api/sessions/\(id)", method: "GET")
    }

    func items(
        sessionID: String,
        after position: Int
    ) async throws -> [ConversationItemView] {
        try await json(
            path: "/api/sessions/\(sessionID)/items?after_position=\(position)&limit=10000",
            method: "GET"
        )
    }

    func turn(sessionID: String, turnID: String) async throws -> TurnView {
        try await json(
            path: "/api/sessions/\(sessionID)/turns/\(turnID)",
            method: "GET"
        )
    }

    func createTurn(
        sessionID: String,
        request: TurnCreateRequest
    ) async throws -> TurnView {
        try await json(
            path: "/api/sessions/\(sessionID)/turns",
            method: "POST",
            encodableBody: request,
            idempotencyKey: request.clientTurnID
        )
    }

    func cancelTurn(
        sessionID: String,
        turnID: String,
        key: String
    ) async throws -> TurnView {
        try await json(
            path: "/api/sessions/\(sessionID)/turns/\(turnID)/cancel",
            method: "POST",
            body: ["reason": "user_requested"],
            idempotencyKey: key
        )
    }

    func uploadArtifact(
        sessionID: String,
        artifactID: String,
        kind: String,
        mimeType: String,
        filename: String,
        data: Data
    ) async throws -> ArtifactUploadView {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.appendFormField("artifact_id", artifactID, boundary: boundary)
        body.appendFormField("kind", kind, boundary: boundary)
        body.appendFormField("metadata", "{}", boundary: boundary)
        body.appendFile(
            name: "file",
            filename: filename,
            mimeType: mimeType,
            data: data,
            boundary: boundary
        )
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = try makeRequest(
            path: "/api/sessions/\(sessionID)/artifacts",
            method: "POST"
        )
        request.setValue(
            "multipart/form-data; boundary=\(boundary)",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue(artifactID, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = body
        return try await execute(request)
    }

    func sseEvents(
        sessionID: String,
        turnID: String,
        afterSequence: Int
    ) async throws -> AsyncThrowingStream<SSEEvent, Error> {
        var request = try makeRequest(
            path: "/api/sessions/\(sessionID)/turns/\(turnID)/events",
            method: "GET"
        )
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if afterSequence > 0 {
            request.setValue(
                String(afterSequence), forHTTPHeaderField: "Last-Event-ID"
            )
        }
        let started = Date()
        AppLog.networkInfo(
            "event=http.sse.connecting method=GET path=\(request.url?.path ?? "") "
                + "cursor=\(afterSequence)"
        )
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            AppLog.networkError(
                "event=http.sse.transport_failed path=\(request.url?.path ?? "") "
                    + "duration_ms=\(Self.durationMS(since: started)) "
                    + "type=\(String(describing: type(of: error))) "
                    + "detail=\(error.localizedDescription)"
            )
            throw error
        }
        try validate(response: response, data: nil)
        let streamPath = request.url?.path ?? ""
        AppLog.networkInfo(
            "event=http.sse.connected path=\(streamPath) "
                + "duration_ms=\(Self.durationMS(since: started)) "
                + "request_id=\(Self.requestID(response) ?? "none")"
        )
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var parser = SSEParser()
                    for try await line in bytes.lines {
                        if let event = parser.consume(line: line) {
                            continuation.yield(event)
                        }
                    }
                    if let final = parser.consume(line: "") {
                        continuation.yield(final)
                    }
                    AppLog.networkInfo(
                        "event=http.sse.ended path=\(streamPath)"
                    )
                    continuation.finish()
                } catch {
                    AppLog.networkError(
                        "event=http.sse.failed path=\(streamPath) "
                            + "type=\(String(describing: type(of: error))) "
                            + "detail=\(error.localizedDescription)"
                    )
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func createRealtime(
        sessionID: String,
        offerSDP: String,
        key: String
    ) async throws -> RealtimeSDPAnswer {
        var request = try makeRequest(
            path: "/api/sessions/\(sessionID)/realtime-sessions",
            method: "POST"
        )
        request.timeoutInterval = 45
        request.setValue("application/sdp", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = Data(offerSDP.utf8)
        let (data, response) = try await performData(request)
        try validate(response: response, data: data)
        guard
            let http = response as? HTTPURLResponse,
            let runtimeID = http.value(
                forHTTPHeaderField: "X-Realtime-Session-Id"
            )
        else {
            throw BackendAPIError.missingHeader("X-Realtime-Session-Id")
        }
        return RealtimeSDPAnswer(
            sdp: String(decoding: data, as: UTF8.self),
            runtimeID: runtimeID
        )
    }

    func closeRealtime(
        sessionID: String,
        runtimeID: String,
        key: String,
        reason: String
    ) async throws -> RealtimeSessionView {
        var request = try makeRequest(
            path: "/api/sessions/\(sessionID)/realtime-sessions/\(runtimeID)/close",
            method: "POST"
        )
        // Reconciliation can include played-prefix transcription. Keep the
        // client timeout above the backend Responses/transcription timeout so
        // iOS does not retry while the first close still holds the mode lock.
        request.timeoutInterval = 180
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["reason": reason]
        )
        return try await execute(request)
    }

    func export(sessionID: String) async throws -> Data {
        let request = try makeRequest(
            path: "/api/sessions/\(sessionID)/export",
            method: "GET"
        )
        let (data, response) = try await performData(request)
        try validate(response: response, data: data)
        return data
    }

    private func json<Response: Decodable>(
        path: String,
        method: String,
        body: [String: String]? = nil,
        idempotencyKey: String? = nil
    ) async throws -> Response {
        var request = try makeRequest(path: path, method: method)
        if let idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await execute(request)
    }

    private func json<Response: Decodable, Body: Encodable>(
        path: String,
        method: String,
        encodableBody: Body,
        idempotencyKey: String? = nil
    ) async throws -> Response {
        var request = try makeRequest(path: path, method: method)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        request.httpBody = try JSONEncoder.backend.encode(encodableBody)
        return try await execute(request)
    }

    private func execute<Response: Decodable>(
        _ request: URLRequest
    ) async throws -> Response {
        let (data, response) = try await performData(request)
        try validate(response: response, data: data)
        do {
            return try JSONDecoder.backend.decode(Response.self, from: data)
        } catch {
            AppLog.networkError(
                "event=http.decode.failed method=\(request.httpMethod ?? "") "
                    + "path=\(request.url?.path ?? "") bytes=\(data.count) "
                    + "type=\(String(describing: type(of: error))) "
                    + "detail=\(error.localizedDescription)"
            )
            throw error
        }
    }

    private func performData(
        _ request: URLRequest
    ) async throws -> (Data, URLResponse) {
        let started = Date()
        AppLog.networkInfo(
            "event=http.request.started method=\(request.httpMethod ?? "") "
                + "path=\(request.url?.path ?? "") "
                + "body_bytes=\(request.httpBody?.count ?? 0)"
        )
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            let requestID = Self.requestID(response) ?? "none"
            AppLog.networkInfo(
                "event=http.request.completed method=\(request.httpMethod ?? "") "
                    + "path=\(request.url?.path ?? "") status=\(status) "
                    + "duration_ms=\(Self.durationMS(since: started)) "
                    + "response_bytes=\(data.count) request_id=\(requestID)"
            )
            return (data, response)
        } catch {
            AppLog.networkError(
                "event=http.request.transport_failed "
                    + "method=\(request.httpMethod ?? "") "
                    + "path=\(request.url?.path ?? "") "
                    + "duration_ms=\(Self.durationMS(since: started)) "
                    + "type=\(String(describing: type(of: error))) "
                    + "detail=\(error.localizedDescription)"
            )
            throw error
        }
    }

    private func makeRequest(path: String, method: String) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw BackendAPIError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return requestBuilder.authenticated(request)
    }

    private func validate(response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else {
            throw BackendAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            var detail = HTTPURLResponse.localizedString(
                forStatusCode: http.statusCode
            )
            if
                let data,
                let object = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any],
                let backendDetail = object["detail"]
            {
                detail = String(describing: backendDetail)
            }
            let requestID =
                http.value(forHTTPHeaderField: "X-Request-Id")
                ?? {
                    guard
                        let data,
                        let object = try? JSONSerialization.jsonObject(
                            with: data
                        ) as? [String: Any]
                    else { return nil }
                    return object["request_id"] as? String
                }()
            if let requestID {
                detail += " [request_id: \(requestID)]"
            }
            AppLog.networkError(
                "event=http.request.rejected status=\(http.statusCode) "
                    + "request_id=\(requestID ?? "none") detail=\(detail)"
            )
            throw BackendAPIError.http(status: http.statusCode, detail: detail)
        }
    }

    nonisolated private static func durationMS(since start: Date) -> Int {
        max(0, Int(Date().timeIntervalSince(start) * 1_000))
    }

    nonisolated private static func requestID(
        _ response: URLResponse
    ) -> String? {
        (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "X-Request-Id")
    }
}

private extension Data {
    mutating func appendFormField(
        _ name: String,
        _ value: String,
        boundary: String
    ) {
        append("--\(boundary)\r\n".data(using: .utf8)!)
        append(
            "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n"
                .data(using: .utf8)!
        )
        append("\(value)\r\n".data(using: .utf8)!)
    }

    mutating func appendFile(
        name: String,
        filename: String,
        mimeType: String,
        data: Data,
        boundary: String
    ) {
        append("--\(boundary)\r\n".data(using: .utf8)!)
        append(
            "Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n"
                .data(using: .utf8)!
        )
        append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        append(data)
        append("\r\n".data(using: .utf8)!)
    }
}
