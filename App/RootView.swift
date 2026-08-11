import CustomPipelineFeature
import OpenAIRealtimeFeature
import SharedBetaCore
import SwiftUI

struct RootView: View {
    let environment: AppEnvironment
    @State private var selectedEngine: EngineKind?
    @State private var configurationError: String?
    #if DEBUG
    @State private var showsSettings = false
    #endif

    var body: some View {
        Group {
            switch selectedEngine {
            case .openAIRealtime:
                feature(.openAIRealtime)
            case .customPipeline:
                feature(.customPipeline)
            case nil:
                EnginePickerView(onSelect: { select($0) }, onSettings: showSettings)
                    #if DEBUG
                    .sheet(isPresented: $showsSettings) {
                        DebugSettingsView(environment: environment)
                    }
                    #endif
            }
        }
        .alert("Configuration error", isPresented: Binding(
            get: { configurationError != nil },
            set: { if !$0 { configurationError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(configurationError ?? "")
        }
    }

    @ViewBuilder
    private func feature(_ kind: EngineKind) -> some View {
        if let configuration = try? environment.configuration(for: kind) {
            switch kind {
            case .openAIRealtime:
                OpenAIRealtimeFeatureView(configuration: configuration) {
                    selectedEngine = nil
                }
            case .customPipeline:
                CustomPipelineFeatureView(configuration: configuration) {
                    selectedEngine = nil
                }
            }
        } else {
            ContentUnavailableView(
                "Invalid backend URL",
                systemImage: "network.slash",
                description: Text("Return to the engine picker and update Debug Settings.")
            )
        }
    }

    private func select(_ kind: EngineKind) {
        do {
            _ = try environment.configuration(for: kind)
            selectedEngine = kind
        } catch {
            configurationError = error.localizedDescription
        }
    }

    private func showSettings() {
        #if DEBUG
        showsSettings = true
        #endif
    }
}

private struct EnginePickerView: View {
    let onSelect: (EngineKind) -> Void
    let onSettings: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Choose the voice engine you want to test. Histories remain separate between engines.")
                        .foregroundStyle(.secondary)
                    engineCard(
                        kind: .openAIRealtime,
                        subtitle: "Responses + OpenAI Realtime WebRTC",
                        icon: "bolt.horizontal.circle.fill",
                        tint: .blue
                    )
                    engineCard(
                        kind: .customPipeline,
                        subtitle: "OpenRouter + ElevenLabs, WebSocket voice",
                        icon: "waveform.badge.mic",
                        tint: .purple
                    )
                }
                .padding()
            }
            .navigationTitle("Boss Voice Lab")
            #if DEBUG
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gear", action: onSettings)
                }
            }
            #endif
        }
    }

    private func engineCard(
        kind: EngineKind,
        subtitle: String,
        icon: String,
        tint: Color
    ) -> some View {
        Button { onSelect(kind) } label: {
            HStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: 34))
                    .foregroundStyle(tint)
                    .frame(width: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text(kind.title).font(.headline)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(18)
            .background(.regularMaterial, in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}

#if DEBUG
private struct DebugSettingsView: View {
    let environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var realtimeURL: String
    @State private var pipelineURL: String
    @State private var errorMessage: String?

    init(environment: AppEnvironment) {
        self.environment = environment
        _realtimeURL = State(initialValue: environment.resolvedURLText(for: .openAIRealtime))
        _pipelineURL = State(initialValue: environment.resolvedURLText(for: .customPipeline))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("OpenAI Realtime") {
                    TextField("http://127.0.0.1:8001", text: $realtimeURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                Section("Custom Pipeline") {
                    TextField("http://127.0.0.1:8002", text: $pipelineURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                Section {
                    Text("On a physical iPhone, replace 127.0.0.1 with your Mac's LAN IP.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Debug Backends")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try environment.saveDebugURLs(
                                realtime: realtimeURL,
                                pipeline: pipelineURL
                            )
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
            .alert("Invalid URL", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) { Button("OK", role: .cancel) {} } message: {
                Text(errorMessage ?? "")
            }
        }
    }
}
#endif
