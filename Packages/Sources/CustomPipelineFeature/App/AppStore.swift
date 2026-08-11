import Foundation
import Observation
import SharedBetaCore

@MainActor
@Observable
final class AppStore {
    private(set) var baseURLText: String
    private(set) var sessions: [SessionDTO] = []
    private(set) var selectedSession: SessionDTO?
    private(set) var history: [HistoryItemDTO] = []
    private(set) var streamingText = ""
    private(set) var partialTranscript = ""
    private(set) var voiceStatus = "disconnected"
    private(set) var debugEvents: [String] = []
    var errorMessage: String?
    var selectedTurnPolicy = "manual_commit"
    var selectedTransport: VoiceTransportKind = .websocket

    let mode = ModeCoordinator()
    let audio = AudioIOController()
    let playback = PlaybackLedger()
    let interruptionFence = InterruptionFence()

    private let transportFactory: @Sendable (VoiceTransportKind, URL, String, String, BetaRequestContext) -> any VoiceTransport
    private let requestContext: BetaRequestContext
    private let allowsInsecureHTTP: Bool
    private var voiceTransport: (any VoiceTransport)?
    private var voiceReceiveTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private(set) var runtimeID = ""
    /// Set only when a connection dropped unexpectedly, so a deliberate close never
    /// asks the server to resume.
    private var resumeRuntimeID: String?
    private var responseID = ""
    private var captureEpoch: UInt32 = 0
    private var captureSequence: UInt64 = 0
    private var captureClock: UInt64 = 0
    private(set) var effectiveTurnPolicy = "manual_commit"
    private var transportOwnsMicrophone = false
    private var shouldUploadAudio = false
    private var audioGenerationCompleted = false
    private var playbackCompletionSent = false

    var debugLogText: String { debugEvents.joined(separator: "\n") }

    init(
        configuration: EngineConfiguration,
        transportFactory: @escaping @Sendable (VoiceTransportKind, URL, String, String, BetaRequestContext) -> any VoiceTransport
            = makeVoiceTransport(kind:baseURL:sessionID:token:requestContext:)
    ) {
        precondition(configuration.kind == .customPipeline)
        self.transportFactory = transportFactory
        requestContext = configuration.requestContext
        allowsInsecureHTTP = configuration.allowsInsecureHTTP
        baseURLText = configuration.baseURL.absoluteString
    }

    private var client: BackendAPIClient? {
        guard let url = validatedBackendURL else { return nil }
        return BackendAPIClient(baseURL: url, requestContext: requestContext)
    }

    private var validatedBackendURL: URL? {
        guard let url = URL(string: baseURLText) else { return nil }
        guard url.scheme == "https" || (allowsInsecureHTTP && url.scheme == "http") else { return nil }
        return url
    }

    func loadSessions() async {
        guard let client else { errorMessage = "Backend URL is invalid."; return }
        do { sessions = try await client.listSessions() } catch { fail(error) }
    }

    func createSession() async {
        guard let client else { errorMessage = "Backend URL is invalid."; return }
        do {
            let session = try await client.createSession()
            sessions.insert(session, at: 0)
            await select(session)
        } catch { fail(error) }
    }

    func select(_ session: SessionDTO) async {
        selectedSession = session
        await reloadHistory()
    }

    func leaveSession() async {
        await closeVoice()
        selectedSession = nil
        history = []
    }

    func reloadHistory() async {
        guard let client, let session = selectedSession else { return }
        do { history = try await client.history(sessionID: session.id).items } catch { fail(error) }
    }

    func sendText(_ text: String) async {
        guard let client, let session = selectedSession, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try mode.beginText()
            streamingText = ""
            let turn = try await client.submitText(sessionID: session.id, text: text)
            mode.streamText(turnID: turn.id)
            for try await event in client.turnEvents(sessionID: session.id, turnID: turn.id) {
                journal(event)
                if event.type == "response.text.delta" { streamingText += event.payload["delta"]?.string ?? "" }
            }
            mode.reconcile()
            await reloadHistory()
            mode.idle()
            streamingText = ""
        } catch {
            mode.fail(error)
            fail(error)
        }
    }

    func openVoice() async {
        guard let url = validatedBackendURL, let client, let session = selectedSession else {
            errorMessage = "Release builds require an HTTPS backend URL."
            return
        }
        do {
            if selectedTurnPolicy != "manual_commit" || selectedTransport == .webrtc {
                guard await audio.requestPermission() else { throw VoiceClientError.microphoneDenied }
            }
            try mode.beginVoice()
            let minted = try await client.mintVoiceToken(sessionID: session.id)
            let transport = transportFactory(
                selectedTransport,
                url,
                session.id,
                minted.token,
                requestContext
            )
            let transportCapabilities = transport.capabilities
            // Full duplex must negotiate the capability that is actually active, not
            // a speculative probe. Prepare it before opening the WebSocket so audio
            // graph activation cannot race the network handshake.
            let capabilities: AudioCapabilities
            if transportCapabilities.ownsMicrophone {
                capabilities = AudioCapabilities(
                    voiceProcessingSupported: true,
                    voiceProcessingEnabled: true,
                    route: audio.currentRoute()
                )
            } else if selectedTurnPolicy == "full_duplex" {
                capabilities = audio.prepareVoiceSession(requestVoiceProcessing: true)
            } else {
                capabilities = audio.probeCapabilities(
                    requestVoiceProcessing: selectedTurnPolicy == "full_duplex"
                )
            }
            voiceTransport = transport
            transportOwnsMicrophone = transportCapabilities.ownsMicrophone
            let incoming = await transport.connect()
            voiceReceiveTask = Task { @MainActor [weak self] in
                do {
                    for try await message in incoming { try await self?.handle(message) }
                } catch is CancellationError {
                } catch { await self?.voiceConnectionFailed(error) }
            }
            // WebRTC must finish ICE + data-channel open before configure; send() waits.
            var configure: [String: JSONValue] = [
                "turn_policy": .string(selectedTurnPolicy),
                "input_sample_rate": .number(16_000),
                "output_sample_rate": .number(24_000),
                "audio_capabilities": .object([
                    "voice_processing_supported": .bool(capabilities.voiceProcessingSupported),
                    "voice_processing_enabled": .bool(capabilities.voiceProcessingEnabled),
                    "route": .string(capabilities.route),
                    "transport": .string(transportCapabilities.name)
                ])
            ]
            // The server decides whether resuming is safe; a refusal is not an error.
            if let resumeRuntimeID { configure["resume_runtime_id"] = .string(resumeRuntimeID) }
            try await transport.send(
                ClientControl(type: "voice.session.configure", payload: configure)
            )
            voiceStatus = "connecting"
        } catch {
            await abortOpenVoice(error)
        }
    }

    private func abortOpenVoice(_ error: Error) async {
        progressTask?.cancel()
        voiceReceiveTask?.cancel()
        voiceReceiveTask = nil
        if let transport = voiceTransport {
            await transport.close()
            voiceTransport = nil
        }
        transportOwnsMicrophone = false
        voiceStatus = "disconnected"
        mode.idle()
        fail(error)
    }

    func beginPushToTalk() async {
        guard let transport = voiceTransport else { return }
        do {
            guard await audio.requestPermission() else { throw VoiceClientError.microphoneDenied }
            if !transportOwnsMicrophone {
                _ = audio.prepareVoiceSession(requestVoiceProcessing: false)
            }
            try mode.beginCapture()
            captureEpoch &+= 1
            captureSequence = 0
            captureClock = 0
            try await transport.send(ClientControl(type: "input_audio.begin", payload: ["stream_epoch": .number(Double(captureEpoch))]))
            if !transportOwnsMicrophone {
                try audio.startCapture { [weak self] data, samples in
                    Task { @MainActor [weak self] in await self?.uploadPCM(data, samples: samples) }
                }
            }
            shouldUploadAudio = true
            voiceStatus = "capturing"
        } catch { fail(error) }
    }

    func commitPushToTalk() async {
        if !transportOwnsMicrophone { audio.stopCapture() }
        shouldUploadAudio = false
        guard let transport = voiceTransport else { return }
        do {
            try await transport.send(ClientControl(type: "input_audio.commit", payload: [:]))
            voiceStatus = "transcribing"
        } catch { fail(error) }
    }

    func closeVoice() async {
        // Allow cancel while still opening (WebRTC negotiate / waiting for ready).
        guard voiceTransport != nil || mode.state == .openingVoice else { return }
        mode.beginCloseVoice()
        if !transportOwnsMicrophone {
            audio.stopAll()
        }
        progressTask?.cancel()
        if let transport = voiceTransport {
            try? await transport.send(ClientControl(type: "voice.session.close", payload: [:]))
            await transport.close()
        }
        voiceReceiveTask?.cancel()
        voiceReceiveTask = nil
        voiceTransport = nil
        runtimeID = ""
        resumeRuntimeID = nil
        responseID = ""
        effectiveTurnPolicy = "manual_commit"
        transportOwnsMicrophone = false
        shouldUploadAudio = false
        audioGenerationCompleted = false
        playbackCompletionSent = false
        interruptionFence.reset()
        voiceStatus = "disconnected"
        mode.reconcile()
        await reloadHistory()
        mode.idle()
    }

    func appEnteredBackground() async {
        // Keep the socket through brief inactive transitions; only leave the
        // foreground for real when the app is backgrounded.
        if mode.state.voiceActive { await closeVoice() }
    }

    func shutdown() async {
        await closeVoice()
        progressTask?.cancel()
        voiceReceiveTask?.cancel()
        audio.stopAll()
        selectedSession = nil
        history = []
        sessions = []
    }

    private func uploadPCM(_ data: Data, samples: UInt32) async {
        guard let transport = voiceTransport, shouldUploadAudio else { return }
        let frame = AudioFrameV1(lane: 1, streamEpoch: captureEpoch, sequence: captureSequence, clockOrStartSample: captureClock, sampleCount: samples, pcm: data)
        captureSequence &+= 1
        captureClock += UInt64(samples)
        do { try await transport.send(frame: frame) } catch { fail(error) }
    }

    private func handle(_ message: VoiceIncoming) async throws {
        switch message {
        case .audio(let frame):
            guard interruptionFence.accepts(generation: Int(frame.streamEpoch)) else { return }
            if playback.responseID == nil { playback.begin(responseID: responseID.isEmpty ? "pending" : responseID) }
            try playback.schedule(start: frame.clockOrStartSample, count: frame.sampleCount)
            try audio.schedule(frame)
        case .event(let event):
            if !interruptionFence.accepts(generation: event.generation) { return }
            journal(event)
            runtimeID = event.runtimeID ?? runtimeID
            switch event.type {
            case "voice.session.ready":
                mode.voiceReady(runtimeID: runtimeID)
                effectiveTurnPolicy = event.payload["effective_turn_policy"]?.string ?? selectedTurnPolicy
                voiceStatus = event.payload["state"]?.string ?? "ready"
                if effectiveTurnPolicy != "manual_commit" { await startAutomaticCapture() }
            case "voice.state.changed":
                let state = event.payload["state"]?.string ?? "unknown"
                mode.voiceState(state, runtimeID: runtimeID); voiceStatus = state
                shouldUploadAudio = effectiveTurnPolicy == "full_duplex" || state == "listening" || state == "capturing"
            case "asr.partial": partialTranscript = event.payload["text"]?.string ?? ""
            case "asr.committed": partialTranscript = event.payload["text"]?.string ?? ""
            case "response.text.delta": streamingText += event.payload["delta"]?.string ?? ""
            case "response.text.reconciled":
                streamingText = event.payload["text"]?.string ?? ""
            case "playback.stop":
                let stoppedResponseID = event.payload["response_id"]?.string ?? responseID
                let renderedCursor = audio.stopPlayback()
                let finalCursor = playback.stop(
                    responseID: stoppedResponseID,
                    renderedThroughSample: renderedCursor
                )
                responseID = stoppedResponseID
                progressTask?.cancel()
                if let transport = voiceTransport {
                    try? await transport.send(interruptionFence.stopControl(
                        eventGeneration: event.generation,
                        responseID: stoppedResponseID,
                        playedThroughSample: finalCursor,
                        clientMonotonicMS: ProcessInfo.processInfo.systemUptime * 1_000
                    ))
                }
            case "response.interrupted":
                audioGenerationCompleted = false
                playbackCompletionSent = true
            case "voice.session.degraded":
                voiceStatus = "degraded: \(event.payload["effective_turn_policy"]?.string ?? "vad_half_duplex")"
            case "audio.chunk":
                let nextResponse = event.payload["response_id"]?.string ?? ""
                if nextResponse != responseID {
                    responseID = nextResponse
                    playback.begin(responseID: nextResponse)
                    audio.beginPlayback()
                    audioGenerationCompleted = false
                    playbackCompletionSent = false
                    startProgressLoop()
                }
            case "audio.completed":
                audioGenerationCompleted = true
                await sendPlaybackProgress()
            case "error": errorMessage = Self.voiceRuntimeError(event.payload)
            default: break
            }
        }
    }

    private func startProgressLoop() {
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                await self?.sendPlaybackProgress()
            }
        }
    }

    private func sendPlaybackProgress() async {
        guard let transport = voiceTransport, !responseID.isEmpty else { return }
        playback.progress(audio.playedSamples())
        try? await transport.send(ClientControl(type: "playback.progress", payload: [
            "response_id": .string(responseID),
            "played_through_sample": .number(Double(playback.playedThroughSample)),
            "client_monotonic_ms": .number(ProcessInfo.processInfo.systemUptime * 1_000)
        ]))
        if audioGenerationCompleted,
           !playbackCompletionSent,
           playback.playedThroughSample >= playback.scheduledThroughSample {
            playbackCompletionSent = true
            progressTask?.cancel()
            try? await transport.send(ClientControl(type: "playback.completed", payload: [
                "response_id": .string(responseID),
                "played_through_sample": .number(Double(playback.playedThroughSample)),
                "client_monotonic_ms": .number(ProcessInfo.processInfo.systemUptime * 1_000)
            ]))
        }
    }

    private func startAutomaticCapture() async {
        guard let transport = voiceTransport, transportOwnsMicrophone || !audio.isCapturing else {
            return
        }
        do {
            if !transportOwnsMicrophone,
               effectiveTurnPolicy != "full_duplex" || !audio.voiceProcessingEnabled {
                _ = audio.prepareVoiceSession(
                    requestVoiceProcessing: effectiveTurnPolicy == "full_duplex"
                )
            }
            try mode.beginCapture()
            captureEpoch &+= 1
            captureSequence = 0
            captureClock = 0
            try await transport.send(ClientControl(
                type: "input_audio.begin",
                payload: ["stream_epoch": .number(Double(captureEpoch))]
            ))
            shouldUploadAudio = true
            if !transportOwnsMicrophone {
                try audio.startCapture { [weak self] data, samples in
                    Task { @MainActor [weak self] in await self?.uploadPCM(data, samples: samples) }
                }
            }
            voiceStatus = "listening"
        } catch { fail(error) }
    }

    private func journal(_ event: RuntimeEnvelope) {
        let timestamp = Self.debugTimestampFormatter.string(from: Date())
        var entry = "\(timestamp) #\(event.eventID) g\(event.generation) \(event.type)"
        if Self.diagnosticPayloadEvents.contains(event.type), !event.payload.isEmpty {
            entry += " \(Self.render(event.payload))"
        }
        debugEvents.append(entry)
        if debugEvents.count > 300 { debugEvents.removeFirst(debugEvents.count - 300) }
    }

    private static let diagnosticPayloadEvents: Set<String> = [
        "voice.session.ready", "voice.session.degraded", "voice.session.expired",
        "voice.state.changed", "audio.diagnostics", "vad.speech.started",
        "vad.speech.stopped", "provider.stt.closed", "provider.stt.reconnected",
        "interruption.detected", "interruption.suppressed", "playback.stop",
        "playback.stop.acknowledged", "playback.stop.timeout",
        "playback.progress.corrected", "playback.progress.ignored", "error"
    ]

    private static let debugTimestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func render(_ payload: [String: JSONValue]) -> String {
        let object = payload.mapValues(\.foundationValue)
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return String(describing: payload) }
        return String(decoding: data, as: UTF8.self)
    }

    private static func voiceRuntimeError(_ payload: [String: JSONValue]) -> String {
        let code = payload["code"]?.string ?? "unknown"
        let detail = payload["detail"]?.object ?? [:]
        let provider = detail["provider_type"]?.string
        let message = detail["message"]?.string
        return ["Voice runtime error: \(code)", provider, message]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    private func fail(_ error: Error) {
        errorMessage = error.localizedDescription
        debugEvents.append("error \(String(describing: type(of: error))): \(error.localizedDescription)")
    }

    private func voiceConnectionFailed(_ error: Error) async {
        if !transportOwnsMicrophone {
            audio.stopAll()
        }
        progressTask?.cancel()
        if let voiceTransport { await voiceTransport.close() }
        voiceTransport = nil
        resumeRuntimeID = runtimeID.isEmpty ? nil : runtimeID
        runtimeID = ""
        transportOwnsMicrophone = false
        voiceStatus = "disconnected"
        mode.idle()
        fail(error)
        await reloadHistory()
    }

    enum VoiceClientError: LocalizedError { case microphoneDenied
        var errorDescription: String? { "Microphone permission was denied." }
    }
}
