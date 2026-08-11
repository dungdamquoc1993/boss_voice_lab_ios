import SwiftUI

struct BackendSetupView: View {
    @Bindable var store: AppStore
    @State private var value = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Backend") {
                    #if DEBUG
                    TextField(
                        "http://127.0.0.1:8001",
                        text: $value
                    )
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    Button {
                        Task { await store.connect(to: value) }
                    } label: {
                        if store.isLoading {
                            ProgressView()
                        } else {
                            Label("Connect", systemImage: "network")
                        }
                    }
                    .disabled(value.isEmpty || store.isLoading)
                    #else
                    LabeledContent("URL", value: store.backendURLText)
                    Button {
                        Task { await store.reconnectSavedBackend() }
                    } label: {
                        if store.isLoading {
                            ProgressView()
                        } else {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(store.isLoading)
                    #endif
                }

                Section {
                    Group {
                    #if DEBUG
                        Text(
                            "Run the backend with REALTIME_HOST=0.0.0.0 and use "
                                + "the Mac's LAN IP. The iPhone and Mac must be on "
                                + "the same trusted network."
                        )
                    #else
                        Text("Release builds use the HTTPS URL supplied by the build configuration.")
                    #endif
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("OpenAI Realtime")
            .onAppear {
                if value.isEmpty { value = store.backendURLText }
            }
            .alert(
                "Connection failed",
                isPresented: Binding(
                    get: { store.errorMessage != nil },
                    set: { if !$0 { store.dismissError() } }
                )
            ) {
                Button("OK") { store.dismissError() }
            } message: {
                Text(store.errorMessage ?? "")
            }
        }
    }
}
