import Chatmail
import Foundation
import Observation
import Security

/// Manages `webxdc-native` `terminal` v1 cards and live ephemeral PTY sessions over `webxdc_realtime`.
/// Terminal bytes stay strictly in memory for the active viewer and are never persisted or shown in chat bubbles.
@MainActor @Observable final class TerminalStore {
    static let shared = TerminalStore()

    private var states: [WebxdcStore.Key: TerminalReducedState] = [:]
    private var loadedKeys: Set<WebxdcStore.Key> = []
    private(set) var revision = 0

    private(set) var activeSessionKey: WebxdcStore.Key?
    private(set) var activeSid: String?
    private(set) var activeExitCode: Int?

    @ObservationIgnored var onOutputData: ((Data) -> Void)?
    @ObservationIgnored var onReset: ((Int, Int) -> Void)?
    @ObservationIgnored var onSizeChanged: ((Int, Int) -> Void)?

    @ObservationIgnored private var lastSerials: [WebxdcStore.Key: Int] = [:]
    @ObservationIgnored private var loads: [WebxdcStore.Key: Coalescer] = [:]
    @ObservationIgnored private var overflowRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var generations: [WebxdcStore.Key: Int] = [:]
    @ObservationIgnored private var outControlSeq: UInt32 = 0
    @ObservationIgnored private var outInputSeq: UInt32 = 0
    @ObservationIgnored private var lastOutSeq: UInt32?
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    private struct PendingLaunchWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Int?, Never>
        let timeout: Task<Void, Never>
    }

    @ObservationIgnored private var pendingLaunchWaiters: [PresenceStore.ChatKey: PendingLaunchWaiter] = [:]
    @ObservationIgnored private var client: (any CoreClient)?
    @ObservationIgnored private var events: EventDispatcher?
    @ObservationIgnored private var token: UUID?

    init() {}

    func bind(client: any CoreClient) {
        self.client = client
    }

    func attach(client: any CoreClient, events: EventDispatcher) {
        guard self.events !== events else { return }
        if let token { self.events?.unregister(token) }
        stopLiveSession(sendDisconnect: false)
        cancelAllLaunchWaiters()
        states.removeAll()
        loadedKeys.removeAll()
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
            stopLiveSession(sendDisconnect: false)
        }
        cancelLaunchWaiters(accountId: accountId)
        states = states.filter { $0.key.accountId != accountId }
        loadedKeys = loadedKeys.filter { $0.accountId != accountId }
        lastSerials = lastSerials.filter { $0.key.accountId != accountId }
        loads = loads.filter { $0.key.accountId != accountId }
        generations = generations.filter { $0.key.accountId != accountId }
        revision &+= 1
    }

    private func cancelAllLaunchWaiters() {
        let waiters = Array(pendingLaunchWaiters.values)
        pendingLaunchWaiters.removeAll()
        for waiter in waiters {
            waiter.timeout.cancel()
            waiter.continuation.resume(returning: nil)
        }
    }

    private func cancelLaunchWaiters(accountId: Int) {
        let keys = pendingLaunchWaiters.keys.filter { $0.accountId == accountId }
        for key in keys {
            if let waiter = pendingLaunchWaiters.removeValue(forKey: key) {
                waiter.timeout.cancel()
                waiter.continuation.resume(returning: nil)
            }
        }
    }

    private func resolveLaunchWaiter(key: PresenceStore.ChatKey, id: UUID? = nil, returning value: Int?) {
        guard let current = pendingLaunchWaiters[key] else { return }
        if let id, current.id != id { return }
        pendingLaunchWaiters.removeValue(forKey: key)
        current.timeout.cancel()
        current.continuation.resume(returning: value)
    }

    func state(accountId: Int, messageId: Int) -> TerminalReducedState? {
        states[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    func hasCompletedLoad(accountId: Int, messageId: Int) -> Bool {
        loadedKeys.contains(WebxdcStore.Key(accountId: accountId, messageId: messageId))
    }

    func requestSession(
        command: String = "/terminal",
        accountId: Int,
        chatId: Int
    ) async -> Int? {
        guard let client else { return nil }
        let chatKey = PresenceStore.ChatKey(accountId: accountId, chatId: chatId)
        resolveLaunchWaiter(key: chatKey, returning: nil)

        let requestId = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let timeout = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .seconds(12))
                    } catch {
                        return
                    }
                    self?.resolveLaunchWaiter(key: chatKey, id: requestId, returning: nil)
                }
                pendingLaunchWaiters[chatKey] = PendingLaunchWaiter(
                    id: requestId, continuation: cont, timeout: timeout)
                Task { [weak self] in
                    do {
                        _ = try await client.request(
                            "send_msg", [accountId, chatId, MessageData(text: command)], as: Int.self)
                    } catch {
                        self?.resolveLaunchWaiter(key: chatKey, id: requestId, returning: nil)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveLaunchWaiter(key: chatKey, id: requestId, returning: nil)
            }
        }
    }

    private func checkIncomingLaunchCard(accountId: Int, chatId: Int, messageId: Int) async {
        let chatKey = PresenceStore.ChatKey(accountId: accountId, chatId: chatId)
        guard let client, let expectedId = pendingLaunchWaiters[chatKey]?.id else { return }
        guard let msg = try? await client.request("get_message", [accountId, messageId], as: ChatMessage.self),
            !msg.isOutgoing,
            msg.viewType == "Webxdc"
        else { return }
        let nativeType = await WebxdcNativeStore.shared.load(
            accountId: accountId, messageId: messageId, file: msg.file)
        guard nativeType == .terminalV1 else { return }
        await load(accountId: accountId, messageId: messageId)
        guard let snap = state(accountId: accountId, messageId: messageId)?.snapshot,
            !snap.state.isTerminal
        else { return }
        resolveLaunchWaiter(key: chatKey, id: expectedId, returning: messageId)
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
                if loads[key] === reload, (generations[key] ?? 0) == startedGen, loadedKeys.insert(key).inserted {
                    revision &+= 1
                }
                return
            }
            guard loads[key] === reload, (generations[key] ?? 0) == startedGen else { return }
            let decoded = await Self.decodeAndReduceOffMain(json, initial: baseState, lastSerial: sinceSerial)
            guard loads[key] === reload, (generations[key] ?? 0) == startedGen else { return }
            lastSerials[key] = decoded.lastSerial
            let insertedLoad = loadedKeys.insert(key).inserted
            if states[key] != decoded.state {
                states[key] = decoded.state
                revision &+= 1
                if key == activeSessionKey, decoded.state.snapshot?.state.isTerminal == true {
                    activeExitCode = decoded.state.snapshot?.exitCode
                    stopLiveSession(sendDisconnect: false)
                }
            } else if insertedLoad {
                revision &+= 1
            }
        }.value
    }

    func sendAction(_ action: TerminalAction, accountId: Int, messageId: Int) async {
        guard let client else { return }
        let env = TerminalModel.actionEnvelope(action)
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

    func startLiveSession(
        accountId: Int,
        messageId: Int,
        mode: TerminalMode,
        cols: Int,
        rows: Int
    ) async {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        stopLiveSession(sendDisconnect: activeSessionKey != nil && activeSessionKey != key)

        let sid = Self.generateSid()
        activeSessionKey = key
        activeSid = sid
        activeExitCode = nil
        outControlSeq = 0
        outInputSeq = 0
        lastOutSeq = nil

        let clampedCols = max(TerminalModel.minCols, min(TerminalModel.maxCols, cols))
        let clampedRows = max(TerminalModel.minRows, min(TerminalModel.maxRows, rows))

        await sendAction(
            .connect(sid: sid, mode: mode, cols: clampedCols, rows: clampedRows),
            accountId: accountId,
            messageId: messageId
        )

        if let client {
            _ = try? await client.request(
                "send_webxdc_realtime_advertisement", [accountId, messageId], as: CoreNull.self)
        }

        await sendRealtimeJSON(["t": "hello"])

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

    func stopLiveSession(sendDisconnect: Bool) {
        pingTask?.cancel()
        pingTask = nil
        let key = activeSessionKey
        let sid = activeSid
        activeSessionKey = nil
        activeSid = nil
        lastOutSeq = nil
        if sendDisconnect, let key, let sid {
            Task { [weak self] in
                await self?.sendAction(.disconnect(sid: sid), accountId: key.accountId, messageId: key.messageId)
            }
        }
    }

    func sendInput(_ data: Data) {
        guard !data.isEmpty,
            let key = activeSessionKey,
            let sid = activeSid,
            let snap = states[key]?.snapshot,
            snap.state == .active,
            snap.mode == .control,
            snap.sid == sid,
            let client
        else { return }

        let chunkLimit = 16_384
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkLimit, data.count)
            let chunk = Data(data[offset..<end])
            offset = end
            outInputSeq &+= 1
            let seq = outInputSeq
            guard let frame = WebxdcRealtimeFrame.encodeTerminalInput(sidHex: sid, seq: seq, body: chunk) else {
                continue
            }
            Task {
                _ = try? await client.request(
                    "send_webxdc_realtime_data", [key.accountId, key.messageId, Array(frame)], as: CoreNull.self)
            }
        }
    }

    func sendResize(cols: Int, rows: Int) {
        let clampedCols = max(TerminalModel.minCols, min(TerminalModel.maxCols, cols))
        let clampedRows = max(TerminalModel.minRows, min(TerminalModel.maxRows, rows))
        Task { [weak self] in
            await self?.sendRealtimeJSON(["t": "resize", "cols": clampedCols, "rows": clampedRows])
        }
    }

    func requestRedraw() {
        Task { [weak self] in
            await self?.sendRealtimeJSON(["t": "redraw"])
        }
    }

    func sendRealtimeJSON(_ payload: [String: Any]) async {
        guard let key = activeSessionKey, let sid = activeSid, let client,
            let json = try? JSONSerialization.data(withJSONObject: payload)
        else { return }
        outControlSeq &+= 1
        guard let frame = WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: outControlSeq, body: json) else {
            return
        }
        _ = try? await client.request(
            "send_webxdc_realtime_data", [key.accountId, key.messageId, Array(frame)], as: CoreNull.self)
    }

    func handle(_ event: CoreEvent) {
        if event.kind == .overflow {
            let keys = Array(Set(states.keys).union(loads.keys))
            guard !keys.isEmpty else { return }
            overflowRefreshTask?.cancel()
            overflowRefreshTask = Task { [weak self] in
                for key in keys {
                    guard let self, !Task.isCancelled else { return }
                    await self.load(accountId: key.accountId, messageId: key.messageId)
                }
            }
            return
        }
        if event.kind == .incomingMsg,
            let chatId = event.chatId,
            let msgId = event.msgId,
            msgId > 0,
            pendingLaunchWaiters[PresenceStore.ChatKey(accountId: event.contextId, chatId: chatId)] != nil
        {
            Task { [weak self] in
                await self?.checkIncomingLaunchCard(accountId: event.contextId, chatId: chatId, messageId: msgId)
            }
            return
        }

        if event.kind == .unknown("WebxdcStatusUpdate") || event.kind == .msgsChanged {
            if let msgId = event.msgId, msgId > 0 {
                let key = WebxdcStore.Key(accountId: event.contextId, messageId: msgId)
                if loads[key] != nil || states[key] != nil || activeSessionKey == key {
                    Task { [weak self] in
                        await self?.load(accountId: event.contextId, messageId: msgId)
                    }
                } else if pendingLaunchWaiters.keys.contains(where: { $0.accountId == event.contextId }) {
                    Task { [weak self] in
                        guard let self, let client = self.client,
                            let msg = try? await client.request(
                                "get_message", [event.contextId, msgId], as: ChatMessage.self),
                            self.pendingLaunchWaiters[
                                PresenceStore.ChatKey(accountId: event.contextId, chatId: msg.chatId)
                            ] != nil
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

        if let outFrame = WebxdcRealtimeFrame.decodeTerminalOutput(data), outFrame.sid == sid {
            if let prev = lastOutSeq {
                if outFrame.seq <= prev { return }
                if outFrame.seq > prev + 1 {
                    requestRedraw()
                }
            }
            lastOutSeq = outFrame.seq
            onOutputData?(outFrame.body)
            return
        }

        if let ctrl = WebxdcRealtimeFrame.decodeControl(data), ctrl.sid == sid,
            let parsed = TerminalModel.parseRealtimeControl(ctrl.body)
        {
            switch parsed {
            case .ping:
                Task { [weak self] in await self?.sendRealtimeJSON(["t": "pong"]) }
            case .pong, .ack:
                break
            case .reset(let cols, let rows):
                lastOutSeq = nil
                onReset?(cols, rows)
            case .size(let cols, let rows):
                onSizeChanged?(cols, rows)
            case .exit(let code):
                activeExitCode = code
                revision &+= 1
            }
        }
    }

    @concurrent private static func decodeAndReduceOffMain(
        _ raw: String,
        initial: TerminalReducedState,
        lastSerial: Int
    ) async -> (state: TerminalReducedState, lastSerial: Int) {
        guard let data = raw.data(using: .utf8),
            let updates = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return (initial, lastSerial)
        }
        var maxSerial = lastSerial
        for u in updates {
            if let s = u["serial"] as? Int, s > maxSerial { maxSerial = s }
        }
        return (TerminalModel.reduce(updates, initial: initial), maxSerial)
    }

    private nonisolated static func generateSid() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
