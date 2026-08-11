import Foundation
import XCTest
@testable import SharedBetaCore

final class SharedBetaCoreTests: XCTestCase {
    @MainActor
    func testEngineExitWaitsForCleanupBeforeSelectionUpdate() async {
        var events: [String] = []

        await EngineExitSequencer.shutdownThenExit {
            events.append("cleanup-started")
            await Task.yield()
            events.append("cleanup-finished")
        } onExit: {
            events.append("selection-updated")
        }

        XCTAssertEqual(
            events,
            ["cleanup-started", "cleanup-finished", "selection-updated"]
        )
    }

    func testInstallationIDCreatesPersistsAndNormalizesUUID() throws {
        let storage = MemoryInstallationIDStorage()
        let provider = DeviceInstallationID(storage: storage)
        let first = try provider.installationID()
        let second = try provider.installationID()
        XCTAssertEqual(first, second)
        XCTAssertEqual(first, UUID(uuidString: first)?.uuidString.lowercased())
    }

    func testInstallationIDNormalizesExistingUppercaseUUID() throws {
        let storage = MemoryInstallationIDStorage(
            value: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
        )
        XCTAssertEqual(
            try DeviceInstallationID(storage: storage).installationID(),
            "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        )
    }

    func testRequestBuilderAddsBothBetaHeaders() throws {
        let context = try Self.context(token: "secret")
        let request = AuthenticatedRequestBuilder(context: context)
            .authenticated(URLRequest(url: URL(string: "https://example.test/v1/sessions")!))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "X-Client-Installation-ID"),
            "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        )
    }

    func testEmptySharedTokenOmitsAuthorizationButKeepsInstallation() throws {
        let request = AuthenticatedRequestBuilder(context: try Self.context(token: ""))
            .authenticated(URLRequest(url: URL(string: "http://127.0.0.1:8001/health")!))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Client-Installation-ID"))
    }

    func testScopedTokenOverridesSharedTokenWithoutEnteringURL() throws {
        let request = AuthenticatedRequestBuilder(context: try Self.context(token: "shared"))
            .authenticated(
                URLRequest(url: URL(string: "wss://voice.example.test/v1/voice/ws")!),
                bearerToken: "scoped"
            )
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer scoped")
        XCTAssertNil(request.url?.query)
    }

    func testReleaseStyleConfigurationRejectsHTTP() throws {
        XCTAssertThrowsError(try EngineConfiguration(
            kind: .openAIRealtime,
            baseURL: URL(string: "http://127.0.0.1:8001")!,
            requestContext: Self.context(token: "secret"),
            allowsInsecureHTTP: false
        ))
    }

    private static func context(token: String) throws -> BetaRequestContext {
        try BetaRequestContext(
            credentials: BetaCredentials(token: token),
            installationID: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
        )
    }
}

private final class MemoryInstallationIDStorage: InstallationIDStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    init(value: String? = nil) {
        self.value = value
    }

    func read() -> String? {
        lock.withLock { value }
    }

    func write(_ value: String) {
        lock.withLock { self.value = value }
    }
}
