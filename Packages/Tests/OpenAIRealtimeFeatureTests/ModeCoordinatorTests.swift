import Testing
@testable import OpenAIRealtimeFeature

@MainActor
struct ModeCoordinatorTests {
    @Test
    func rejectsConcurrentMutation() throws {
        let coordinator = ModeCoordinator()
        try coordinator.beginTextSubmission()
        #expect(coordinator.state == .submittingText)
        #expect(throws: ModeCoordinator.Conflict.self) {
            try coordinator.beginRealtimeOpen()
        }
    }

    @Test
    func supportsCrossModeLifecycle() throws {
        let coordinator = ModeCoordinator()
        try coordinator.beginRealtimeOpen()
        coordinator.realtimeReady(runtimeID: "rt-1")
        #expect(coordinator.state == .realtimeReady(runtimeID: "rt-1"))
        coordinator.beginRealtimeClose()
        coordinator.beginReconciliation()
        coordinator.idle()
        #expect(coordinator.state == .idleText)
    }
}
