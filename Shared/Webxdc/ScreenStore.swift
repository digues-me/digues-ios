import Chatmail
import CoreGraphics
import Foundation
import ImageIO
import Observation
@preconcurrency import WebRTC

/// Manages `webxdc-native` `screen` v1 cards and live ephemeral sessions.
/// Frames are decoded off the main actor and kept in memory only (never cached to disk or shown in chat bubbles).
@MainActor @Observable final class ScreenStore {
    static let shared = ScreenStore()

    private static let maxTrackedCards = 32

    private var states: [WebxdcStore.Key: ScreenReducedState] = [:]
    private(set) var revision = 0

    // Live viewer state (for the single currently-open viewer; never observed by chat timeline rows).
    private(set) var activeSessionKey: WebxdcStore.Key?
    private(set) var activeSid: String?
    private(set) var activeMeta: ScreenRealtimeMeta?
    private(set) var activeFrame: CGImage?
    private(set) var activeVideoTrack: RTCVideoTrack?
    private(set) var frameRevision = 0

    @ObservationIgnored private var rtcConnection: ScreenRTCConnection?
    @ObservationIgnored private var lastHandledOfferSDP: String?

    @ObservationIgnored private var lastSerials: [WebxdcStore.Key: Int] = [:]
    @ObservationIgnored private var loads: [WebxdcStore.Key: Coalescer] = [:]
    @ObservationIgnored private var generations: [WebxdcStore.Key: Int] = [:]
    @ObservationIgnored private var outSeq: UInt32 = 0
    @ObservationIgnored private var inputId: Int = 0
    @ObservationIgnored private var lastInSeq: UInt32 = 0
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var decodeGeneration = 0
    @ObservationIgnored private var client: (any CoreClient)?
    @ObservationIgnored private var events: EventDispatcher?
    @ObservationIgnored private var token: UUID?
    @ObservationIgnored private var pendingLaunchWaiters:
        [Int: (targetKind: ScreenTargetKind, cont: CheckedContinuation<Int?, Never>)] = [:]

    init() {}

    func attach(client: any CoreClient, events: EventDispatcher) {
        guard self.events !== events else { return }
        if let token { self.events?.unregister(token) }
        stopLiveSession(sendBye: false)
        states.removeAll()
        lastSerials.removeAll()
        loads.removeAll()
        generations.removeAll()
        revision &+= 1
        self.client = client
        self.events = events
        token = events.register { [weak self] in self?.handle($0) }
    }

    func forget(accountId: Int) {
        if activeSessionKey?.accountId == accountId {
            stopLiveSession(sendBye: false)
        }
        states = states.filter { $0.key.accountId != accountId }
        lastSerials = lastSerials.filter { $0.key.accountId != accountId }
        loads = loads.filter { $0.key.accountId != accountId }
        generations = generations.filter { $0.key.accountId != accountId }
        revision &+= 1
    }

    func state(accountId: Int, messageId: Int) -> ScreenReducedState? {
        states[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    /// Sends `/desktop` or `/browser` to the bot and waits for the resulting `screen` v1 card to arrive.
    func requestSession(
        command: String,
        targetKind: ScreenTargetKind,
        accountId: Int,
        chatId: Int
    ) async -> Int? {
        guard let client else { return nil }
        do {
            _ = try await client.request(
                "send_msg", [accountId, chatId, MessageData(text: command)], as: Int.self)
        } catch {
            return nil
        }

        if let existing = pendingLaunchWaiters.removeValue(forKey: chatId) {
            existing.cont.resume(returning: nil)
        }

        return await withCheckedContinuation { cont in
            pendingLaunchWaiters[chatId] = (targetKind, cont)
            Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(12))
                } catch {
                    return
                }
                guard let self, let waiter = self.pendingLaunchWaiters.removeValue(forKey: chatId) else { return }
                waiter.cont.resume(returning: nil)
            }
        }
    }

    func load(accountId: Int, messageId: Int, client overrideClient: (any CoreClient)? = nil) async {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        guard let activeClient = overrideClient ?? client else { return }
        let reload = loads[key] ?? Coalescer()
        loads[key] = reload
        await reload.run { [self] in
            let startedGen = generations[key] ?? 0
            let sinceSerial = lastSerials[key] ?? 0
            let baseState = sinceSerial > 0 ? (states[key] ?? .empty) : .empty
            guard loads[key] === reload else { return }
            let json: String
            do {
                json = try await activeClient.request(
                    "get_webxdc_status_updates", [accountId, messageId, sinceSerial], as: String.self)
            } catch {
                // Keep last valid snapshot on transient fetch errors.
                return
            }
            guard loads[key] === reload, (generations[key] ?? 0) == startedGen else { return }
            let decoded = await Self.decodeAndReduceOffMain(json, initial: baseState, lastSerial: sinceSerial)
            guard loads[key] === reload, (generations[key] ?? 0) == startedGen else { return }
            lastSerials[key] = decoded.lastSerial
            if states[key] != decoded.state {
                states[key] = decoded.state
                revision &+= 1
                if key == activeSessionKey, decoded.state.snapshot?.state.isTerminal == true {
                    stopLiveSession(sendBye: false)
                }
            }
            if let snap = decoded.state.snapshot, !snap.state.isTerminal, !pendingLaunchWaiters.isEmpty {
                await resolvePendingLaunchWaiterIfMatching(
                    accountId: accountId, messageId: messageId, snapshot: snap)
            }
        }.value
    }

    func sendAction(_ action: ScreenAction, accountId: Int, messageId: Int) async {
        guard let client else { return }
        let env = ScreenModel.actionEnvelope(action)
        let body: [String: Any] = ["payload": env.payload, "summary": env.summary]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
            let serialized = String(data: data, encoding: .utf8)
        else { return }
        do {
            _ = try await client.request(
                "send_webxdc_status_update", [accountId, messageId, serialized, env.summary], as: CoreNull.self)
        } catch {
            // Core reports transport errors; next status reload reconciles state.
        }
        await load(accountId: accountId, messageId: messageId)
    }

    func startLiveSession(accountId: Int, messageId: Int, mode: ScreenMode) async {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        stopLiveSession(sendBye: activeSessionKey != nil && activeSessionKey != key)

        let sid = Self.generateSid()
        activeSessionKey = key
        activeSid = sid
        activeMeta = nil
        activeFrame = nil
        outSeq = 0
        inputId = 0
        lastInSeq = 0
        frameRevision &+= 1

        await sendAction(.connect(sid: sid, mode: mode), accountId: accountId, messageId: messageId)

        if let client {
            _ = try? await client.request(
                "send_webxdc_realtime_advertisement", [accountId, messageId], as: CoreNull.self)
        }

        await sendRealtimeJSON([
            "t": "hello",
            "v": 1,
            "caps": ["webrtc", "jpeg"],
            "maxW": 1280,
            "maxH": 800,
        ])

        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard let self, self.activeSessionKey == key, self.activeSid == sid else { return }
                await self.sendRealtimeJSON(["t": "ping"])
            }
        }
    }

    func stopLiveSession(sendBye: Bool) {
        pingTask?.cancel()
        pingTask = nil
        let key = activeSessionKey
        let sid = activeSid
        if sendBye, let key, let sid {
            let seq = outSeq &+ 1
            outSeq = seq
            Task { [weak self] in
                await self?.sendRawRealtimeJSON(["t": "bye"], key: key, sid: sid, seq: seq)
            }
        }
        decodeGeneration &+= 1
        rtcConnection?.close()
        rtcConnection = nil
        lastHandledOfferSDP = nil
        activeVideoTrack = nil
        activeSessionKey = nil
        activeSid = nil
        activeMeta = nil
        activeFrame = nil
        frameRevision &+= 1
    }

    func clearFrameForPrivacy() {
        decodeGeneration &+= 1
        activeFrame = nil
        frameRevision &+= 1
    }

    func sendInput(_ event: [String: Any]) {
        guard let key = activeSessionKey,
            let sid = activeSid,
            let snap = states[key]?.snapshot,
            snap.state == .active,
            snap.mode == .control,
            snap.sid == sid
        else { return }
        var payload = event
        if let gen = activeMeta?.gen, payload["t"] as? String != "text", payload["t"] as? String != "key",
            payload["t"] as? String != "resetInput"
        {
            payload["gen"] = gen
        }
        let t = payload["t"] as? String ?? ""
        if t == "click" || t == "down" || t == "up" || t == "text" || t == "key" {
            inputId &+= 1
            payload["id"] = inputId
        }
        if let rtc = rtcConnection, rtc.isInputChannelOpen,
            let json = try? JSONSerialization.data(withJSONObject: payload),
            rtc.sendInputJSON(json)
        {
            return
        }
        Task { [weak self] in
            await self?.sendRealtimeJSON(payload)
        }
    }

    func sendRealtimeJSON(_ payload: [String: Any]) async {
        guard let key = activeSessionKey, let sid = activeSid else { return }
        outSeq &+= 1
        await sendRawRealtimeJSON(payload, key: key, sid: sid, seq: outSeq)
    }

    private func sendRawRealtimeJSON(
        _ payload: [String: Any],
        key: WebxdcStore.Key,
        sid: String,
        seq: UInt32
    ) async {
        guard let client,
            let json = try? JSONSerialization.data(withJSONObject: payload),
            let frame = WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: seq, body: json)
        else { return }
        _ = try? await client.request(
            "send_webxdc_realtime_data", [key.accountId, key.messageId, Array(frame)], as: CoreNull.self)
    }

    private func resolvePendingLaunchWaiterIfMatching(
        accountId: Int,
        messageId: Int,
        snapshot: ScreenSnapshot
    ) async {
        guard let client,
            let msg = try? await client.request("get_message", [accountId, messageId], as: ChatMessage.self),
            !msg.isOutgoing,
            let waiter = pendingLaunchWaiters[msg.chatId],
            snapshot.target.kind == waiter.targetKind
        else { return }
        pendingLaunchWaiters.removeValue(forKey: msg.chatId)
        waiter.cont.resume(returning: messageId)
    }

    private func checkIncomingLaunchCard(accountId: Int, chatId: Int, messageId: Int) async {
        guard let client, pendingLaunchWaiters[chatId] != nil else { return }
        guard let msg = try? await client.request("get_message", [accountId, messageId], as: ChatMessage.self),
            !msg.isOutgoing,
            msg.viewType == "Webxdc"
        else { return }
        let nativeType = await WebxdcNativeStore.shared.load(
            accountId: accountId, messageId: messageId, file: msg.file)
        guard nativeType == .screenV1 else { return }
        await load(accountId: accountId, messageId: messageId)
    }

    private func handle(_ event: CoreEvent) {
        if event.kind == .incomingMsg,
            let chatId = event.chatId,
            let msgId = event.msgId,
            msgId > 0,
            pendingLaunchWaiters[chatId] != nil
        {
            Task { [weak self] in
                await self?.checkIncomingLaunchCard(accountId: event.contextId, chatId: chatId, messageId: msgId)
            }
            return
        }

        if event.kind == .unknown("WebxdcStatusUpdate") || event.kind == .msgsChanged {
            if let msgId = event.msgId, msgId > 0 {
                let key = WebxdcStore.Key(accountId: event.contextId, messageId: msgId)
                if states[key] != nil || activeSessionKey == key {
                    Task { [weak self] in
                        await self?.load(accountId: event.contextId, messageId: msgId)
                    }
                } else if !pendingLaunchWaiters.isEmpty {
                    Task { [weak self] in
                        guard let self, let client = self.client,
                            let msg = try? await client.request(
                                "get_message", [event.contextId, msgId], as: ChatMessage.self),
                            self.pendingLaunchWaiters[msg.chatId] != nil
                        else { return }
                        await self.checkIncomingLaunchCard(
                            accountId: event.contextId, chatId: msg.chatId, messageId: msgId)
                    }
                }
            }
            return
        }

        guard event.kind == .webxdcRealtimeData,
            let msgId = event.msgId,
            let data = event.realtimeData
        else { return }

        let key = WebxdcStore.Key(accountId: event.contextId, messageId: msgId)
        guard key == activeSessionKey, let sid = activeSid else { return }

        if let jpeg = WebxdcRealtimeFrame.decodeJpeg(data), jpeg.sid == sid {
            guard jpeg.seq > lastInSeq else { return }
            lastInSeq = jpeg.seq
            let seqToAck = jpeg.seq
            decodeGeneration &+= 1
            let gen = decodeGeneration
            Task { [weak self] in
                let image = await Self.decodeJpegOffMain(jpeg.body)
                guard let self, self.decodeGeneration == gen, self.activeSessionKey == key else { return }
                if let image {
                    self.activeFrame = image
                    self.frameRevision &+= 1
                }
                await self.sendRealtimeJSON(["t": "ack", "n": Int(seqToAck)])
            }
            return
        }

        if let ctrl = WebxdcRealtimeFrame.decodeControl(data), ctrl.sid == sid {
            if let meta = ScreenModel.parseRealtimeMeta(ctrl.body) {
                activeMeta = meta
                frameRevision &+= 1
                return
            }
            if let obj = try? JSONSerialization.jsonObject(with: ctrl.body) as? [String: Any],
                obj["t"] as? String == "offer",
                let offerSDP = obj["sdp"] as? String,
                !offerSDP.isEmpty,
                offerSDP != lastHandledOfferSDP
            {
                lastHandledOfferSDP = offerSDP
                Task { [weak self] in
                    await self?.handleWebRTCOffer(offerSDP, key: key, sid: sid)
                }
            }
        }
    }

    private func handleWebRTCOffer(_ offerSDP: String, key: WebxdcStore.Key, sid: String) async {
        guard let client, activeSessionKey == key, activeSid == sid else { return }
        let servers = (try? await client.request("ice_servers", [key.accountId], as: [IceServer].self)) ?? []
        guard activeSessionKey == key, activeSid == sid else { return }
        rtcConnection?.close()
        let conn = ScreenRTCConnection(iceServers: servers)
        conn.onRemoteVideoTrack = { [weak self] track in
            guard let self, self.activeSessionKey == key, self.activeSid == sid else { return }
            self.activeVideoTrack = track
            self.frameRevision &+= 1
        }
        conn.onFailure = { [weak self] in
            guard let self, self.activeSessionKey == key else { return }
            self.rtcConnection?.close()
            self.rtcConnection = nil
            self.activeVideoTrack = nil
            self.frameRevision &+= 1
        }
        rtcConnection = conn
        do {
            let answerSDP = try await conn.makeAnswer(to: offerSDP)
            guard activeSessionKey == key, activeSid == sid else { return }
            await sendRealtimeJSON(["t": "answer", "sdp": answerSDP])
        } catch {
            // Fall back cleanly to 0x04 JPEG frames when WebRTC cannot negotiate.
            conn.close()
            if rtcConnection === conn { rtcConnection = nil }
        }
    }

    @concurrent private static func decodeJpegOffMain(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    @concurrent private static func decodeAndReduceOffMain(
        _ raw: String,
        initial: ScreenReducedState,
        lastSerial: Int
    ) async -> (state: ScreenReducedState, lastSerial: Int) {
        guard let data = raw.data(using: .utf8),
            let updates = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return (initial, lastSerial)
        }
        var maxSerial = lastSerial
        for u in updates {
            if let s = u["serial"] as? Int, s > maxSerial { maxSerial = s }
        }
        return (ScreenModel.reduce(updates, initial: initial), maxSerial)
    }

    private nonisolated static func generateSid() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
