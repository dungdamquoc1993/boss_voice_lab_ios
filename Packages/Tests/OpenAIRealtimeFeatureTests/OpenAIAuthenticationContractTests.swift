import Foundation
import XCTest
@testable import OpenAIRealtimeFeature
import SharedBetaCore

final class OpenAIAuthenticationContractTests: XCTestCase {
    func testTelemetryHandshakeUsesSharedBetaHeaders() throws {
        let request = TelemetryClient.makeHandshakeRequest(
            endpoint: URL(string: "wss://realtime.example.test/api/sessions/s1/realtime-sessions/r1/telemetry")!,
            requestContext: try requestContext()
        )
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer shared-beta")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "X-Client-Installation-ID"),
            "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        )
        XCTAssertNil(request.url?.query)
    }

    private func requestContext() throws -> BetaRequestContext {
        try BetaRequestContext(
            credentials: BetaCredentials(token: "shared-beta"),
            installationID: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
        )
    }
}
