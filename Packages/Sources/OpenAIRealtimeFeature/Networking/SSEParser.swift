import Foundation

struct SSEParser: Sendable {
    private(set) var id: Int?
    private(set) var event = "message"
    private(set) var dataLines: [String] = []

    mutating func consume(line: String) -> SSEEvent? {
        if line.isEmpty {
            guard !dataLines.isEmpty else {
                reset()
                return nil
            }
            let result = SSEEvent(
                id: id,
                type: event,
                data: dataLines.joined(separator: "\n")
            )
            reset()
            return result
        }
        if line.hasPrefix(":") { return nil }
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = String(parts[0])
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "id": id = Int(value)
        case "event": event = value
        case "data": dataLines.append(value)
        default: break
        }
        return nil
    }

    private mutating func reset() {
        id = nil
        event = "message"
        dataLines = []
    }
}
