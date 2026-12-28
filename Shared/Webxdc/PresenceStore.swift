import Chatmail
import Foundation
import Observation

/// Manages ephemeral `webxdc-native` `presence` v1 state over `webxdc_realtime` (Iroh) per chat.
@MainActor @Observable final class PresenceStore {
    static let shared = PresenceStore()

    private static let nativeChatsDefaultsKey = "digues.webxdcNative.botChats.v1"

    struct ChatKey: Hashable, Sendable {
        let accountId: Int
        let chatId: Int

        var storageKey: String { "\(accountId):\(chatId)" }
    }

    struct ActivePresence: Sendable, Equatable {
        let kind: PresenceKind
        let label: String?
        let actor: String?
        let ttlMs: Int
        let receivedAt: Date

        var displayText: String? {
            if let label, !label.isEmpty { return label }
            return kind.localizedFallbackLabel
        }
    }

    private struct ChannelBinding {
        let chatKey: ChatKey
        let isBot: Bool
        let isGroup: Bool
    }

    private var activeByChat: [ChatKey: ActivePresence] = [:]
    private var nativeFlagByChat: [ChatKey: Bool] = [:]
    @ObservationIgnored private var reducersByChat: [ChatKey: PresenceFrameReducer] = [:]
    @ObservationIgnored private var expiryTasks: [ChatKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var syncCoalescers: [ChatKey: Coalescer] = [:]
    @ObservationIgnored private var activeChatIds: Set<ChatKey> = []
    @ObservationIgnored private var bindingsByMessage: [WebxdcStore.Key: ChannelBinding] = [:]
    @ObservationIgnored private var anchorMsgIdByChat: [ChatKey: Int] = [:]
    @ObservationIgnored private var advertisedAtByMessage: [WebxdcStore.Key: Date] = [:]
    @ObservationIgnored private var secondAdvertiseTasks: [WebxdcStore.Key: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastFrameAtByChat: [ChatKey: Date] = [:]
    @ObservationIgnored private var avatarIngestTasks: [ChatKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestedDownloads: Set<WebxdcStore.Key> = []
    @ObservationIgnored private var inFlightDownloads: Set<WebxdcStore.Key> = []
    @ObservationIgnored private var pendingDownloadQueue: [ChatKey: [Int]] = [:]
    @ObservationIgnored private var downloadTasks: [ChatKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var client: (any CoreClient)?
    @ObservationIgnored private var events: EventDispatcher?
    @ObservationIgnored private var token: UUID?
    @ObservationIgnored private var networkObserver: NSObjectProtocol?

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.nativeChatsDefaultsKey) {
            for raw in saved {
                let parts = raw.split(separator: ":")
                if parts.count == 2, let accountId = Int(parts[0]), let chatId = Int(parts[1]) {
                    nativeFlagByChat[ChatKey(accountId: accountId, chatId: chatId)] = true
                }
            }
        }
    }

    func attach(client: any CoreClient, events: EventDispatcher) {
        guard self.events !== events else { return }
        if let token { self.events?.unregister(token) }
        if let networkObserver { NotificationCenter.default.removeObserver(networkObserver) }
        self.client = client
        self.events = events
        token = events.register { [weak self] in self?.handle($0) }
        networkObserver = NotificationCenter.default.addObserver(
            forName: AppModel.networkStarted, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleNetworkRestarted()
            }
        }
    }

    func forget(accountId: Int) {
        activeByChat = activeByChat.filter { $0.key.accountId != accountId }
        nativeFlagByChat = nativeFlagByChat.filter { $0.key.accountId != accountId }
        persistNativeFlags()
        reducersByChat = reducersByChat.filter { $0.key.accountId != accountId }
        for (key, task) in expiryTasks where key.accountId == accountId { task.cancel() }
        expiryTasks = expiryTasks.filter { $0.key.accountId != accountId }
        for (key, task) in avatarIngestTasks where key.accountId == accountId { task.cancel() }
        avatarIngestTasks = avatarIngestTasks.filter { $0.key.accountId != accountId }
        for (key, task) in downloadTasks where key.accountId == accountId { task.cancel() }
        downloadTasks = downloadTasks.filter { $0.key.accountId != accountId }
        pendingDownloadQueue = pendingDownloadQueue.filter { $0.key.accountId != accountId }
        inFlightDownloads = inFlightDownloads.filter { $0.accountId != accountId }
        requestedDownloads = requestedDownloads.filter { $0.accountId != accountId }
        for (key, task) in secondAdvertiseTasks where key.accountId == accountId { task.cancel() }
        secondAdvertiseTasks = secondAdvertiseTasks.filter { $0.key.accountId != accountId }
        syncCoalescers = syncCoalescers.filter { $0.key.accountId != accountId }
        activeChatIds = activeChatIds.filter { $0.accountId != accountId }
        bindingsByMessage = bindingsByMessage.filter { $0.key.accountId != accountId }
        anchorMsgIdByChat = anchorMsgIdByChat.filter { $0.key.accountId != accountId }
        advertisedAtByMessage = advertisedAtByMessage.filter { $0.key.accountId != accountId }
        lastFrameAtByChat = lastFrameAtByChat.filter { $0.key.accountId != accountId }
    }

    func active(accountId: Int, chatId: Int) -> ActivePresence? {
        activeByChat[ChatKey(accountId: accountId, chatId: chatId)]
    }

    /// Persisted capability flag so frame 0 already knows whether a 1:1 bot supports `webxdc-native`.
    func hasNativeSupport(accountId: Int, chatId: Int) -> Bool {
        nativeFlagByChat[ChatKey(accountId: accountId, chatId: chatId)] == true
    }

    func markNativeSupported(accountId: Int, chatId: Int) {
        let key = ChatKey(accountId: accountId, chatId: chatId)
        guard nativeFlagByChat[key] != true else { return }
        nativeFlagByChat[key] = true
        persistNativeFlags()
    }

    /// Discovers the dedicated `.presence.xdc` anchor (never advertising `ask` cards or large `.avatar.xdc` packs)
    /// and ingests `.avatar.xdc` packs in a separate task so avatar decoding never delays joining.
    func syncBotChat(accountId: Int, chatId: Int, isBot: Bool, isGroup: Bool) {
        guard isBot, !isGroup, let client else { return }
        let chatKey = ChatKey(accountId: accountId, chatId: chatId)
        activeChatIds.insert(chatKey)
        let coalescer = syncCoalescers[chatKey] ?? Coalescer()
        syncCoalescers[chatKey] = coalescer

        coalescer.run { [weak self] in
            guard let self, self.activeChatIds.contains(chatKey) else { return }
            guard
                let mediaIds = try? await client.request(
                    "get_chat_media", [accountId, chatId, "Webxdc", nil as String?, nil as String?], as: [Int].self),
                !mediaIds.isEmpty,
                self.activeChatIds.contains(chatKey)
            else { return }

            // Scan newest-first in batches so an old dedicated `.presence.xdc` anchor is never lost behind ask cards.
            let orderedIds = Array(mediaIds.reversed())
            var presenceAnchorId: Int?
            var avatarCandidates: [ChatMessage] = []
            var foundAnyNative = false

            var offset = 0
            while offset < orderedIds.count && (presenceAnchorId == nil || avatarCandidates.isEmpty) {
                let batch = Array(orderedIds[offset..<min(offset + 32, orderedIds.count)])
                offset += batch.count
                guard
                    let byId = try? await client.getMessages(accountId: accountId, messageIds: batch),
                    self.activeChatIds.contains(chatKey)
                else { return }

                for id in batch {
                    guard case .message(let message) = byId[id], !message.isOutgoing else { continue }
                    let resolved = await WebxdcNativeStore.shared.load(
                        accountId: accountId, messageId: message.id, file: message.file)
                    guard self.activeChatIds.contains(chatKey) else { return }
                    guard let resolved else { continue }
                    foundAnyNative = true
                    if resolved == .presenceV1, presenceAnchorId == nil {
                        presenceAnchorId = message.id
                    } else if resolved == .botAvatarV1, avatarCandidates.count < 4 {
                        avatarCandidates.append(message)
                    }
                }
            }

            if foundAnyNative {
                self.markNativeSupported(accountId: accountId, chatId: chatId)
            }

            if let anchorId = presenceAnchorId {
                await self.bindAndAdvertise(
                    chatKey: chatKey, messageId: anchorId, isBot: isBot, isGroup: isGroup, force: false)
            }

            // Decode/ingest avatar packs independently so heavy WebP/Lottie decoding never blocks realtime join.
            guard self.activeChatIds.contains(chatKey), !avatarCandidates.isEmpty else { return }
            self.avatarIngestTasks[chatKey]?.cancel()
            self.avatarIngestTasks[chatKey] = Task {
                for avatarMsg in avatarCandidates {
                    guard !Task.isCancelled else { return }
                    await BotAvatarStore.shared.ingest(
                        accountId: accountId,
                        chatId: chatId,
                        messageId: avatarMsg.id,
                        file: avatarMsg.file,
                        isOutgoing: false,
                        isOneToOne: true,
                        isPeerBot: true
                    )
                }
            }
        }
    }

    /// Triggers bounded, session-deduped downloads for pending `webxdc-native` pre-messages in a 1:1 bot chat.
    func downloadPendingNativePacks(accountId: Int, chatId: Int, messageIds: Set<Int>) {
        guard let client, !messageIds.isEmpty else { return }
        let chatKey = ChatKey(accountId: accountId, chatId: chatId)
        let eligible = Array(
            messageIds
                .sorted(by: >)
                .filter { id in
                    let key = WebxdcStore.Key(accountId: accountId, messageId: id)
                    return !requestedDownloads.contains(key) && !inFlightDownloads.contains(key)
                }
                .prefix(4)
        )
        guard !eligible.isEmpty else { return }
        var queue = pendingDownloadQueue[chatKey] ?? []
        for id in eligible where !queue.contains(id) {
            queue.append(id)
        }
        pendingDownloadQueue[chatKey] = queue
        guard downloadTasks[chatKey] == nil else { return }
        downloadTasks[chatKey] = Task { [weak self] in
            defer { self?.downloadTasks.removeValue(forKey: chatKey) }
            while let self, !Task.isCancelled {
                guard var queue = self.pendingDownloadQueue[chatKey], !queue.isEmpty else {
                    self.pendingDownloadQueue.removeValue(forKey: chatKey)
                    return
                }
                let id = queue.removeFirst()
                self.pendingDownloadQueue[chatKey] = queue
                let key = WebxdcStore.Key(accountId: accountId, messageId: id)
                guard !self.requestedDownloads.contains(key), !self.inFlightDownloads.contains(key) else { continue }
                self.inFlightDownloads.insert(key)
                do {
                    try await client.downloadFullMessage(accountId: accountId, messageId: id)
                    self.inFlightDownloads.remove(key)
                    if !Task.isCancelled {
                        self.requestedDownloads.insert(key)
                    }
                } catch {
                    // Transient failure or cancellation leaves the id eligible for retry on the next visit.
                    self.inFlightDownloads.remove(key)
                }
            }
        }
    }

    /// Leaves active `webxdc_realtime` channels for a chat when leaving the conversation.
    func leave(accountId: Int, chatId: Int) {
        let chatKey = ChatKey(accountId: accountId, chatId: chatId)
        activeChatIds.remove(chatKey)
        expiryTasks.removeValue(forKey: chatKey)?.cancel()
        avatarIngestTasks.removeValue(forKey: chatKey)?.cancel()
        downloadTasks.removeValue(forKey: chatKey)?.cancel()
        pendingDownloadQueue.removeValue(forKey: chatKey)
        activeByChat.removeValue(forKey: chatKey)

        let anchorId = anchorMsgIdByChat.removeValue(forKey: chatKey)
        if let anchorId {
            let msgKey = WebxdcStore.Key(accountId: accountId, messageId: anchorId)
            bindingsByMessage.removeValue(forKey: msgKey)
            advertisedAtByMessage.removeValue(forKey: msgKey)
            secondAdvertiseTasks.removeValue(forKey: msgKey)?.cancel()
        }
        guard let client, let anchorId else { return }
        Task { [weak self] in
            guard self?.activeChatIds.contains(chatKey) != true else { return }
            _ = try? await client.request("leave_webxdc_realtime", [accountId, anchorId], as: CoreNull.self)
        }
    }

    /// Applies a validated presence event (used by incoming realtime frames and tests).
    func apply(event: PresenceEvent, accountId: Int, chatId: Int) {
        let chatKey = ChatKey(accountId: accountId, chatId: chatId)
        lastFrameAtByChat[chatKey] = Date()
        expiryTasks.removeValue(forKey: chatKey)?.cancel()

        if event.kind == .idle {
            activeByChat.removeValue(forKey: chatKey)
            return
        }

        let active = ActivePresence(
            kind: event.kind,
            label: event.label,
            actor: event.actor,
            ttlMs: event.ttlMs,
            receivedAt: Date()
        )
        activeByChat[chatKey] = active

        expiryTasks[chatKey] = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(event.ttlMs))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            if self.activeByChat[chatKey] == active {
                self.activeByChat.removeValue(forKey: chatKey)
            }
            self.expiryTasks.removeValue(forKey: chatKey)
        }
    }

    /// On iOS foreground / IO restart, core destroyed Iroh and generated a new Node ID; clear cached advertisements
    /// and immediately rejoin every currently visible bot chat.
    private func handleNetworkRestarted() {
        advertisedAtByMessage.removeAll()
        for task in secondAdvertiseTasks.values { task.cancel() }
        secondAdvertiseTasks.removeAll()

        let visibleBindings = activeChatIds.compactMap { chatKey -> (ChatKey, Int, ChannelBinding)? in
            guard let anchorId = anchorMsgIdByChat[chatKey],
                let binding = bindingsByMessage[WebxdcStore.Key(accountId: chatKey.accountId, messageId: anchorId)]
            else { return nil }
            return (chatKey, anchorId, binding)
        }
        guard !visibleBindings.isEmpty else { return }
        Task { [weak self] in
            // Brief yield so `startIOForAllAccounts()` finishes spinning up core IO before advertising.
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self else { return }
            for (chatKey, msgId, binding) in visibleBindings
            where self.activeChatIds.contains(chatKey) && self.anchorMsgIdByChat[chatKey] == msgId {
                await self.bindAndAdvertise(
                    chatKey: chatKey, messageId: msgId, isBot: binding.isBot, isGroup: binding.isGroup, force: true)
            }
        }
    }

    private func bindAndAdvertise(
        chatKey: ChatKey, messageId: Int, isBot: Bool, isGroup: Bool, force: Bool
    ) async {
        guard let client, activeChatIds.contains(chatKey) else { return }
        if let oldId = anchorMsgIdByChat[chatKey], oldId != messageId {
            let oldKey = WebxdcStore.Key(accountId: chatKey.accountId, messageId: oldId)
            bindingsByMessage.removeValue(forKey: oldKey)
            advertisedAtByMessage.removeValue(forKey: oldKey)
            secondAdvertiseTasks.removeValue(forKey: oldKey)?.cancel()
            _ = try? await client.request("leave_webxdc_realtime", [chatKey.accountId, oldId], as: CoreNull.self)
            guard activeChatIds.contains(chatKey) else { return }
        }

        let msgKey = WebxdcStore.Key(accountId: chatKey.accountId, messageId: messageId)
        bindingsByMessage[msgKey] = ChannelBinding(chatKey: chatKey, isBot: isBot, isGroup: isGroup)
        anchorMsgIdByChat[chatKey] = messageId

        let now = Date()
        if !force, let last = advertisedAtByMessage[msgKey], now.timeIntervalSince(last) < 60 {
            return
        }

        do {
            _ = try await client.request(
                "send_webxdc_realtime_advertisement", [chatKey.accountId, messageId], as: CoreNull.self)
            guard activeChatIds.contains(chatKey), anchorMsgIdByChat[chatKey] == messageId else { return }
            advertisedAtByMessage[msgKey] = Date()
        } catch {
            return
        }

        // Core's `get_node_addr` can read `home_relay == None` right after Iroh boots; send one follow-up
        // advertisement 3s later if no frame has arrived yet so the peer receives a reachable relay URL.
        let advertisedAt = Date()
        secondAdvertiseTasks[msgKey]?.cancel()
        secondAdvertiseTasks[msgKey] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, !Task.isCancelled, self.activeChatIds.contains(chatKey),
                self.anchorMsgIdByChat[chatKey] == messageId
            else { return }
            if let lastFrame = self.lastFrameAtByChat[chatKey], lastFrame >= advertisedAt { return }
            do {
                _ = try await client.request(
                    "send_webxdc_realtime_advertisement", [chatKey.accountId, messageId], as: CoreNull.self)
                guard !Task.isCancelled, self.activeChatIds.contains(chatKey),
                    self.anchorMsgIdByChat[chatKey] == messageId
                else { return }
                self.advertisedAtByMessage[msgKey] = Date()
            } catch {
                // Keep the previous timestamp so a later sync can retry.
            }
        }
    }

    private func persistNativeFlags() {
        let keys = nativeFlagByChat.compactMap { $0.value ? $0.key.storageKey : nil }.sorted()
        UserDefaults.standard.set(keys, forKey: Self.nativeChatsDefaultsKey)
    }

    private func handle(_ event: CoreEvent) {
        if event.kind == .webxdcRealtimeAdvertisementReceived, let messageId = event.msgId {
            // Bot may have restarted with a new Iroh identity; reciprocate once per 10s so the bot learns our NodeAddr.
            let msgKey = WebxdcStore.Key(accountId: event.contextId, messageId: messageId)
            guard let binding = bindingsByMessage[msgKey], activeChatIds.contains(binding.chatKey) else { return }
            let now = Date()
            if let last = advertisedAtByMessage[msgKey], now.timeIntervalSince(last) < 10 { return }
            advertisedAtByMessage[msgKey] = now
            Task { [weak self] in
                guard let self, let client = self.client, self.activeChatIds.contains(binding.chatKey) else { return }
                _ = try? await client.request(
                    "send_webxdc_realtime_advertisement", [event.contextId, messageId], as: CoreNull.self)
            }
            return
        }

        guard event.kind == .webxdcRealtimeData,
            let messageId = event.msgId,
            let data = event.realtimeData
        else { return }
        let msgKey = WebxdcStore.Key(accountId: event.contextId, messageId: messageId)
        guard let binding = bindingsByMessage[msgKey] else { return }

        var reducer = reducersByChat[binding.chatKey] ?? PresenceFrameReducer()
        guard let parsed = reducer.apply(data, isBot: binding.isBot, isGroup: binding.isGroup) else { return }
        reducersByChat[binding.chatKey] = reducer
        apply(event: parsed, accountId: binding.chatKey.accountId, chatId: binding.chatKey.chatId)
    }
}
