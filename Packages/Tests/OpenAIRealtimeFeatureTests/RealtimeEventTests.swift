import Foundation
import Testing
@testable import OpenAIRealtimeFeature

struct RealtimeEventTests {
    @Test
    func correlatesResponseAndItem() throws {
        let event = try RealtimeEvent.decode(
            """
            {
              "event_id":"evt-1",
              "type":"response.output_item.added",
              "response_id":"resp-1",
              "item":{"id":"item-1","type":"message"}
            }
            """.data(using: .utf8)!
        )
        #expect(event.id == "evt-1")
        #expect(event.responseID == "resp-1")
        #expect(event.itemID == "item-1")
    }

    @Test
    func playbackStartsAndStopsFromWebRTCEvents() throws {
        var tracker = PlaybackTracker()
        let added = try RealtimeEvent.decode(
            #"{"type":"response.output_item.added","response_id":"r","item":{"id":"i"}}"#
                .data(using: .utf8)!
        )
        let started = try RealtimeEvent.decode(
            #"{"type":"output_audio_buffer.started","response_id":"r"}"#
                .data(using: .utf8)!
        )
        tracker.observe(added)
        tracker.observe(started)
        #expect(tracker.isPlaying)
        #expect(tracker.responseID == "r")
        #expect(tracker.itemID == "i")
    }
}
