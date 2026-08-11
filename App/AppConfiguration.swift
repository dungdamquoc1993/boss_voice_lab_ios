import Foundation
import SharedBetaCore

enum AppConfigurationError: LocalizedError, Equatable {
    case missingBuildSetting(String)

    var errorDescription: String? {
        switch self {
        case let .missingBuildSetting(key): "Missing build setting: \(key)."
        }
    }
}

struct AppEnvironment: Sendable, CustomStringConvertible {
    static let realtimeOverrideKey = "debug.realtimeBackendURL"
    static let pipelineOverrideKey = "debug.pipelineBackendURL"

    let requestContext: BetaRequestContext
    let realtimeBuildURL: String
    let pipelineBuildURL: String
    let allowsInsecureHTTP: Bool

    static let permitsDebugOverrides: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    var description: String {
        "AppEnvironment(realtime: \(realtimeBuildURL), pipeline: \(pipelineBuildURL), insecureHTTP: \(allowsInsecureHTTP))"
    }

    static func load(
        info: [String: Any] = Bundle.main.infoDictionary ?? [:],
        installationIDProvider: any InstallationIDProviding = DeviceInstallationID()
    ) throws -> AppEnvironment {
        let realtime = try requiredString("RealtimeBackendURL", in: info)
        let pipeline = try requiredString("PipelineBackendURL", in: info)
        let token = (info["BetaAPIToken"] as? String) ?? ""
        let installationID = try installationIDProvider.installationID()
        let context = try BetaRequestContext(
            credentials: BetaCredentials(token: token),
            installationID: installationID
        )
        #if DEBUG
        let allowsInsecureHTTP = true
        #else
        let allowsInsecureHTTP = false
        #endif
        return AppEnvironment(
            requestContext: context,
            realtimeBuildURL: realtime,
            pipelineBuildURL: pipeline,
            allowsInsecureHTTP: allowsInsecureHTTP
        )
    }

    func resolvedURLText(
        for kind: EngineKind,
        defaults: UserDefaults = .standard,
        permitsDebugOverrides: Bool = Self.permitsDebugOverrides
    ) -> String {
        if permitsDebugOverrides {
            let key = kind == .openAIRealtime
                ? Self.realtimeOverrideKey : Self.pipelineOverrideKey
            if let override = defaults.string(forKey: key), !override.isEmpty {
                return override
            }
        }
        return kind == .openAIRealtime ? realtimeBuildURL : pipelineBuildURL
    }

    func configuration(
        for kind: EngineKind,
        defaults: UserDefaults = .standard,
        permitsDebugOverrides: Bool = Self.permitsDebugOverrides
    ) throws -> EngineConfiguration {
        let value = resolvedURLText(
            for: kind,
            defaults: defaults,
            permitsDebugOverrides: permitsDebugOverrides
        )
        guard let url = URL(string: value) else { throw BetaCoreError.invalidBackendURL }
        return try EngineConfiguration(
            kind: kind,
            baseURL: url,
            requestContext: requestContext,
            allowsInsecureHTTP: allowsInsecureHTTP
        )
    }

    #if DEBUG
    func saveDebugURLs(
        realtime: String,
        pipeline: String,
        defaults: UserDefaults = .standard
    ) throws {
        try validateDebugURL(realtime, kind: .openAIRealtime)
        try validateDebugURL(pipeline, kind: .customPipeline)
        defaults.set(realtime, forKey: Self.realtimeOverrideKey)
        defaults.set(pipeline, forKey: Self.pipelineOverrideKey)
    }

    private func validateDebugURL(_ value: String, kind: EngineKind) throws {
        guard let url = URL(string: value) else { throw BetaCoreError.invalidBackendURL }
        _ = try EngineConfiguration(
            kind: kind,
            baseURL: url,
            requestContext: requestContext,
            allowsInsecureHTTP: true
        )
    }
    #endif

    private static func requiredString(_ key: String, in info: [String: Any]) throws -> String {
        guard let value = info[key] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppConfigurationError.missingBuildSetting(key)
        }
        return value
    }
}
