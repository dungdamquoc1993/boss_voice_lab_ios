import SwiftUI

@main
struct BossVoiceLabApp: App {
    private let environment: AppEnvironment?
    private let startupError: String?

    init() {
        do {
            environment = try AppEnvironment.load()
            startupError = nil
        } catch {
            environment = nil
            startupError = error.localizedDescription
        }
    }

    var body: some Scene {
        WindowGroup {
            if let environment {
                RootView(environment: environment)
            } else {
                ContentUnavailableView(
                    "Configuration unavailable",
                    systemImage: "gear.badge.xmark",
                    description: Text(startupError ?? "Boss Voice Lab could not start.")
                )
            }
        }
    }
}
