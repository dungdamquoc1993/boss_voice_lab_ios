import Foundation
import SharedBetaCore

struct BackendAPIClient: Sendable {
    let baseURL: URL
    private let session: URLSession
    private let requestBuilder: AuthenticatedRequestBuilder
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(
        baseURL: URL,
        requestContext: BetaRequestContext,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        requestBuilder = AuthenticatedRequestBuilder(context: requestContext)
        self.session = session
    }

    func listSessions() async throws -> [SessionDTO] {
        try await request(path: "/v1/sessions", method: "GET", body: Optional<Data>.none)
    }

    func createSession() async throws -> SessionDTO {
        let body = try encoder.encode(["idempotency_key": UUID().uuidString])
        return try await request(path: "/v1/sessions", method: "POST", body: body)
    }

    func history(sessionID: String) async throws -> HistoryDTO {
        try await request(path: "/v1/sessions/\(sessionID)/history", method: "GET", body: Optional<Data>.none)
    }

    func mintVoiceToken(sessionID: String) async throws -> VoiceTokenDTO {
        try await request(
            path: "/v1/sessions/\(sessionID)/voice/token",
            method: "POST",
            body: Optional<Data>.none
        )
    }

    func submitText(sessionID: String, text: String) async throws -> TurnDTO {
        let body = try encoder.encode(["client_turn_id": UUID().uuidString, "text": text])
        return try await request(path: "/v1/sessions/\(sessionID)/turns", method: "POST", body: body)
    }

    func turnEvents(sessionID: String, turnID: String, after: Int? = nil) -> AsyncThrowingStream<RuntimeEnvelope, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: endpoint("/v1/sessions/\(sessionID)/turns/\(turnID)/events"))
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let after { request.setValue(String(after), forHTTPHeaderField: "Last-Event-ID") }
                    request = requestBuilder.authenticated(request)
                    let (bytes, response) = try await session.bytes(for: request)
                    try Self.validate(response: response, data: Data())
                    var parser = SSEParser()
                    var lineBytes = Data()
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        if byte == 0x0A {
                            if lineBytes.last == 0x0D { lineBytes.removeLast() }
                            let line = String(decoding: lineBytes, as: UTF8.self)
                            lineBytes.removeAll(keepingCapacity: true)
                            if let event = parser.consume(line: line),
                               let data = event.data.data(using: .utf8) {
                                continuation.yield(try decoder.decode(RuntimeEnvelope.self, from: data))
                            }
                        } else {
                            lineBytes.append(byte)
                        }
                    }
                    if !lineBytes.isEmpty {
                        _ = parser.consume(line: String(decoding: lineBytes, as: UTF8.self))
                    }
                    if let event = parser.consume(line: ""),
                       let data = event.data.data(using: .utf8) {
                        continuation.yield(try decoder.decode(RuntimeEnvelope.self, from: data))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func request<Response: Decodable>(path: String, method: String, body: Data?) async throws -> Response {
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request = requestBuilder.authenticated(request)
        let (data, response) = try await session.data(for: request)
        try Self.validate(response: response, data: data)
        return try decoder.decode(Response.self, from: data)
    }

    private func endpoint(_ path: String) -> URL {
        baseURL.appending(path: path)
    }

    private static func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(http.statusCode, String(decoding: data, as: UTF8.self))
        }
    }
}
