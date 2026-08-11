import Foundation
import OSLog

enum AppLog {
    private static let lifecycle = Logger(
        subsystem: "com.realtimeharness",
        category: "lifecycle"
    )
    private static let network = Logger(
        subsystem: "com.realtimeharness",
        category: "network"
    )
    private static let realtime = Logger(
        subsystem: "com.realtimeharness",
        category: "realtime"
    )
    private static let telemetry = Logger(
        subsystem: "com.realtimeharness",
        category: "telemetry"
    )

    nonisolated static func lifecycleInfo(_ message: String) {
        lifecycle.info("\(message, privacy: .public)")
    }

    nonisolated static func networkInfo(_ message: String) {
        network.info("\(message, privacy: .public)")
    }

    nonisolated static func networkError(_ message: String) {
        network.error("\(message, privacy: .public)")
    }

    nonisolated static func realtimeInfo(_ message: String) {
        realtime.info("\(message, privacy: .public)")
    }

    nonisolated static func realtimeDebug(_ message: String) {
        realtime.debug("\(message, privacy: .public)")
    }

    nonisolated static func realtimeError(_ message: String) {
        realtime.error("\(message, privacy: .public)")
    }

    nonisolated static func telemetryInfo(_ message: String) {
        telemetry.info("\(message, privacy: .public)")
    }

    nonisolated static func telemetryDebug(_ message: String) {
        telemetry.debug("\(message, privacy: .public)")
    }

    nonisolated static func telemetryError(_ message: String) {
        telemetry.error("\(message, privacy: .public)")
    }
}
