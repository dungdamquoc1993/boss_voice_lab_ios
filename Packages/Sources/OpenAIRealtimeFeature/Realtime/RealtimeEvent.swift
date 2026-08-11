import Foundation

struct RealtimeEvent: Identifiable, Hashable, Sendable {
    let id: String
    let type: String
    let raw: [String: JSONValue]

    var responseID: String? {
        raw.string("response_id")
            ?? {
                guard case let .object(response)? = raw["response"] else { return nil }
                return response.string("id")
            }()
    }

    var itemID: String? {
        raw.string("item_id")
            ?? {
                guard case let .object(item)? = raw["item"] else { return nil }
                return item.string("id")
            }()
    }

    var transcriptDelta: String? {
        raw.string("delta")
    }

    static func decode(_ data: Data) throws -> RealtimeEvent {
        let raw = try JSONDecoder.backend.decode(
            [String: JSONValue].self, from: data
        )
        let type = raw.string("type") ?? "unknown"
        return RealtimeEvent(
            id: raw.string("event_id") ?? UUID().uuidString,
            type: type,
            raw: raw
        )
    }
}

struct PlaybackTracker: Sendable {
    private(set) var responseID: String?
    private(set) var itemID: String?
    private(set) var startedAt: ContinuousClock.Instant?
    private let clock = ContinuousClock()

    mutating func observe(_ event: RealtimeEvent) {
        switch event.type {
        case "response.output_item.added", "response.output_item.done":
            responseID = event.responseID ?? responseID
            itemID = event.itemID ?? itemID
        case "output_audio_buffer.started":
            responseID = event.responseID ?? responseID
            startedAt = clock.now
        case "output_audio_buffer.stopped", "output_audio_buffer.cleared":
            startedAt = nil
        default:
            break
        }
    }

    var playedMilliseconds: Int? {
        guard let startedAt else { return nil }
        let duration = startedAt.duration(to: clock.now)
        return max(0, Int(duration.components.seconds * 1_000)
            + Int(duration.components.attoseconds / 1_000_000_000_000_000))
    }

    var isPlaying: Bool { startedAt != nil }
}
