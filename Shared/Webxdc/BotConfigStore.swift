import Chatmail
import Foundation
import Observation

/// Loads, caches, and updates `webxdc-native` `bot-config` v1 cards over core RPC without launching a WebView.
@MainActor @Observable final class BotConfigStore {
    static let shared = BotConfigStore()

    private var states: [WebxdcStore.Key: BotConfigReducedState] = [:]
    private var errors: [WebxdcStore.Key: String] = [:]
    @ObservationIgnored private var loads: [WebxdcStore.Key: Coalescer] = [:]
    @ObservationIgnored private var generations: [WebxdcStore.Key: Int] = [:]
    @ObservationIgnored private var client: (any CoreClient)?
    @ObservationIgnored private var events: EventDispatcher?
    @ObservationIgnored private var token: UUID?

    init() {}

    func attach(client: any CoreClient, events: EventDispatcher) {
        guard self.events !== events else { return }
        if let token { self.events?.unregister(token) }
        states.removeAll()
        errors.removeAll()
        loads.removeAll()
        generations.removeAll()
        self.client = client
        self.events = events
        token = events.register { [weak self] in self?.handle($0) }
    }

    func forget(accountId: Int) {
        states = states.filter { $0.key.accountId != accountId }
        errors = errors.filter { $0.key.accountId != accountId }
        loads = loads.filter { $0.key.accountId != accountId }
        generations = generations.filter { $0.key.accountId != accountId }
    }

    func state(accountId: Int, messageId: Int) -> BotConfigReducedState? {
        states[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    func errorMessage(accountId: Int, messageId: Int) -> String? {
        errors[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    func load(accountId: Int, messageId: Int, client overrideClient: (any CoreClient)? = nil) async {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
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
        }.value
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
        guard event.kind == .unknown("WebxdcStatusUpdate") || event.kind == .msgsChanged else { return }
        if let messageId = event.msgId, messageId > 0 {
            let key = WebxdcStore.Key(accountId: event.contextId, messageId: messageId)
            guard loads[key] != nil else { return }
            Task { await load(accountId: key.accountId, messageId: key.messageId) }
        }
    }

    @concurrent private nonisolated static func decodeAndReduceOffMain(_ json: String) async -> BotConfigReducedState {
        BotConfigReducer.decodeAndReduce(json: json)
    }
}
