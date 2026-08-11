import Foundation
import Observation
import SharedBetaCore
import SwiftData
import UIKit

@MainActor
@Observable
final class AppStore {
    private(set) var backendURLText: String
    private(set) var health: HealthView?
    private(set) var sessions: [SessionView] = []
    private(set) var currentSession: SessionView?
    private(set) var items: [ConversationItemView] = []
    private(set) var streamedText = ""
    private(set) var liveTranscript = ""
    private(set) var realtimeEvents: [RealtimeEvent] = []
    private(set) var errorMessage: String?
    private(set) var isLoading = false
    private(set) var exportURL: URL?
    private(set) var isMuted = false

    let mode = ModeCoordinator()
    let recorder = AudioRecorder()

    private let repository: ConversationRepository
    private let webRTC: WebRTCClient
    private let telemetry: TelemetryClient
    private let requestContext: BetaRequestContext
    private let allowsInsecureHTTP: Bool
    private var api: (any BackendAPI)?
    private var baseURL: URL?
    private var turnMonitor: Task<Void, Never>?
    private var realtimeMonitor: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var playback = PlaybackTracker()
    private var runtimeID: String?
    private var realtimeCloseKey: String?

    init(modelContext: ModelContext, configuration: EngineConfiguration) {
        precondition(configuration.kind == .openAIRealtime)
        repository = ConversationRepository(context: modelContext)
        webRTC = WebRTCClient()
        requestContext = configuration.requestContext
        allowsInsecureHTTP = configuration.allowsInsecureHTTP
        telemetry = TelemetryClient(requestContext: configuration.requestContext)
        backendURLText = configuration.baseURL.absoluteString
        configureClient(backendURLText)
    }

    var hasBackend: Bool { health?.status == "ok" }
    var canMutate: Bool { !mode.state.isTransitioning }

    func connect(to value: String) async {
        AppLog.lifecycleInfo("event=backend.connect.started url=\(value)")
        errorMessage = nil
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        configureClient(normalized)
        guard let api else {
            errorMessage = BackendAPIError.invalidBaseURL.localizedDescription
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            health = try await api.health()
            backendURLText = normalized
            await refreshSessions()
            AppLog.lifecycleInfo(
                "event=backend.connect.completed url=\(normalized)"
            )
        } catch {
            health = nil
            AppLog.networkError(
                "event=backend.connect.failed url=\(normalized) "
                    + "detail=\(error.localizedDescription)"
            )
            report(error)
        }
    }

    func reconnectSavedBackend() async {
        await connect(to: backendURLText)
    }

    func disconnectBackend() {
        health = nil
        sessions = []
        currentSession = nil
        items = []
        api = nil
        baseURL = nil
    }

    func refreshSessions() async {
        guard let api else { return }
        do {
            sessions = try await api.listSessions()
                .sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            report(error)
        }
    }

    func createSession() async {
        guard let api else { return }
        AppLog.lifecycleInfo("event=session.create.started")
        isLoading = true
        defer { isLoading = false }
        do {
            let key = UUID().uuidString
            let session = try await RetryPolicy.backend.run(
                shouldRetry: Self.shouldRetry
            ) {
                try await api.createSession(
                    profileID: "default_voice_agent",
                    idempotencyKey: key
                )
            }
            try repository.cache(session: session)
            sessions.insert(session, at: 0)
            AppLog.lifecycleInfo(
                "event=session.create.completed session_id=\(session.id)"
            )
            await openSession(session.id)
        } catch {
            AppLog.networkError(
                "event=session.create.failed detail=\(error.localizedDescription)"
            )
            report(error)
        }
    }

    func openSession(_ sessionID: String) async {
        guard let api else { return }
        AppLog.lifecycleInfo(
            "event=session.open.started session_id=\(sessionID)"
        )
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }
        do {
            let cached = try repository.items(sessionID: sessionID)
            if !cached.isEmpty { items = cached }
            var session = try await api.session(id: sessionID)
            try repository.cache(session: session)

            if let staleRuntime = session.activeRealtimeSessionID {
                AppLog.realtimeInfo(
                    "event=realtime.stale_runtime.closing "
                        + "session_id=\(session.id) runtime_id=\(staleRuntime)"
                )
                _ = try await api.closeRealtime(
                    sessionID: session.id,
                    runtimeID: staleRuntime,
                    key: UUID().uuidString,
                    reason: "ios_process_resumed"
                )
                session = try await api.session(id: sessionID)
            }
            currentSession = session
            try await synchronizeItems(full: true)
            if let turnID = session.activeTurnID {
                mode.textStreaming(turnID: turnID)
                monitorTurn(turnID)
            } else {
                mode.idle()
            }
            AppLog.lifecycleInfo(
                "event=session.open.completed session_id=\(sessionID) "
                    + "items=\(items.count)"
            )
        } catch {
            AppLog.networkError(
                "event=session.open.failed session_id=\(sessionID) "
                    + "detail=\(error.localizedDescription)"
            )
            report(error)
        }
    }

    func closeConversation() {
        turnMonitor?.cancel()
        currentSession = nil
        items = []
        streamedText = ""
        mode.idle()
    }

    func leaveConversation() async {
        if runtimeID != nil {
            await closeRealtime(reason: "leave_conversation")
        }
        closeConversation()
    }

    func send(
        text: String,
        imageData: Data?,
        audioURL: URL?
    ) async {
        guard let api, let session = currentSession else { return }
        AppLog.lifecycleInfo(
            "event=text.send.started session_id=\(session.id) "
                + "text_characters=\(text.count) has_image=\(imageData != nil) "
                + "has_audio=\(audioURL != nil)"
        )
        do {
            if runtimeID != nil {
                await closeRealtime(reason: "switch_to_text")
            }
            try mode.beginTextSubmission()
            streamedText = ""
            var parts: [TurnContentPart] = []
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append(.text(text))
            }
            if let imageData {
                let id = UUID().uuidString
                let normalized = try ImageProcessor.jpegData(from: imageData)
                _ = try await RetryPolicy.backend.run(
                    shouldRetry: Self.shouldRetry
                ) {
                    try await api.uploadArtifact(
                        sessionID: session.id,
                        artifactID: id,
                        kind: "user_input_image",
                        mimeType: "image/jpeg",
                        filename: "\(id).jpg",
                        data: normalized
                    )
                }
                parts.append(.image(artifactID: id, detail: "auto"))
            }
            if let audioURL {
                let id = UUID().uuidString
                let data = try Data(contentsOf: audioURL)
                _ = try await RetryPolicy.backend.run(
                    shouldRetry: Self.shouldRetry
                ) {
                    try await api.uploadArtifact(
                        sessionID: session.id,
                        artifactID: id,
                        kind: "user_input_audio",
                        mimeType: "audio/mp4",
                        filename: "\(id).m4a",
                        data: data
                    )
                }
                parts.append(.audio(artifactID: id))
            }
            guard !parts.isEmpty else {
                mode.idle()
                return
            }
            let clientTurnID = UUID().uuidString
            let request = TurnCreateRequest(
                clientTurnID: clientTurnID, content: parts
            )
            let turn = try await RetryPolicy.backend.run(
                shouldRetry: Self.shouldRetry
            ) {
                try await api.createTurn(
                    sessionID: session.id, request: request
                )
            }
            mode.textStreaming(turnID: turn.id)
            AppLog.lifecycleInfo(
                "event=text.send.accepted session_id=\(session.id) "
                    + "turn_id=\(turn.id) parts=\(parts.count)"
            )
            monitorTurn(turn.id)
            currentSession = try await api.session(id: session.id)
            try await synchronizeItems(full: true)
            if audioURL != nil {
                recorder.clear()
            }
        } catch {
            AppLog.networkError(
                "event=text.send.failed session_id=\(session.id) "
                    + "detail=\(error.localizedDescription)"
            )
            mode.fail(error)
            await recoverConflictIfNeeded(error, sessionID: session.id)
            report(error)
        }
    }

    func cancelText() async {
        guard
            let api,
            let session = currentSession,
            case let .streamingText(turnID) = mode.state
        else { return }
        AppLog.lifecycleInfo(
            "event=text.cancel.started session_id=\(session.id) "
                + "turn_id=\(turnID)"
        )
        do {
            _ = try await api.cancelTurn(
                sessionID: session.id,
                turnID: turnID,
                key: UUID().uuidString
            )
            try await synchronizeItems(full: true)
            mode.idle()
            AppLog.lifecycleInfo(
                "event=text.cancel.completed session_id=\(session.id) "
                    + "turn_id=\(turnID)"
            )
        } catch {
            AppLog.networkError(
                "event=text.cancel.failed session_id=\(session.id) "
                    + "turn_id=\(turnID) detail=\(error.localizedDescription)"
            )
            report(error)
        }
    }

    func openRealtime() async {
        guard
            let api,
            let baseURL,
            let session = currentSession
        else { return }
        AppLog.realtimeInfo(
            "event=realtime.open.started session_id=\(session.id)"
        )
        do {
            try mode.beginRealtimeOpen()
            liveTranscript = ""
            realtimeEvents = []
            let offer = try await webRTC.prepareOffer()
            AppLog.realtimeInfo(
                "event=realtime.offer.ready session_id=\(session.id) "
                    + "sdp_bytes=\(offer.utf8.count)"
            )
            let stream = webRTC.events()
            let key = UUID().uuidString
            let answer = try await RetryPolicy.backend.run(
                shouldRetry: Self.shouldRetry
            ) {
                try await api.createRealtime(
                    sessionID: session.id,
                    offerSDP: offer,
                    key: key
                )
            }
            runtimeID = answer.runtimeID
            AppLog.realtimeInfo(
                "event=realtime.backend_ready session_id=\(session.id) "
                    + "runtime_id=\(answer.runtimeID) "
                    + "answer_bytes=\(answer.sdp.utf8.count)"
            )
            realtimeCloseKey = UUID().uuidString
            try await webRTC.acceptAnswer(answer.sdp)
            await telemetry.connect(
                baseURL: baseURL,
                sessionID: session.id,
                runtimeID: answer.runtimeID
            )
            startRealtimeMonitor(stream)
            startPlaybackTelemetry()
            mode.realtimeReady(runtimeID: answer.runtimeID)
            currentSession = try await api.session(id: session.id)
            try await synchronizeItems(full: true)
            AppLog.realtimeInfo(
                "event=realtime.open.completed session_id=\(session.id) "
                    + "runtime_id=\(answer.runtimeID)"
            )
        } catch {
            AppLog.realtimeError(
                "event=realtime.open.failed session_id=\(session.id) "
                    + "runtime_id=\(runtimeID ?? "none") "
                    + "type=\(String(describing: type(of: error))) "
                    + "detail=\(error.localizedDescription)"
            )
            if let runtimeID {
                _ = try? await api.closeRealtime(
                    sessionID: session.id,
                    runtimeID: runtimeID,
                    key: realtimeCloseKey ?? UUID().uuidString,
                    reason: "ios_open_failed"
                )
            }
            await teardownRealtime()
            mode.fail(error)
            await recoverConflictIfNeeded(error, sessionID: session.id)
            report(error)
        }
    }

    func closeRealtime(reason: String = "requested") async {
        guard
            let api,
            let session = currentSession,
            let runtimeID
        else {
            AppLog.realtimeInfo(
                "event=realtime.close.skipped reason=no_active_runtime"
            )
            await teardownRealtime()
            mode.idle()
            return
        }
        AppLog.realtimeInfo(
            "event=realtime.close.started session_id=\(session.id) "
                + "runtime_id=\(runtimeID) reason=\(reason) "
                + "is_playing=\(playback.isPlaying)"
        )
        mode.beginRealtimeClose()
        await flushPlayback()
        AppLog.telemetryInfo(
            "event=playback.flush.completed session_id=\(session.id) "
                + "runtime_id=\(runtimeID) "
                + "played_ms=\(playback.playedMilliseconds ?? -1) "
                + "item_id=\(playback.itemID ?? "none")"
        )
        do {
            let closeKey = realtimeCloseKey ?? UUID().uuidString
            _ = try await RetryPolicy.backend.run(
                shouldRetry: Self.shouldRetry
            ) {
                try await api.closeRealtime(
                    sessionID: session.id,
                    runtimeID: runtimeID,
                    key: closeKey,
                    reason: reason
                )
            }
            mode.beginReconciliation()
            await teardownRealtime()
            currentSession = try await api.session(id: session.id)
            try await synchronizeItems(full: true)
            mode.idle()
            AppLog.realtimeInfo(
                "event=realtime.close.completed session_id=\(session.id) "
                    + "runtime_id=\(runtimeID) items=\(items.count)"
            )
        } catch {
            AppLog.realtimeError(
                "event=realtime.close.failed session_id=\(session.id) "
                    + "runtime_id=\(runtimeID) reason=\(reason) "
                    + "type=\(String(describing: type(of: error))) "
                    + "detail=\(error.localizedDescription)"
            )
            await teardownRealtime()
            mode.fail(error)
            await recoverConflictIfNeeded(error, sessionID: session.id)
            report(error)
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        webRTC.setMuted(muted)
    }

    func handleBackground() async {
        guard runtimeID != nil else { return }
        let application = UIApplication.shared
        var token = UIBackgroundTaskIdentifier.invalid
        token = application.beginBackgroundTask(withName: "Close Realtime") {
            if token != .invalid {
                application.endBackgroundTask(token)
                token = .invalid
            }
        }
        await closeRealtime(reason: "app_backgrounded")
        if token != .invalid {
            application.endBackgroundTask(token)
        }
    }

    func shutdown() async {
        turnMonitor?.cancel()
        turnMonitor = nil
        recorder.clear()
        if runtimeID != nil {
            await closeRealtime(reason: "leave_engine")
        } else {
            await teardownRealtime()
        }
        closeConversation()
        disconnectBackend()
    }

    func prepareExport() async {
        guard let api, let session = currentSession else { return }
        do {
            let data = try await api.export(sessionID: session.id)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("session-\(session.id).json")
            try data.write(to: url, options: .atomic)
            exportURL = url
        } catch {
            report(error)
        }
    }

    func dismissError() {
        errorMessage = nil
        if case .failed = mode.state { mode.idle() }
    }

    private func configureClient(_ value: String) {
        guard
            let url = URL(string: value),
            let scheme = url.scheme,
            (scheme == "https" || (allowsInsecureHTTP && scheme == "http")),
            url.host != nil
        else {
            api = nil
            baseURL = nil
            return
        }
        baseURL = url
        api = BackendAPIClient(baseURL: url, requestContext: requestContext)
    }

    private func monitorTurn(_ turnID: String) {
        turnMonitor?.cancel()
        guard let api, let sessionID = currentSession?.id else { return }
        turnMonitor = Task { [weak self] in
            guard let self else { return }
            AppLog.lifecycleInfo(
                "event=text.monitor.started session_id=\(sessionID) "
                    + "turn_id=\(turnID)"
            )
            var retryIndex = 0
            while !Task.isCancelled {
                do {
                    let cursor = try repository.cursor(
                        sessionID: sessionID
                    ).sequence
                    let stream = try await api.sseEvents(
                        sessionID: sessionID,
                        turnID: turnID,
                        afterSequence: cursor
                    )
                    for try await event in stream {
                        guard !Task.isCancelled else { return }
                        if let id = event.id {
                            try repository.updateSequence(
                                id, sessionID: sessionID
                            )
                        }
                        if
                            event.type == "message.delta",
                            let data = event.data.data(using: .utf8),
                            let envelope = try? JSONDecoder.backend.decode(
                                SemanticEventEnvelope.self, from: data
                            ),
                            let delta = envelope.payload.string("delta")
                        {
                            streamedText += delta
                        }
                    }
                    let turn = try await api.turn(
                        sessionID: sessionID, turnID: turnID
                    )
                    if turn.isTerminal {
                        try await synchronizeItems(full: true)
                        streamedText = ""
                        currentSession = try await api.session(id: sessionID)
                        if case let .streamingText(activeID) = mode.state,
                           activeID == turnID
                        {
                            mode.idle()
                        }
                        AppLog.lifecycleInfo(
                            "event=text.monitor.completed "
                                + "session_id=\(sessionID) turn_id=\(turnID) "
                                + "status=\(turn.status)"
                        )
                        return
                    }
                    retryIndex = 0
                } catch {
                    if Task.isCancelled { return }
                    retryIndex = min(retryIndex + 1, 4)
                    AppLog.networkError(
                        "event=text.monitor.retrying "
                            + "session_id=\(sessionID) turn_id=\(turnID) "
                            + "attempt=\(retryIndex) "
                            + "detail=\(error.localizedDescription)"
                    )
                    try? await Task.sleep(
                        for: [.milliseconds(500), .seconds(1), .seconds(2),
                              .seconds(4), .seconds(5)][retryIndex]
                    )
                }
            }
        }
    }

    private func startRealtimeMonitor(
        _ stream: AsyncStream<RealtimeEvent>
    ) {
        realtimeMonitor?.cancel()
        realtimeMonitor = Task { [weak self] in
            guard let self else { return }
            for await event in stream {
                playback.observe(event)
                realtimeEvents.append(event)
                if realtimeEvents.count > 200 {
                    realtimeEvents.removeFirst(realtimeEvents.count - 200)
                }
                if event.type.hasSuffix(".delta") {
                    AppLog.realtimeDebug(
                        "event=realtime.event.received type=\(event.type) "
                            + "event_id=\(event.id) "
                            + "response_id=\(event.responseID ?? "none") "
                            + "item_id=\(event.itemID ?? "none")"
                    )
                } else {
                    AppLog.realtimeInfo(
                        "event=realtime.event.received type=\(event.type) "
                            + "event_id=\(event.id) "
                            + "response_id=\(event.responseID ?? "none") "
                            + "item_id=\(event.itemID ?? "none")"
                    )
                }
                switch event.type {
                case "response.output_audio_transcript.delta":
                    liveTranscript += event.transcriptDelta ?? ""
                case "response.output_audio_transcript.done":
                    if let transcript = event.raw.string("transcript") {
                        liveTranscript = transcript
                    }
                case "response.done", "conversation.item.truncated":
                    try? await synchronizeItems(full: true)
                case "error":
                    let message =
                        event.raw.string("message")
                        ?? {
                            guard
                                case let .object(error)? = event.raw["error"]
                            else { return nil }
                            return error.string("message")
                        }()
                        ?? "Realtime error"
                    AppLog.realtimeError(
                        "event=realtime.provider_error "
                            + "event_id=\(event.id) detail=\(message)"
                    )
                    if case .closingRealtime = mode.state {
                        AppLog.realtimeInfo(
                            "event=realtime.provider_error.suppressed "
                                + "reason=teardown_in_progress "
                                + "event_id=\(event.id)"
                        )
                    } else {
                        errorMessage = message
                    }
                default:
                    break
                }
            }
        }
    }

    private func startPlaybackTelemetry() {
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let playedMS = playback.playedMilliseconds else { continue }
                await telemetry.sendPlayback(
                    playedMS: playedMS,
                    itemID: playback.itemID,
                    responseID: playback.responseID
                )
            }
        }
    }

    private func flushPlayback() async {
        if let playedMS = playback.playedMilliseconds {
            await telemetry.sendPlayback(
                playedMS: playedMS,
                itemID: playback.itemID,
                responseID: playback.responseID
            )
        }
        await telemetry.flush()
    }

    private func teardownRealtime() async {
        AppLog.realtimeInfo(
            "event=realtime.teardown.started runtime_id=\(runtimeID ?? "none")"
        )
        playbackTask?.cancel()
        playbackTask = nil
        realtimeMonitor?.cancel()
        realtimeMonitor = nil
        await telemetry.disconnect()
        webRTC.close()
        runtimeID = nil
        realtimeCloseKey = nil
        playback = PlaybackTracker()
        isMuted = false
        AppLog.realtimeInfo("event=realtime.teardown.completed")
    }

    private func synchronizeItems(full: Bool = false) async throws {
        guard let api, let sessionID = currentSession?.id else { return }
        let cursor = try repository.cursor(sessionID: sessionID)
        let fresh = try await api.items(
            sessionID: sessionID, after: full ? 0 : cursor.position
        )
        try repository.cache(items: fresh, sessionID: sessionID)
        items = try repository.items(sessionID: sessionID)
        AppLog.lifecycleInfo(
            "event=items.synchronized session_id=\(sessionID) "
                + "full=\(full) fresh=\(fresh.count) total=\(items.count)"
        )
    }

    private func report(_ error: Error) {
        AppLog.lifecycleInfo(
            "event=error.presented type=\(String(describing: type(of: error))) "
                + "detail=\(error.localizedDescription)"
        )
        errorMessage = error.localizedDescription
    }

    private func recoverConflictIfNeeded(
        _ error: Error,
        sessionID: String
    ) async {
        guard
            case let BackendAPIError.http(status, _) = error,
            status == 409,
            let api
        else { return }
        if let session = try? await api.session(id: sessionID) {
            currentSession = session
            try? repository.cache(session: session)
            try? await synchronizeItems(full: true)
        }
    }

    nonisolated private static func shouldRetry(_ error: Error) -> Bool {
        if error is URLError { return true }
        if let backend = error as? BackendAPIError {
            return backend.isRetryable
        }
        return false
    }
}
