import Foundation
@preconcurrency import WebRTC

/// Receive-only WebRTC peer connection for `screen` v1: one incoming video track (H.264/VP8)
/// and one bot-created ordered, reliable `input` data channel. No camera, microphone, or CallKit lifecycle.
@MainActor final class ScreenRTCConnection: NSObject {
    private(set) var remoteVideoTrack: RTCVideoTrack?
    var onRemoteVideoTrack: ((RTCVideoTrack?) -> Void)?
    var onFailure: (() -> Void)?

    private var peer: RTCPeerConnection?
    private var inputChannel: RTCDataChannel?
    private var gatheringDone = false
    private var gatheringWaiters: [CheckedContinuation<Void, Never>] = []
    private var gatherTimeoutTask: Task<Void, Never>?

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()

    private static let noConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    init(iceServers: [IceServer]) {
        super.init()
        let config = RTCConfiguration()
        config.iceTransportPolicy = UserDefaults.standard.bool(forKey: CallConnection.relayOnlyKey) ? .relay : .all
        config.bundlePolicy = .maxBundle
        config.iceCandidatePoolSize = 1
        config.iceServers = iceServers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        peer = Self.factory.peerConnection(with: config, constraints: Self.noConstraints, delegate: self)
    }

    var isInputChannelOpen: Bool {
        inputChannel?.readyState == .open
    }

    func makeAnswer(to offerSDP: String) async throws -> String {
        guard let peer else { throw CallError.noConnection }
        try await peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offerSDP))
        let answer = try await peer.answer(for: Self.noConstraints)
        try await peer.setLocalDescription(answer)
        await waitForFullICE()
        return peer.localDescription?.sdp ?? answer.sdp
    }

    @discardableResult
    func sendInputJSON(_ data: Data) -> Bool {
        guard let inputChannel, inputChannel.readyState == .open else { return false }
        return inputChannel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    func close() {
        gatherTimeoutTask?.cancel()
        gatherTimeoutTask = nil
        releaseGatheringWaiters()
        inputChannel?.delegate = nil
        inputChannel?.close()
        inputChannel = nil
        remoteVideoTrack = nil
        peer?.delegate = nil
        peer?.close()
        peer = nil
    }

    private func waitForFullICE() async {
        guard !gatheringDone else { return }
        gatherTimeoutTask?.cancel()
        gatherTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            self?.releaseGatheringWaiters()
        }
        await withCheckedContinuation { gatheringWaiters.append($0) }
    }

    private func releaseGatheringWaiters() {
        gatheringDone = true
        gatherTimeoutTask?.cancel()
        gatherTimeoutTask = nil
        let waiters = gatheringWaiters
        gatheringWaiters = []
        for waiter in waiters { waiter.resume() }
    }
}

extension ScreenRTCConnection: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete {
            Task { @MainActor [weak self] in self?.releaseGatheringWaiters() }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        if newState == .failed {
            Task { @MainActor [weak self] in self?.onFailure?() }
        }
    }

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didStartReceivingOn transceiver: RTCRtpTransceiver
    ) {
        guard let track = transceiver.receiver.track as? RTCVideoTrack else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.remoteVideoTrack = track
            self.onRemoteVideoTrack?(track)
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        guard dataChannel.label == "input" else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.inputChannel = dataChannel
            dataChannel.delegate = self
        }
    }
}

extension ScreenRTCConnection: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {}
    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {}
}
