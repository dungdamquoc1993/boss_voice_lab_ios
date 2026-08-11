import SharedBetaCore
import SwiftUI

public struct CustomPipelineFeatureView: View {
    private let configuration: EngineConfiguration
    private let onExit: @MainActor () -> Void

    public init(
        configuration: EngineConfiguration,
        onExit: @escaping @MainActor () -> Void
    ) {
        self.configuration = configuration
        self.onExit = onExit
    }

    public var body: some View {
        CustomPipelineRoot(configuration: configuration, onExit: onExit)
    }
}

private struct CustomPipelineRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: AppStore
    @State private var isExiting = false

    let onExit: @MainActor () -> Void

    init(configuration: EngineConfiguration, onExit: @escaping @MainActor () -> Void) {
        _store = State(initialValue: AppStore(configuration: configuration))
        self.onExit = onExit
    }

    var body: some View {
        VStack(spacing: 0) {
            engineHeader
            Divider()
            NavigationStack {
                Group {
                    if store.selectedSession == nil {
                        SessionListView(store: store)
                    } else {
                        SessionWorkspaceView(store: store)
                    }
                }
                .navigationTitle("Voice Agent Lab")
                .toolbar {
                    if store.selectedSession != nil {
                        Button("Sessions") { Task { await store.leaveSession() } }
                    }
                }
            }
        }
        .task { await store.loadSessions() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Task { await store.appEnteredBackground() }
            }
        }
        .alert("Error", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) { Button("OK", role: .cancel) {} } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var engineHeader: some View {
        HStack {
            Button {
                guard !isExiting else { return }
                isExiting = true
                Task {
                    await EngineExitSequencer.shutdownThenExit(
                        shutdown: { await store.shutdown() },
                        onExit: onExit
                    )
                }
            } label: {
                Label("Engines", systemImage: "chevron.left")
            }
            .disabled(isExiting)
            Spacer()
            Label("Custom Pipeline", systemImage: "waveform.badge.mic")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.purple.opacity(0.14), in: .capsule)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

private struct SessionWorkspaceView: View {
    @Bindable var store: AppStore

    var body: some View {
        TabView {
            ConversationView(store: store).tabItem { Label("Text", systemImage: "text.bubble") }
            VoiceView(store: store).tabItem { Label("Voice", systemImage: "waveform") }
            DebugView(store: store).tabItem { Label("Debug", systemImage: "ladybug") }
        }
    }
}
