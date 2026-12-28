import Chatmail
import Foundation
import Observation

/// Loads, caches, and updates `webxdc-native` `bot-config` v1 cards over core RPC without launching a WebView.
@MainActor @Observable final class BotConfigStore {
    static let shared = BotConfigStore()

    struct ChatKey: Hashable, Sendable {
        let accountId: Int
        let chatId: Int
    }

    private static let maxTrackedCards = 64

    private var states: [WebxdcStore.Key: BotConfigReducedState] = [:]
    private var latestByChat: [ChatKey: Int] = [:]
    private var chatByKey: [WebxdcStore.Key: Int] = [:]
    private var errors: [WebxdcStore.Key: String] = [:]
    @ObservationIgnored private var lastSerials: [WebxdcStore.Key: Int] = [:]
    @ObservationIgnored private var accessOrder: [WebxdcStore.Key] = []
    @ObservationIgnored private var loads: [WebxdcStore.Key: Coalescer] = [:]
    @ObservationIgnored private var accountRefreshes: [Int: Coalescer] = [:]
    @ObservationIgnored private var generations: [WebxdcStore.Key: Int] = [:]
    @ObservationIgnored private var accountGenerations: [Int: Int] = [:]
    @ObservationIgnored private var client: (any CoreClient)?
    @ObservationIgnored private var events: EventDispatcher?
    @ObservationIgnored private var token: UUID?

    init() {}

    func attach(client: any CoreClient, events: EventDispatcher) {
        guard self.events !== events else { return }
        if let token { self.events?.unregister(token) }
        states.removeAll()
        latestByChat.removeAll()
        chatByKey.removeAll()
        errors.removeAll()
        lastSerials.removeAll()
        accessOrder.removeAll()
        loads.removeAll()
        accountRefreshes.removeAll()
        generations.removeAll()
        self.client = client
        self.events = events
        token = events.register { [weak self] in self?.handle($0) }
    }

    func forget(accountId: Int) {
        accountGenerations[accountId, default: 0] += 1
        states = states.filter { $0.key.accountId != accountId }
        latestByChat = latestByChat.filter { $0.key.accountId != accountId }
        chatByKey = chatByKey.filter { $0.key.accountId != accountId }
        errors = errors.filter { $0.key.accountId != accountId }
        lastSerials = lastSerials.filter { $0.key.accountId != accountId }
        accessOrder.removeAll { $0.accountId == accountId }
        loads = loads.filter { $0.key.accountId != accountId }
        generations = generations.filter { $0.key.accountId != accountId }
        accountRefreshes[accountId] = nil
        let prefix = "digues.botConfig.latest.\(accountId)."
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func touch(_ key: WebxdcStore.Key) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
        while accessOrder.count > Self.maxTrackedCards {
            let evicted = accessOrder.removeFirst()
            states.removeValue(forKey: evicted)
            chatByKey.removeValue(forKey: evicted)
            errors.removeValue(forKey: evicted)
            lastSerials.removeValue(forKey: evicted)
            loads.removeValue(forKey: evicted)
            generations.removeValue(forKey: evicted)
        }
    }

    func state(accountId: Int, messageId: Int) -> BotConfigReducedState? {
        states[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    private nonisolated static func persistedKey(accountId: Int, chatId: Int) -> String {
        "digues.botConfig.latest.\(accountId).\(chatId)"
    }

    func latestMessageId(accountId: Int, chatId: Int) -> Int? {
        if let cached = latestByChat[ChatKey(accountId: accountId, chatId: chatId)] {
            return cached
        }
        let stored = UserDefaults.standard.integer(forKey: Self.persistedKey(accountId: accountId, chatId: chatId))
        return stored > 0 ? stored : nil
    }

    func errorMessage(accountId: Int, messageId: Int) -> String? {
        errors[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    func load(
        accountId: Int, chatId: Int? = nil, messageId: Int, client overrideClient: (any CoreClient)? = nil
    ) async {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        if let chatId { chatByKey[key] = chatId }
        guard let activeClient = overrideClient ?? client else { return }
        touch(key)
        let reload = loads[key] ?? Coalescer()
        loads[key] = reload
        await reload.run { [self] in
            let startedGen = generations[key] ?? 0
            let sinceSerial = lastSerials[key] ?? 0
            let baseState = sinceSerial > 0 ? (states[key] ?? .empty) : .empty
            guard loads[key] === reload,
                let json = try? await activeClient.request(
                    "get_webxdc_status_updates", [accountId, messageId, sinceSerial], as: String.self),
                loads[key] === reload,
                (generations[key] ?? 0) == startedGen
            else { return }
            let result = await Self.decodeAndReduceOffMain(json, initial: baseState, lastSerial: sinceSerial)
            guard loads[key] === reload, (generations[key] ?? 0) == startedGen else { return }
            lastSerials[key] = result.lastSerial
            if states[key] != result.state {
                states[key] = result.state
            }
            if let resolvedChatId = chatId ?? chatByKey[key] {
                let chatKey = ChatKey(accountId: accountId, chatId: resolvedChatId)
                let udKey = Self.persistedKey(accountId: accountId, chatId: resolvedChatId)
                if let snap = result.state.snapshot, snap.state == .open {
                    if (latestByChat[chatKey] ?? 0) <= messageId {
                        latestByChat[chatKey] = messageId
                        UserDefaults.standard.set(messageId, forKey: udKey)
                    }
                } else {
                    if latestByChat[chatKey] == messageId {
                        latestByChat[chatKey] = nil
                    }
                    if UserDefaults.standard.integer(forKey: udKey) == messageId {
                        UserDefaults.standard.removeObject(forKey: udKey)
                    }
                }
            }
        }.value
    }

    /// Scans recent incoming WebXDC messages in a 1:1 bot chat to discover and load any open `bot-config` card
    /// even when its bubble has not been scrolled onto screen yet.
    func discoverLatest(in messages: [ChatMessage], accountId: Int, chatId: Int) async -> Int? {
        let chatKey = ChatKey(accountId: accountId, chatId: chatId)
        if let existing = latestByChat[chatKey],
            states[WebxdcStore.Key(accountId: accountId, messageId: existing)]?.snapshot?.state == .open
        {
            return existing
        }
        let udKey = Self.persistedKey(accountId: accountId, chatId: chatId)
        let persisted = UserDefaults.standard.integer(forKey: udKey)
        if persisted > 0, let client {
            if let msg = try? await client.getMessage(accountId: accountId, messageId: persisted) {
                if msg.chatId == chatId && !msg.isOutgoing && msg.viewType == "Webxdc" {
                    await load(accountId: accountId, chatId: chatId, messageId: persisted)
                    if let loaded = latestByChat[chatKey],
                        states[WebxdcStore.Key(accountId: accountId, messageId: loaded)]?.snapshot?.state == .open
                    {
                        return loaded
                    }
                } else {
                    UserDefaults.standard.removeObject(forKey: udKey)
                }
            }
            // Keep persisted key on transient RPC read failure instead of discarding it.
        }
        let candidates = messages.reversed().filter { msg in
            !msg.isOutgoing && msg.viewType == "Webxdc" && msg.file != nil
                && (msg.downloadState ?? "Done") == "Done"
        }
        for msg in candidates.prefix(20) {
            let native = await WebxdcNativeStore.shared.load(
                accountId: accountId, messageId: msg.id, file: msg.file)
            if native == .botConfigV1 {
                await load(accountId: accountId, chatId: chatId, messageId: msg.id)
                if let found = latestByChat[ChatKey(accountId: accountId, chatId: chatId)] {
                    return found
                }
            }
        }
        return latestByChat[ChatKey(accountId: accountId, chatId: chatId)]
    }

    @discardableResult
    func sendAction(
        _ action: BotConfigPendingAction,
        summary: String,
        accountId: Int,
        messageId: Int
    ) async -> Bool {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        guard let client,
            let current = states[key],
            let snapshot = current.snapshot,
            snapshot.state == .open,
            current.pendingAction == nil
        else { return false }

        guard let json = BotConfigReducer.encodeAction(action, summary: summary, snapshot: snapshot) else {
            errors[key] = String(localized: "Reply is too long to send")
            return false
        }

        errors[key] = nil
        let submitGen = (generations[key] ?? 0) + 1
        let startedAccountGen = accountGenerations[accountId] ?? 0
        generations[key] = submitGen
        states[key] = BotConfigReducedState(snapshot: snapshot, pendingAction: action)

        do {
            _ = try await client.request(
                "send_webxdc_status_update", [accountId, messageId, json, nil as String?],
                as: CoreNull.self)
            guard (accountGenerations[accountId] ?? 0) == startedAccountGen else { return true }
            Task { await load(accountId: accountId, messageId: messageId) }
            return true
        } catch {
            guard (accountGenerations[accountId] ?? 0) == startedAccountGen else { return false }
            lastSerials[key] = 0
            if generations[key] == submitGen, states[key]?.pendingAction == action,
                states[key]?.snapshot == snapshot
            {
                states[key] = current
            } else {
                Task { await load(accountId: accountId, messageId: messageId) }
            }
            errors[key] = error.localizedDescription
            return false
        }
    }

    private func handle(_ event: CoreEvent) {
        if event.kind == .overflow {
            let accounts = Set(loads.keys.map(\.accountId))
            for accountId in accounts {
                refreshAccount(accountId)
            }
            return
        }
        guard event.kind == .unknown("WebxdcStatusUpdate") || event.kind == .msgsChanged else { return }
        if let messageId = event.msgId, messageId > 0 {
            let key = WebxdcStore.Key(accountId: event.contextId, messageId: messageId)
            guard loads[key] != nil else { return }
            Task { await load(accountId: key.accountId, messageId: key.messageId) }
        } else {
            refreshAccount(event.contextId)
        }
    }

    private func refreshAccount(_ accountId: Int) {
        let keys = Array(loads.keys.filter { $0.accountId == accountId })
        guard !keys.isEmpty else { return }
        let coalescer = accountRefreshes[accountId] ?? Coalescer()
        accountRefreshes[accountId] = coalescer
        coalescer.run { [self] in
            let currentKeys = Array(loads.keys.filter { $0.accountId == accountId })
            for key in currentKeys {
                guard !Task.isCancelled else { return }
                await load(accountId: key.accountId, messageId: key.messageId)
            }
        }
    }

    @concurrent private nonisolated static func decodeAndReduceOffMain(
        _ json: String, initial: BotConfigReducedState, lastSerial: Int
    ) async -> (state: BotConfigReducedState, lastSerial: Int) {
        BotConfigReducer.decodeAndReduceIncremental(json: json, initial: initial, lastSerial: lastSerial)
    }
}
