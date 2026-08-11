import Foundation
import XCTest
@testable import CustomPipelineFeature
import SharedBetaCore

@MainActor
final class CustomPipelineAuthenticationContractTests: XCTestCase {
    func testHTTPAndSSEUseSharedBetaHeaders() async throws {
        let context = try requestContext()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CustomAuthURLProtocol.self]
        let session = URLSession(configuration: configuration)
        CustomAuthURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer shared-beta")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "X-Client-Installation-ID"),
                "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
            )
            let body: String
            if request.url?.path == "/v1/sessions" {
                body = """
                {
                  "id":"session-1","status":"open","active_mode":"idle",
                  "state_version":1,"policy_snapshot":{},
                  "created_at":"2026-08-11T00:00:00Z","closed_at":null
                }
                """
            } else {
                body = ""
            }
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": request.url?.path == "/v1/sessions" ? "application/json" : "text/event-stream"]
                )!,
                Data(body.utf8)
            )
        }
        let client = BackendAPIClient(
            baseURL: URL(string: "https://voice.example.test")!,
            requestContext: context,
            session: session
        )
        _ = try await client.createSession()
        for try await _ in client.turnEvents(sessionID: "session-1", turnID: "turn-1") {}
    }

    func testWebSocketUsesScopedHeaderAndHasNoQueryToken() throws {
        let request = WebSocketVoiceTransport.makeHandshakeRequest(
            baseURL: URL(string: "https://voice.example.test")!,
            sessionID: "session-1",
            token: "scoped-token",
            requestContext: try requestContext()
        )
        XCTAssertEqual(request.url?.scheme, "wss")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-token")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "X-Client-Installation-ID"),
            "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        )
    }

    func testWebRTCOfferUsesScopedHeaderAndInstallation() throws {
        let request = try WebRTCVoiceTransport.makeOfferRequest(
            offerURL: URL(string: "https://voice.example.test/v1/sessions/session-1/voice/webrtc/offer")!,
            token: "scoped-token",
            requestContext: requestContext(),
            sdp: "v=0\r\n"
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer scoped-token")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "X-Client-Installation-ID"),
            "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        )
    }

    private func requestContext() throws -> BetaRequestContext {
        try BetaRequestContext(
            credentials: BetaCredentials(token: "shared-beta"),
            installationID: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
        )
    }
}

private final class CustomAuthURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler:
        (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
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
