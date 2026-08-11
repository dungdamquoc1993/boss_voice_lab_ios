import Foundation
import Testing
@testable import OpenAIRealtimeFeature

struct ContractTests {
    @Test
    func decodesSessionWithUnknownFields() throws {
        let json = """
        {
          "id":"session-1","status":"open","active_mode":"text",
          "state_version":4,"agent_profile_id":"default_voice_agent",
          "next_item_position":3,"last_sequence":9,"capture_status":"ok",
          "failure_code":null,"failure_detail":null,
          "created_at":"2026-07-29T01:00:00.123456",
          "updated_at":"2026-07-29T01:01:00","closed_at":null,
          "active_realtime_session_id":null,"active_turn_id":null,
          "future_field":{"safe":true}
        }
        """.data(using: .utf8)!
        let session = try JSONDecoder.backend.decode(SessionView.self, from: json)
        #expect(session.id == "session-1")
        #expect(session.nextItemPosition == 3)
    }

    @Test
    func turnContentUsesBackendWireKeys() throws {
        let body = TurnCreateRequest(
            clientTurnID: "turn-1",
            content: [
                .text("hello"),
                .image(artifactID: "image-1", detail: "auto"),
                .audio(artifactID: "audio-1"),
            ]
        )
        let data = try JSONEncoder.backend.encode(body)
        let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect(object["client_turn_id"] as? String == "turn-1")
        let content = object["content"] as! [[String: Any]]
        #expect(content[1]["artifact_id"] as? String == "image-1")
        #expect(content[2]["type"] as? String == "input_audio")
    }
}
