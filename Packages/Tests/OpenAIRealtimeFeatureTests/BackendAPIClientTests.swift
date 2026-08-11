import Foundation
import Testing
@testable import OpenAIRealtimeFeature
import SharedBetaCore

@Suite(.serialized)
struct BackendAPIClientTests {
    @Test
    func multipartUsesStableArtifactIdentity() async throws {
        let session = makeSession { request in
            Self.expectBetaHeaders(request)
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "image-1")
            #expect(request.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)
            let body = String(decoding: Self.bodyData(request), as: UTF8.self)
            #expect(body.contains("name=\"artifact_id\""))
            #expect(body.contains("image-1"))
            #expect(body.contains("filename=\"image-1.jpg\""))
            return Self.response(
                request,
                status: 201,
                body: """
                {
                  "artifact_id":"image-1","kind":"user_input_image",
                  "mime_type":"image/jpeg","bytes":3,"sha256":"abc",
                  "metadata":{},"session_sequence":4
                }
                """
            )
        }
        let client = BackendAPIClient(
            baseURL: URL(string: "http://backend.test:8000")!,
            requestContext: try Self.requestContext(),
            session: session
        )
        let artifact = try await client.uploadArtifact(
            sessionID: "session-1",
            artifactID: "image-1",
            kind: "user_input_image",
            mimeType: "image/jpeg",
            filename: "image-1.jpg",
            data: Data([1, 2, 3])
        )
        #expect(artifact.artifactID == "image-1")
    }

    @Test
    func turnHeaderMatchesClientTurnID() async throws {
        let session = makeSession { request in
            Self.expectBetaHeaders(request)
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "turn-1")
            return Self.response(
                request,
                status: 202,
                body: """
                {
                  "id":"server-turn","session_id":"session-1",
                  "client_turn_id":"turn-1","mode":"text",
                  "status":"preparing","output_text":"",
                  "failure_code":null,"failure_detail":null,
                  "created_at":"2026-07-29T01:00:00.123456Z",
                  "updated_at":"2026-07-29T01:00:00Z","completed_at":null
                }
                """
            )
        }
        let client = BackendAPIClient(
            baseURL: URL(string: "http://backend.test:8000")!,
            requestContext: try Self.requestContext(),
            session: session
        )
        let turn = try await client.createTurn(
            sessionID: "session-1",
            request: TurnCreateRequest(
                clientTurnID: "turn-1", content: [.text("hello")]
            )
        )
        #expect(turn.clientTurnID == "turn-1")
    }

    @Test
    func realtimePostsRawSDPAndReadsLocalRuntimeHeader() async throws {
        let session = makeSession { request in
            Self.expectBetaHeaders(request)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/sdp")
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "rt-key")
            #expect(String(decoding: Self.bodyData(request), as: UTF8.self) == "v=0\r\n")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "application/sdp",
                    "X-Realtime-Session-Id": "local-runtime-1",
                ]
            )!
            return (response, Data("v=0\r\na=answer\r\n".utf8))
        }
        let client = BackendAPIClient(
            baseURL: URL(string: "http://backend.test:8000")!,
            requestContext: try Self.requestContext(),
            session: session
        )
        let answer = try await client.createRealtime(
            sessionID: "session-1",
            offerSDP: "v=0\r\n",
            key: "rt-key"
        )
        #expect(answer.runtimeID == "local-runtime-1")
        #expect(answer.sdp.contains("a=answer"))
    }

    private func makeSession(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        MockURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func response(
        _ request: URLRequest,
        status: Int,
        body: String
    ) -> (HTTPURLResponse, Data) {
        (
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!,
            Data(body.utf8)
        )
    }

    private static func requestContext() throws -> BetaRequestContext {
        try BetaRequestContext(
            credentials: BetaCredentials(token: "beta-test-token"),
            installationID: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
        )
    }

    private static func expectBetaHeaders(_ request: URLRequest) {
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer beta-test-token")
        #expect(
            request.value(forHTTPHeaderField: "X-Client-Installation-ID")
                == "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        )
    }

    private static func bodyData(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler:
        (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        do {
            guard let handler = Self.handler else {
                throw URLError(.badServerResponse)
            }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
