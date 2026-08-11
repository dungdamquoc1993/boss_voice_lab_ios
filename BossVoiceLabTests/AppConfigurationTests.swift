import XCTest
@testable import BossVoiceLab
import SharedBetaCore

final class AppConfigurationTests: XCTestCase {
    func testDebugDefaultsAndOverridesStayPerEngine() throws {
        let suite = "BossVoiceLabTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let environment = try AppEnvironment.load(
            info: [
                "RealtimeBackendURL": "http://127.0.0.1:8001",
                "PipelineBackendURL": "http://127.0.0.1:8002",
                "BetaAPIToken": "beta-token",
            ],
            installationIDProvider: StubInstallationIDProvider()
        )
        XCTAssertEqual(
            environment.resolvedURLText(for: .openAIRealtime, defaults: defaults),
            "http://127.0.0.1:8001"
        )
        try environment.saveDebugURLs(
            realtime: "http://192.168.1.5:8001",
            pipeline: "https://voice.example.test",
            defaults: defaults
        )
        XCTAssertEqual(
            try environment.configuration(for: .openAIRealtime, defaults: defaults).baseURL.host,
            "192.168.1.5"
        )
        XCTAssertEqual(
            try environment.configuration(for: .customPipeline, defaults: defaults).baseURL.host,
            "voice.example.test"
        )
    }

    func testBuildTokenIsNotPartOfConfigurationDescription() throws {
        let environment = try AppEnvironment.load(
            info: [
                "RealtimeBackendURL": "https://realtime.example.test",
                "PipelineBackendURL": "https://voice.example.test",
                "BetaAPIToken": "do-not-log-this-token",
            ],
            installationIDProvider: StubInstallationIDProvider()
        )
        XCTAssertFalse(String(describing: environment).contains("do-not-log-this-token"))
    }

    func testReleasePolicyIgnoresStoredDebugOverrides() throws {
        let suite = "BossVoiceLabTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("http://192.168.1.9:8001", forKey: AppEnvironment.realtimeOverrideKey)

        let environment = try AppEnvironment.load(
            info: [
                "RealtimeBackendURL": "https://realtime.example.test",
                "PipelineBackendURL": "https://pipeline.example.test",
                "BetaAPIToken": "",
            ],
            installationIDProvider: StubInstallationIDProvider()
        )

        XCTAssertEqual(
            environment.resolvedURLText(
                for: .openAIRealtime,
                defaults: defaults,
                permitsDebugOverrides: false
            ),
            "https://realtime.example.test"
        )
    }
}

private struct StubInstallationIDProvider: InstallationIDProviding {
    func installationID() -> String {
        "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    }
}
