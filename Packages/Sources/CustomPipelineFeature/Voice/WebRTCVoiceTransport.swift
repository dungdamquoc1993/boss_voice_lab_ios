import Foundation
import SharedBetaCore
@preconcurrency import WebRTC

/// Voice transport over one peer connection.
///
/// The microphone goes up an Opus media track, which is what buys echo control, forward
/// error correction and loss concealment on the path that feeds ASR. Control and downlink
/// audio share a reliable ordered data channel, so the app still schedules playback itself
/// and `PlaybackLedger` stays sample accurate. See docs/DECISION_WEBRTC_DOWNLINK.md.
actor WebRTCVoiceTransport: VoiceTransport {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    nonisolated let capabilities = VoiceTransportCapabilities(
        name: "webrtc",
        reliableOrderedControl: true,
        independentAudioChannel: true,
        clientAudioClock: true,
        serverAudioClock: false,
        supportsBackpressure: true,
        ownsMicrophone: true
    )

    private let offerURL: URL
    private let token: String
    private let requestBuilder: AuthenticatedRequestBuilder
    private let session: URLSession
    private var connection: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var relay: PeerRelay?
    private var continuation: AsyncThrowingStream<VoiceIncoming, Error>.Continuation?
    private var signalingTask: Task<Void, Never>?
    private var channelOpenWaiters: [CheckedContinuation<Void, Error>] = []
    private var isChannelOpen = false
    private var negotiateError: Error?

    init(
        baseURL: URL,
        sessionID: String,
        token: String,
        requestContext: BetaRequestContext,
        session: URLSession = .shared
    ) {
        self.offerURL = baseURL.appending(path: "/v1/sessions/\(sessionID)/voice/webrtc/offer")
        self.token = token
        requestBuilder = AuthenticatedRequestBuilder(context: requestContext)
        self.session = session
    }

    func connect() -> AsyncThrowingStream<VoiceIncoming, Error> {
        let (stream, continuation) = AsyncThrowingStream<VoiceIncoming, Error>.makeStream()
        self.continuation = continuation
        isChannelOpen = false
        negotiateError = nil
        channelOpenWaiters = []
        signalingTask = Task { await negotiate() }
        return stream
    }

    func send(_ control: ClientControl) async throws {
        try await waitForChannelOpen()
        guard let channel else { throw VoiceTransportError.notConnected }
        let payload = try JSONEncoder().encode(control)
        let ok = channel.sendData(RTCDataBuffer(data: payload, isBinary: false))
        if !ok { throw VoiceTransportError.notConnected }
    }

    func send(frame: AudioFrameV1) async throws {
        // Uplink audio rides the media track. A frame arriving here means the caller
        // ignored `ownsMicrophone`, and sending it would duplicate the microphone.
        throw VoiceTransportError.uplinkIsOnMediaTrack
    }

    func close() {
        signalingTask?.cancel()
        signalingTask = nil
        channel?.close()
        channel = nil
        connection?.close()
        connection = nil
        relay = nil
        failWaiters(CancellationError())
        isChannelOpen = false
        continuation?.finish()
        continuation = nil
    }

    private func waitForChannelOpen() async throws {
        if isChannelOpen { return }
        if let negotiateError { throw negotiateError }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if isChannelOpen {
                continuation.resume()
                return
            }
            if let negotiateError {
                continuation.resume(throwing: negotiateError)
                return
            }
            channelOpenWaiters.append(continuation)
        }
    }

    private func markChannelOpen() {
        isChannelOpen = true
        negotiateError = nil
        let waiters = channelOpenWaiters
        channelOpenWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func failWaiters(_ error: Error) {
        negotiateError = error
        let waiters = channelOpenWaiters
        channelOpenWaiters = []
        waiters.forEach { $0.resume(throwing: error) }
    }

    private func negotiate() async {
        do {
            let configuration = RTCConfiguration()
            // Host candidates only, matching the backend default. The device reaches the
            // backend directly, so gathering finishes immediately and vanilla ICE works.
            configuration.iceServers = []
            configuration.sdpSemantics = .unifiedPlan
            configuration.continualGatheringPolicy = .gatherOnce

            let relay = PeerRelay()
            self.relay = relay
            let constraints = RTCMediaConstraints(
                mandatoryConstraints: nil,
                optionalConstraints: nil
            )
            guard
                let connection = Self.factory.peerConnection(
                    with: configuration,
                    constraints: constraints,
                    delegate: relay
                )
            else { throw VoiceTransportError.peerConnectionUnavailable }
            self.connection = connection

            prepareAudioSession()
            attachMicrophone(to: connection)

            let channelConfig = RTCDataChannelConfiguration()
            channelConfig.isOrdered = true
            guard let channel = connection.dataChannel(forLabel: "voice", configuration: channelConfig)
            else { throw VoiceTransportError.dataChannelUnavailable }
            channel.delegate = relay
            self.channel = channel

            relay.forward { [weak self] incoming in
                await self?.deliver(incoming)
            } onFailure: { [weak self] error in
                await self?.failed(error)
            } onChannelOpen: { [weak self] in
                await self?.markChannelOpen()
            }

            let offer = try await connection.offer(for: constraints)
            try await connection.setLocalDescription(offer)
            await relay.waitForGatheringComplete()

            guard let local = connection.localDescription else {
                throw VoiceTransportError.peerConnectionUnavailable
            }
            let answer = try await postOffer(sdp: local.sdp)
            try await connection.setRemoteDescription(
                RTCSessionDescription(type: .answer, sdp: answer)
            )
            // Configure must not race ahead of SCTP open — wait here so the first
            // send(voice.session.configure) actually lands on the server.
            try await waitForChannelOpen()
        } catch is CancellationError {
            continuation?.finish()
        } catch {
            failWaiters(error)
            continuation?.finish(throwing: error)
        }
    }

    /// WebRTC drives the audio unit itself, so the app must not also configure or
    /// activate the session through `AVAudioSession`.
    private func prepareAudioSession() {
        let audioSession = RTCAudioSession.sharedInstance()
        audioSession.lockForConfiguration()
        defer { audioSession.unlockForConfiguration() }
        // Automatic audio unit start when the mic track becomes live. Manual mode
        // without isAudioEnabled=true leaves the uplink silent.
        audioSession.useManualAudio = false
        let configuration = RTCAudioSessionConfiguration.webRTC()
        configuration.category = AVAudioSession.Category.playAndRecord.rawValue
        configuration.mode = AVAudioSession.Mode.voiceChat.rawValue
        configuration.categoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]
        try? audioSession.setConfiguration(configuration, active: true)
        audioSession.isAudioEnabled = true
    }

    private func attachMicrophone(to connection: RTCPeerConnection) {
        let source = Self.factory.audioSource(with: RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: nil
        ))
        let track = Self.factory.audioTrack(with: source, trackId: "mic")
        track.isEnabled = true
        connection.add(track, streamIds: ["voice"])
    }

    private func postOffer(sdp: String) async throws -> String {
        let request = try Self.makeOfferRequest(
            offerURL: offerURL,
            token: token,
            requestContext: requestBuilder.context,
            sdp: sdp
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        let decoded = try JSONDecoder().decode([String: String].self, from: data)
        guard let sdp = decoded["sdp"] else { throw APIError.invalidResponse }
        return sdp
    }

    nonisolated static func makeOfferRequest(
        offerURL: URL,
        token: String,
        requestContext: BetaRequestContext,
        sdp: String
    ) throws -> URLRequest {
        var request = AuthenticatedRequestBuilder(context: requestContext).authenticated(
            URLRequest(url: offerURL),
            bearerToken: token
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["sdp": sdp, "type": "offer"])
        return request
    }

    private func deliver(_ incoming: VoiceIncoming) {
        continuation?.yield(incoming)
    }

    private func failed(_ error: Error) {
        failWaiters(error)
        continuation?.finish(throwing: error)
        continuation = nil
    }
}

enum VoiceTransportError: LocalizedError {
    case notConnected
    case peerConnectionUnavailable
    case dataChannelUnavailable
    case uplinkIsOnMediaTrack

    var errorDescription: String? {
        switch self {
        case .notConnected: "The voice transport is not connected."
        case .peerConnectionUnavailable: "Could not create a WebRTC peer connection."
        case .dataChannelUnavailable: "Could not open the WebRTC control channel."
        case .uplinkIsOnMediaTrack: "This transport uploads the microphone on its media track."
        }
    }
}

/// Bridges WebRTC's Objective-C delegate callbacks, which arrive on WebRTC's own queues,
/// into the actor.
private final class PeerRelay: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var onIncoming: ((VoiceIncoming) async -> Void)?
    private var onFailure: ((Error) async -> Void)?
    private var onChannelOpen: (() async -> Void)?
    private var gatheringComplete: CheckedContinuation<Void, Never>?
    private var gathered = false

    func forward(
        _ onIncoming: @escaping (VoiceIncoming) async -> Void,
        onFailure: @escaping (Error) async -> Void,
        onChannelOpen: @escaping () async -> Void
    ) {
        lock.lock()
        self.onIncoming = onIncoming
        self.onFailure = onFailure
        self.onChannelOpen = onChannelOpen
        lock.unlock()
    }

    func waitForGatheringComplete() async {
        // The continuation body is synchronous, which is what keeps the check and the
        // registration atomic without holding a lock across a suspension point.
        await withCheckedContinuation { continuation in
            register(continuation)
        }
    }

    private func register(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if gathered {
            lock.unlock()
            continuation.resume()
            return
        }
        gatheringComplete = continuation
        lock.unlock()
    }

    private func emit(_ incoming: VoiceIncoming) {
        lock.lock()
        let handler = onIncoming
        lock.unlock()
        guard let handler else { return }
        Task { await handler(incoming) }
    }

    private func emit(failure: Error) {
        lock.lock()
        let handler = onFailure
        lock.unlock()
        guard let handler else { return }
        Task { await handler(failure) }
    }

    private func emitChannelOpen() {
        lock.lock()
        let handler = onChannelOpen
        lock.unlock()
        guard let handler else { return }
        Task { await handler() }
    }

    func peerConnection(_ connection: RTCPeerConnection, didChange state: RTCIceGatheringState) {
        guard state == .complete else { return }
        lock.lock()
        gathered = true
        let waiting = gatheringComplete
        gatheringComplete = nil
        lock.unlock()
        waiting?.resume()
    }

    func peerConnection(_ connection: RTCPeerConnection, didChange state: RTCIceConnectionState) {
        if state == .failed || state == .closed {
            emit(failure: VoiceTransportError.notConnected)
        }
    }

    func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        do {
            if buffer.isBinary {
                emit(.audio(try AudioFrameV1.decode(buffer.data)))
            } else {
                emit(.event(try JSONDecoder().decode(RuntimeEnvelope.self, from: buffer.data)))
            }
        } catch {
            emit(failure: error)
        }
    }

    func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        if channel.readyState == .open {
            emitChannelOpen()
        }
        if channel.readyState == .closed {
            emit(failure: VoiceTransportError.notConnected)
        }
    }

    // Unified plan audio-only sessions never exercise these, but the protocol requires them.
    func peerConnection(_ connection: RTCPeerConnection, didChange state: RTCSignalingState) {}
    func peerConnection(_ connection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ connection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ connection: RTCPeerConnection) {}
    func peerConnection(_ connection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ connection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ connection: RTCPeerConnection, didOpen channel: RTCDataChannel) {}
}
