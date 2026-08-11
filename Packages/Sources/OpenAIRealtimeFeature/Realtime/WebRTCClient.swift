@preconcurrency import WebRTC
import AVFoundation
import Foundation

@MainActor
protocol RealtimeTransport: AnyObject {
    func prepareOffer() async throws -> String
    func acceptAnswer(_ sdp: String) async throws
    func events() -> AsyncStream<RealtimeEvent>
    func setMuted(_ muted: Bool)
    func close()
}

@MainActor
final class WebRTCClient: NSObject, RealtimeTransport {
    private let factory: RTCPeerConnectionFactory
    private var peerConnection: RTCPeerConnection?
    private var audioTrack: RTCAudioTrack?
    private var dataChannel: RTCDataChannel?
    private var eventContinuation: AsyncStream<RealtimeEvent>.Continuation?

    override init() {
        RTCInitializeSSL()
        factory = RTCPeerConnectionFactory()
        super.init()
        // WebRTC reapplies its own session config when the audio unit starts.
        // Seed that config with speakerphone options so playback is not stuck
        // on the quiet earpiece / call route.
        let webRTCAudio = RTCAudioSessionConfiguration.webRTC()
        webRTCAudio.category = AVAudioSession.Category.playAndRecord.rawValue
        webRTCAudio.mode = AVAudioSession.Mode.videoChat.rawValue
        webRTCAudio.categoryOptions = [
            .defaultToSpeaker,
            .allowBluetoothHFP,
            .allowBluetoothA2DP,
        ]
        RTCAudioSessionConfiguration.setWebRTC(webRTCAudio)
        RTCAudioSession.sharedInstance().add(self)
    }

    func prepareOffer() async throws -> String {
        AppLog.realtimeInfo("event=webrtc.offer.started")
        close()
        let permission = await AVAudioApplication.requestRecordPermission()
        guard permission else {
            AppLog.realtimeError(
                "event=webrtc.offer.failed reason=microphone_permission_denied"
            )
            throw WebRTCError.microphonePermissionDenied
        }
        try configureAudioSession()

        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: ["DtlsSrtpKeyAgreement": "true"]
        )
        guard let connection = factory.peerConnection(
            with: configuration,
            constraints: constraints,
            delegate: self
        ) else {
            throw WebRTCError.peerCreationFailed
        }
        peerConnection = connection

        let source = factory.audioSource(
            with: RTCMediaConstraints(
                mandatoryConstraints: nil,
                optionalConstraints: [
                    "googEchoCancellation": "true",
                    "googAutoGainControl": "true",
                    "googNoiseSuppression": "true",
                ]
            )
        )
        let track = factory.audioTrack(with: source, trackId: "audio0")
        audioTrack = track
        connection.add(track, streamIds: ["stream0"])

        let channelConfiguration = RTCDataChannelConfiguration()
        channelConfiguration.isOrdered = true
        guard let channel = connection.dataChannel(
            forLabel: "oai-events",
            configuration: channelConfiguration
        ) else {
            throw WebRTCError.dataChannelCreationFailed
        }
        channel.delegate = self
        dataChannel = channel

        let offer = try await createOffer(connection)
        try await setLocalDescription(offer, on: connection)
        try await waitForICE(on: connection)
        guard let local = connection.localDescription else {
            throw WebRTCError.localDescriptionMissing
        }
        AppLog.realtimeInfo(
            "event=webrtc.offer.completed sdp_bytes=\(local.sdp.utf8.count)"
        )
        return local.sdp
    }

    func acceptAnswer(_ sdp: String) async throws {
        AppLog.realtimeInfo(
            "event=webrtc.answer.started sdp_bytes=\(sdp.utf8.count)"
        )
        guard let peerConnection else { throw WebRTCError.notPrepared }
        let answer = RTCSessionDescription(type: .answer, sdp: sdp)
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.setRemoteDescription(answer) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while dataChannel?.readyState != .open {
            guard clock.now < deadline else {
                throw WebRTCError.dataChannelTimeout
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        AppLog.realtimeInfo("event=webrtc.answer.completed data_channel=open")
    }

    func events() -> AsyncStream<RealtimeEvent> {
        AsyncStream { continuation in
            eventContinuation = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.eventContinuation = nil }
            }
        }
    }

    func setMuted(_ muted: Bool) {
        audioTrack?.isEnabled = !muted
        AppLog.realtimeInfo("event=webrtc.microphone muted=\(muted)")
    }

    func close() {
        AppLog.realtimeInfo(
            "event=webrtc.close.started "
                + "has_peer=\(peerConnection != nil) "
                + "data_channel_state=\(String(describing: dataChannel?.readyState))"
        )
        eventContinuation?.finish()
        eventContinuation = nil
        dataChannel?.delegate = nil
        dataChannel?.close()
        dataChannel = nil
        audioTrack?.isEnabled = false
        audioTrack = nil
        peerConnection?.close()
        peerConnection = nil
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }
        try? rtcSession.setActive(false)
        AppLog.realtimeInfo("event=webrtc.close.completed")
    }

    private func configureAudioSession() throws {
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }
        // videoChat + defaultToSpeaker keeps output on the loudspeaker at
        // media-like levels; voiceChat tends to behave like a quiet phone call.
        try rtcSession.setCategory(
            .playAndRecord,
            mode: .videoChat,
            options: [
                .defaultToSpeaker,
                .allowBluetoothHFP,
                .allowBluetoothA2DP,
            ]
        )
        try rtcSession.overrideOutputAudioPort(.speaker)
        try rtcSession.setActive(true)
        AppLog.realtimeInfo(
            "event=webrtc.audio_session.configured "
                + "route=\(Self.routeSummary(rtcSession.currentRoute))"
        )
    }

    private func forceSpeakerIfNeeded() {
        guard peerConnection != nil else { return }
        let session = RTCAudioSession.sharedInstance()
        let hasExternalOutput = session.currentRoute.outputs.contains {
            switch $0.portType {
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE,
                .headphones, .headsetMic, .carAudio:
                true
            default:
                false
            }
        }
        let alreadyUsingSpeaker = session.currentRoute.outputs.contains {
            $0.portType == .builtInSpeaker
        }
        guard !hasExternalOutput, !alreadyUsingSpeaker else { return }
        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .videoChat,
                options: [
                    .defaultToSpeaker,
                    .allowBluetoothHFP,
                    .allowBluetoothA2DP,
                ]
            )
            try session.overrideOutputAudioPort(.speaker)
        } catch {
            AppLog.realtimeError(
                "event=webrtc.audio_session.speaker_override_failed "
                    + "detail=\(error.localizedDescription)"
            )
        }
    }

    nonisolated private static func routeSummary(
        _ route: AVAudioSessionRouteDescription
    ) -> String {
        let outputs = route.outputs.map(\.portType.rawValue).joined(separator: ",")
        return outputs.isEmpty ? "none" : outputs
    }

    private func createOffer(
        _ connection: RTCPeerConnection
    ) async throws -> RTCSessionDescription {
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: [
                "OfferToReceiveAudio": "true",
                "OfferToReceiveVideo": "false",
            ],
            optionalConstraints: nil
        )
        return try await withCheckedThrowingContinuation { continuation in
            connection.offer(for: constraints) { sdp, error in
                if let sdp {
                    continuation.resume(returning: sdp)
                } else {
                    continuation.resume(
                        throwing: error ?? WebRTCError.offerCreationFailed
                    )
                }
            }
        }
    }

    private func setLocalDescription(
        _ sdp: RTCSessionDescription,
        on connection: RTCPeerConnection
    ) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            connection.setLocalDescription(sdp) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func waitForICE(on connection: RTCPeerConnection) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while connection.iceGatheringState != .complete, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard connection.iceGatheringState == .complete else {
            throw WebRTCError.iceGatheringTimeout
        }
    }

    enum WebRTCError: LocalizedError {
        case microphonePermissionDenied
        case peerCreationFailed
        case dataChannelCreationFailed
        case offerCreationFailed
        case localDescriptionMissing
        case notPrepared
        case dataChannelTimeout
        case iceGatheringTimeout

        var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied: "Microphone permission is required."
            case .peerCreationFailed: "WebRTC peer connection could not be created."
            case .dataChannelCreationFailed: "Realtime data channel could not be created."
            case .offerCreationFailed: "WebRTC SDP offer could not be created."
            case .localDescriptionMissing: "WebRTC local description is missing."
            case .notPrepared: "WebRTC has not prepared an offer."
            case .dataChannelTimeout: "Realtime data channel did not open in time."
            case .iceGatheringTimeout: "WebRTC ICE gathering did not finish in time."
            }
        }
    }
}

extension WebRTCClient: RTCAudioSessionDelegate {
    nonisolated func audioSessionDidStartPlayOrRecord(
        _ session: RTCAudioSession
    ) {
        AppLog.realtimeInfo(
            "event=webrtc.audio_session.play_or_record_started "
                + "route=\(Self.routeSummary(session.currentRoute))"
        )
        // WebRTC invokes this delegate while its worker may still own the
        // RTCAudioSession configuration lock. Hop to the main actor so this
        // callback can return before trying to acquire that lock again.
        Task { @MainActor [weak self] in
            self?.forceSpeakerIfNeeded()
        }
    }

    nonisolated func audioSessionDidChangeRoute(
        _ session: RTCAudioSession,
        reason: AVAudioSession.RouteChangeReason,
        previousRoute: AVAudioSessionRouteDescription
    ) {
        AppLog.realtimeInfo(
            "event=webrtc.audio_session.route_changed "
                + "reason=\(reason.rawValue) "
                + "route=\(Self.routeSummary(session.currentRoute))"
        )
        Task { @MainActor [weak self] in
            self?.forceSpeakerIfNeeded()
        }
    }
}

extension WebRTCClient: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didChange stateChanged: RTCSignalingState
    ) {
        AppLog.realtimeInfo(
            "event=webrtc.signaling_state.changed state=\(stateChanged.rawValue)"
        )
    }

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didAdd stream: RTCMediaStream
    ) {}

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didRemove stream: RTCMediaStream
    ) {}

    nonisolated func peerConnectionShouldNegotiate(
        _ peerConnection: RTCPeerConnection
    ) {}

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didChange newState: RTCIceConnectionState
    ) {
        AppLog.realtimeInfo(
            "event=webrtc.ice_connection_state.changed state=\(newState.rawValue)"
        )
    }

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didChange newState: RTCIceGatheringState
    ) {
        AppLog.realtimeInfo(
            "event=webrtc.ice_gathering_state.changed state=\(newState.rawValue)"
        )
    }

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didGenerate candidate: RTCIceCandidate
    ) {
        AppLog.realtimeDebug(
            "event=webrtc.ice_candidate.generated "
                + "sdp_mid=\(candidate.sdpMid ?? "none") "
                + "sdp_mline_index=\(candidate.sdpMLineIndex)"
        )
    }

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didRemove candidates: [RTCIceCandidate]
    ) {}

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didOpen dataChannel: RTCDataChannel
    ) {
        AppLog.realtimeInfo(
            "event=webrtc.data_channel.remote_opened label=\(dataChannel.label)"
        )
    }
}

extension WebRTCClient: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        AppLog.realtimeInfo(
            "event=webrtc.data_channel.state_changed "
                + "label=\(dataChannel.label) state=\(dataChannel.readyState.rawValue)"
        )
    }

    nonisolated func dataChannel(
        _ dataChannel: RTCDataChannel,
        didReceiveMessageWith buffer: RTCDataBuffer
    ) {
        let data = buffer.data
        let event: RealtimeEvent
        do {
            event = try RealtimeEvent.decode(data)
        } catch {
            AppLog.realtimeError(
                "event=webrtc.data_channel.decode_failed bytes=\(data.count) "
                    + "type=\(String(describing: type(of: error))) "
                    + "detail=\(error.localizedDescription)"
            )
            return
        }
        AppLog.realtimeDebug(
            "event=webrtc.data_channel.message_received bytes=\(data.count) "
                + "type=\(event.type) event_id=\(event.id)"
        )
        Task { @MainActor [weak self] in
            self?.eventContinuation?.yield(event)
        }
    }
}
