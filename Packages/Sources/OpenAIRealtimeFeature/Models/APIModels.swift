import Foundation

struct HealthView: Codable, Sendable {
    let status: String
    let model: String
    let database: String
    let apiKeyConfigured: Bool

    enum CodingKeys: String, CodingKey {
        case status, model, database
        case apiKeyConfigured = "api_key_configured"
    }
}

struct SessionView: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let status: String
    let activeMode: String
    let stateVersion: Int
    let agentProfileID: String
    let nextItemPosition: Int
    let lastSequence: Int
    let captureStatus: String
    let failureCode: String?
    let failureDetail: String?
    let createdAt: Date
    let updatedAt: Date
    let closedAt: Date?
    let activeRealtimeSessionID: String?
    let activeTurnID: String?

    enum CodingKeys: String, CodingKey {
        case id, status
        case activeMode = "active_mode"
        case stateVersion = "state_version"
        case agentProfileID = "agent_profile_id"
        case nextItemPosition = "next_item_position"
        case lastSequence = "last_sequence"
        case captureStatus = "capture_status"
        case failureCode = "failure_code"
        case failureDetail = "failure_detail"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case closedAt = "closed_at"
        case activeRealtimeSessionID = "active_realtime_session_id"
        case activeTurnID = "active_turn_id"
    }
}

struct TurnView: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let sessionID: String
    let clientTurnID: String
    let mode: String
    let status: String
    let outputText: String
    let failureCode: String?
    let failureDetail: String?
    let createdAt: Date
    let updatedAt: Date
    let completedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, mode, status
        case sessionID = "session_id"
        case clientTurnID = "client_turn_id"
        case outputText = "output_text"
        case failureCode = "failure_code"
        case failureDetail = "failure_detail"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case completedAt = "completed_at"
    }

    var isTerminal: Bool {
        ["completed", "interrupted", "cancelled", "failed"].contains(status)
    }
}

struct RealtimeSessionView: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let sessionID: String
    let status: String
    let hydrationThroughPosition: Int
    let failureCode: String?
    let failureDetail: String?
    let createdAt: Date
    let readyAt: Date?
    let closedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, status
        case sessionID = "session_id"
        case hydrationThroughPosition = "hydration_through_position"
        case failureCode = "failure_code"
        case failureDetail = "failure_detail"
        case createdAt = "created_at"
        case readyAt = "ready_at"
        case closedAt = "closed_at"
    }
}

struct ConversationItemView: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let sessionID: String
    let turnID: String?
    let modelRunID: String?
    let position: Int
    let kind: String
    let role: String?
    let status: String
    let sourceMode: String
    let content: [[String: JSONValue]]
    let portableText: String?
    let provenance: [String: JSONValue]
    let createdAt: Date
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, position, kind, role, status, content, provenance
        case sessionID = "session_id"
        case turnID = "turn_id"
        case modelRunID = "model_run_id"
        case sourceMode = "source_mode"
        case portableText = "portable_text"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct ArtifactUploadView: Codable, Sendable {
    let artifactID: String
    let kind: String
    let mimeType: String
    let bytes: Int
    let sha256: String
    let metadata: [String: JSONValue]
    let sessionSequence: Int

    enum CodingKeys: String, CodingKey {
        case kind, bytes, sha256, metadata
        case artifactID = "artifact_id"
        case mimeType = "mime_type"
        case sessionSequence = "session_sequence"
    }
}

enum TurnContentPart: Encodable, Hashable, Sendable {
    case text(String)
    case image(artifactID: String, detail: String)
    case audio(artifactID: String)

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .text(text):
            try container.encode("input_text", forKey: .type)
            try container.encode(text, forKey: .text)
        case let .image(artifactID, detail):
            try container.encode("input_image", forKey: .type)
            try container.encode(artifactID, forKey: .artifactID)
            try container.encode(detail, forKey: .detail)
        case let .audio(artifactID):
            try container.encode("input_audio", forKey: .type)
            try container.encode(artifactID, forKey: .artifactID)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, text, detail
        case artifactID = "artifact_id"
    }
}

struct TurnCreateRequest: Encodable, Sendable {
    let clientTurnID: String
    let content: [TurnContentPart]

    enum CodingKeys: String, CodingKey {
        case clientTurnID = "client_turn_id"
        case content
    }
}

struct SSEEvent: Equatable, Sendable {
    let id: Int?
    let type: String
    let data: String
}

struct SemanticEventEnvelope: Codable, Sendable {
    let sequence: Int
    let type: String
    let payload: [String: JSONValue]
    let turnID: String?
    let modelRunID: String?
    let conversationItemID: String?

    enum CodingKeys: String, CodingKey {
        case sequence, type, payload
        case turnID = "turn_id"
        case modelRunID = "model_run_id"
        case conversationItemID = "conversation_item_id"
    }
}

struct RealtimeSDPAnswer: Sendable {
    let sdp: String
    let runtimeID: String
}

struct TelemetryEnvelope: Codable, Identifiable, Sendable {
    let schemaVersion = 1
    let eventID: String
    let clientSeq: Int
    let recordedAt: Date
    let type: String
    let providerEventID: String?
    let providerItemID: String?
    let providerResponseID: String?
    let payload: [String: JSONValue]

    var id: String { eventID }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case eventID = "event_id"
        case clientSeq = "client_seq"
        case recordedAt = "recorded_at"
        case type
        case providerEventID = "provider_event_id"
        case providerItemID = "provider_item_id"
        case providerResponseID = "provider_response_id"
        case payload
    }
}

extension JSONDecoder {
    static var backend: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [
                .withInternetDateTime, .withFractionalSeconds,
            ]
            if let date = fractional.date(from: value) { return date }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: value) { return date }
            for format in [
                "yyyy-MM-dd'T'HH:mm:ss.SSSSSS",
                "yyyy-MM-dd'T'HH:mm:ss.SSS",
                "yyyy-MM-dd'T'HH:mm:ss",
            ] {
                let backend = DateFormatter()
                backend.locale = Locale(identifier: "en_US_POSIX")
                backend.calendar = Calendar(identifier: .iso8601)
                backend.timeZone = TimeZone(secondsFromGMT: 0)
                backend.dateFormat = format
                if let date = backend.date(from: value) { return date }
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(value)"
            )
        }
        return decoder
    }
}

extension JSONEncoder {
    static var backend: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
