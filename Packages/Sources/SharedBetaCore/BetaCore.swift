import Foundation

public enum EngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case openAIRealtime = "openai_realtime"
    case customPipeline = "custom_pipeline"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openAIRealtime: "OpenAI Realtime"
        case .customPipeline: "Custom Voice Pipeline"
        }
    }
}

/// Keeps engine selection changes behind the feature's complete async cleanup.
public enum EngineExitSequencer {
    @MainActor
    public static func shutdownThenExit(
        shutdown: @MainActor () async -> Void,
        onExit: @MainActor () -> Void
    ) async {
        await shutdown()
        onExit()
    }
}

public struct BetaCredentials: Sendable, Equatable, CustomStringConvertible {
    public let token: String

    public init(token: String) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var authorizationValue: String? {
        token.isEmpty ? nil : "Bearer \(token)"
    }

    public var description: String { "BetaCredentials(token: <redacted>)" }
}

public struct BetaRequestContext: Sendable, Equatable {
    public let credentials: BetaCredentials
    public let installationID: String

    public init(credentials: BetaCredentials, installationID: String) throws {
        guard let uuid = UUID(uuidString: installationID) else {
            throw BetaCoreError.invalidInstallationID
        }
        self.credentials = credentials
        self.installationID = uuid.uuidString.lowercased()
    }
}

public struct EngineConfiguration: Sendable, Equatable {
    public let kind: EngineKind
    public let baseURL: URL
    public let requestContext: BetaRequestContext
    public let allowsInsecureHTTP: Bool

    public init(
        kind: EngineKind,
        baseURL: URL,
        requestContext: BetaRequestContext,
        allowsInsecureHTTP: Bool
    ) throws {
        guard let scheme = baseURL.scheme?.lowercased(), baseURL.host != nil else {
            throw BetaCoreError.invalidBackendURL
        }
        let validScheme = scheme == "https" || (allowsInsecureHTTP && scheme == "http")
        guard validScheme else { throw BetaCoreError.insecureBackendURL }
        self.kind = kind
        self.baseURL = baseURL
        self.requestContext = requestContext
        self.allowsInsecureHTTP = allowsInsecureHTTP
    }
}

public enum BetaCoreError: LocalizedError, Equatable {
    case invalidInstallationID
    case invalidBackendURL
    case insecureBackendURL
    case keychain(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidInstallationID: "Installation ID is not a UUID."
        case .invalidBackendURL: "Backend URL is invalid."
        case .insecureBackendURL: "This build requires an HTTPS backend URL."
        case let .keychain(status): "Keychain operation failed (\(status))."
        }
    }
}

public struct AuthenticatedRequestBuilder: Sendable {
    public let context: BetaRequestContext

    public init(context: BetaRequestContext) {
        self.context = context
    }

    public func authenticated(_ request: URLRequest, bearerToken: String? = nil) -> URLRequest {
        var result = request
        result.setValue(context.installationID, forHTTPHeaderField: "X-Client-Installation-ID")
        let explicit = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit, !explicit.isEmpty {
            result.setValue("Bearer \(explicit)", forHTTPHeaderField: "Authorization")
        } else if let authorization = context.credentials.authorizationValue {
            result.setValue(authorization, forHTTPHeaderField: "Authorization")
        } else {
            result.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return result
    }
}
