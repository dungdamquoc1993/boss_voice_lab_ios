import Foundation

struct RetryPolicy: Sendable {
    let delays: [Duration]

    static let backend = RetryPolicy(
        delays: [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(5)]
    )

    func run<T: Sendable>(
        shouldRetry: @Sendable (Error) -> Bool,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        for attempt in 0...delays.count {
            do {
                return try await operation()
            } catch {
                lastError = error
                guard attempt < delays.count, shouldRetry(error) else { throw error }
                try await Task.sleep(for: delays[attempt])
            }
        }
        throw lastError ?? CancellationError()
    }
}
