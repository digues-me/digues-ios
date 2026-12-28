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

    private var states: [WebxdcStore.Key: BotConfigReducedState] = [:]
    private var latestByChat: [ChatKey: Int] = [:]
    private var chatByKey: [WebxdcStore.Key: Int] = [:]
    private var errors: [WebxdcStore.Key: String] = [:]
    @ObservationIgnored private var loads: [WebxdcStore.Key: Coalescer] = [:]
    @ObservationIgnored private var accountRefreshes: [Int: Coalescer] = [:]
    @ObservationIgnored private var generations: [WebxdcStore.Key: Int] = [:]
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
        loads.removeAll()
        accountRefreshes.removeAll()
        generations.removeAll()
        self.client = client
        self.events = events
        token = events.register { [weak self] in self?.handle($0) }
    }

    func forget(accountId: Int) {
        states = states.filter { $0.key.accountId != accountId }
        latestByChat = latestByChat.filter { $0.key.accountId != accountId }
        chatByKey = chatByKey.filter { $0.key.accountId != accountId }
        errors = errors.filter { $0.key.accountId != accountId }
        loads = loads.filter { $0.key.accountId != accountId }
        generations = generations.filter { $0.key.accountId != accountId }
        accountRefreshes[accountId] = nil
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
        let reload = loads[key] ?? Coalescer()
        loads[key] = reload
        await reload.run { [self] in
            let startedGen = generations[key] ?? 0
            guard loads[key] === reload,
                let json = try? await activeClient.request(
                    "get_webxdc_status_updates", [accountId, messageId, 0], as: String.self),
                loads[key] === reload,
                (generations[key] ?? 0) == startedGen
            else { return }
            let reduced = await Self.decodeAndReduceOffMain(json)
            guard loads[key] === reload, (generations[key] ?? 0) == startedGen else { return }
            if states[key] != reduced {
                states[key] = reduced
            }
            if let resolvedChatId = chatId ?? chatByKey[key] {
                let chatKey = ChatKey(accountId: accountId, chatId: resolvedChatId)
                let udKey = Self.persistedKey(accountId: accountId, chatId: resolvedChatId)
                if let snap = reduced.snapshot, snap.state == .open {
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
        let persisted = UserDefaults.standard.integer(forKey: Self.persistedKey(accountId: accountId, chatId: chatId))
        if persisted > 0 {
            await load(accountId: accountId, chatId: chatId, messageId: persisted)
            if let loaded = latestByChat[chatKey],
                states[WebxdcStore.Key(accountId: accountId, messageId: loaded)]?.snapshot?.state == .open
            {
                return loaded
            }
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
        generations[key] = submitGen
        states[key] = BotConfigReducedState(snapshot: snapshot, pendingAction: action)

        do {
            _ = try await client.request(
                "send_webxdc_status_update", [accountId, messageId, json, nil as String?],
                as: CoreNull.self)
            Task { await load(accountId: accountId, messageId: messageId) }
            return true
        } catch {
            if generations[key] == submitGen, states[key]?.pendingAction == action,
                states[key]?.snapshot == snapshot
            {
                states[key] = current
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

    @concurrent private nonisolated static func decodeAndReduceOffMain(_ json: String) async -> BotConfigReducedState {
        BotConfigReducer.decodeAndReduce(json: json)
    }
}
