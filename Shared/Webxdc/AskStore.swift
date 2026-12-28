import Chatmail
import Foundation
import Observation

/// Loads, caches, and updates `webxdc-native` `ask` v1 cards directly through core RPC without launching a WebView.
@MainActor @Observable final class AskStore {
    static let shared = AskStore()

    private var states: [WebxdcStore.Key: AskReducedState] = [:]
    private var drafts: [WebxdcStore.Key: AskDraft] = [:]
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
        drafts.removeAll()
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
        drafts = drafts.filter { $0.key.accountId != accountId }
        errors = errors.filter { $0.key.accountId != accountId }
        loads = loads.filter { $0.key.accountId != accountId }
        generations = generations.filter { $0.key.accountId != accountId }
        accountRefreshes[accountId] = nil
    }

    func state(accountId: Int, messageId: Int) -> AskReducedState? {
        states[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    func errorMessage(accountId: Int, messageId: Int) -> String? {
        errors[WebxdcStore.Key(accountId: accountId, messageId: messageId)]
    }

    func draft(accountId: Int, messageId: Int, seq: Int) -> AskDraft {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        if let existing = drafts[key], existing.seq == seq {
            return existing
        }
        return AskDraft(seq: seq)
    }

    func setDraft(_ draft: AskDraft, accountId: Int, messageId: Int) {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        drafts[key] = draft
        errors[key] = nil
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
            if let nextSeq = reduced.snapshot?.seq, let existing = drafts[key], existing.seq != nextSeq {
                drafts[key] = nil
            }
        }.value
    }

    @discardableResult
    func submitAnswer(
        accountId: Int, messageId: Int, expectedSeq: Int, options: [String], text: String? = nil
    ) async -> Bool {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        guard let client,
            let current = states[key],
            let snapshot = current.snapshot,
            snapshot.seq == expectedSeq,
            snapshot.state == .open,
            current.pendingAction == nil
        else { return false }

        guard let encoded = AskReducer.encodeAnswer(options: options, text: text, snapshot: snapshot) else {
            errors[key] = String(localized: "Reply is too long to send")
            return false
        }

        return await sendEncodedAction(encoded, key: key, current: current, snapshot: snapshot, client: client)
    }

    @discardableResult
    func submitBatchAnswer(
        accountId: Int, messageId: Int, expectedSeq: Int, answers: [AskBatchAnswer]
    ) async -> Bool {
        let key = WebxdcStore.Key(accountId: accountId, messageId: messageId)
        guard let client,
            let current = states[key],
            let snapshot = current.snapshot,
            snapshot.seq == expectedSeq,
            snapshot.state == .open,
            current.pendingAction == nil
        else { return false }

        guard let encoded = AskReducer.encodeBatchAnswer(answers: answers, snapshot: snapshot) else {
            errors[key] = String(localized: "Reply is too long to send")
            return false
        }

        return await sendEncodedAction(encoded, key: key, current: current, snapshot: snapshot, client: client)
    }

    private func sendEncodedAction(
        _ encoded: (action: AskPendingAction, json: String),
        key: WebxdcStore.Key,
        current: AskReducedState,
        snapshot: AskSnapshot,
        client: any CoreClient
    ) async -> Bool {
        errors[key] = nil
        let submitGen = (generations[key] ?? 0) + 1
        generations[key] = submitGen
        states[key] = AskReducedState(snapshot: snapshot, pendingAction: encoded.action)

        do {
            _ = try await client.request(
                "send_webxdc_status_update", [key.accountId, key.messageId, encoded.json, nil as String?],
                as: CoreNull.self)
            drafts[key] = nil
            // Reconcile with core after sending in case a bot snapshot arrived concurrently.
            Task { await load(accountId: key.accountId, messageId: key.messageId) }
            return true
        } catch {
            if generations[key] == submitGen, states[key]?.pendingAction == encoded.action,
                states[key]?.snapshot == snapshot
            {
                states[key] = current
            }
            errors[key] = error.localizedDescription
            return false
        }
    }

    @concurrent private nonisolated static func decodeAndReduceOffMain(_ json: String) async -> AskReducedState {
        AskReducer.decodeAndReduce(json: json)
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
}
