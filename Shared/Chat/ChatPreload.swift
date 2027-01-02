import Chatmail
import Foundation

/// Bounded in-memory LRU cache of recent newest-end chat snapshots so reopening a conversation renders frame 0
/// synchronously without stalling navigation or flashing an empty history.
@MainActor final class ChatSnapshotCache {
    static let shared = ChatSnapshotCache()

    struct Key: Hashable {
        let accountId: Int
        let chatId: Int
    }

    struct Generation: Equatable {
        let global: Int
        let account: Int
        let chat: Int
    }

    private let maxEntries: Int
    private var entries: [Key: ChatStore.Snapshot] = [:]
    private var order: [Key] = []
    private var globalGeneration = 0
    private var accountGenerations: [Int: Int] = [:]
    private var chatGenerations: [Key: Int] = [:]
    private weak var events: EventDispatcher?
    private var token: UUID?

    init(maxEntries: Int = 12) {
        self.maxEntries = maxEntries
    }

    /// Invalidates cached snapshots whenever core reports new, edited, deleted, or modified chat state.
    func attach(events: EventDispatcher) {
        guard self.events !== events else { return }
        if let token { self.events?.unregister(token) }
        clear()
        self.events = events
        token = events.register { [weak self] event in
            self?.handle(event)
        }
    }

    private func handle(_ event: CoreEvent) {
        switch event.kind {
        case .overflow:
            clear()
        case .incomingMsg, .msgsChanged, .chatModified, .msgDelivered, .msgRead, .msgFailed, .reactionsChanged,
            .unknown("MsgDeleted"):
            if let chatId = event.chatId, chatId > 0 {
                invalidate(accountId: event.contextId, chatId: chatId)
            } else {
                forget(accountId: event.contextId)
            }
        case .unknown("ContactsChanged"):
            forget(accountId: event.contextId)
        default:
            break
        }
    }

    func snapshot(accountId: Int, chatId: Int) -> ChatStore.Snapshot? {
        let key = Key(accountId: accountId, chatId: chatId)
        guard let hit = entries[key] else { return nil }
        touch(key)
        return hit
    }

    func generation(accountId: Int, chatId: Int) -> Generation {
        let key = Key(accountId: accountId, chatId: chatId)
        return Generation(
            global: globalGeneration,
            account: accountGenerations[accountId] ?? 0,
            chat: chatGenerations[key] ?? 0)
    }

    func store(_ snapshot: ChatStore.Snapshot, ifGeneration expected: Generation? = nil) {
        let key = Key(accountId: snapshot.accountId, chatId: snapshot.chatId)
        if let expected, generation(accountId: snapshot.accountId, chatId: snapshot.chatId) != expected {
            return
        }
        entries[key] = snapshot
        touch(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    func invalidate(accountId: Int, chatId: Int) {
        let key = Key(accountId: accountId, chatId: chatId)
        chatGenerations[key, default: 0] &+= 1
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }

    func forget(accountId: Int) {
        accountGenerations[accountId, default: 0] &+= 1
        entries = entries.filter { $0.key.accountId != accountId }
        order.removeAll { $0.accountId == accountId }
    }

    func clear() {
        globalGeneration &+= 1
        entries.removeAll()
        order.removeAll()
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

/// Opens or preloads a `ChatStore`. Interactive navigation pushes immediately (seeding from `ChatSnapshotCache` when warm)
/// so taps never stall behind RPC chains, while `load` still supports bounded preloading for callers that need it.
@MainActor enum ChatPreload {
    /// Creates a store seeded synchronously from `cache` when warm and verified fresh against `seed` (0 ms wait).
    /// On a cold or stale open, waits up to `coldTimeout` for fast first paint (messages, pins, draft, and visible
    /// still-image thumbnails) so photos never flash as solid placeholders and bars never jump after the push.
    static func open(
        _ client: any CoreClient, accountId: Int, chatId: Int, including messageId: Int? = nil,
        seed listItem: ChatListItem? = nil,
        cachesSnapshot: Bool = true, cache: ChatSnapshotCache = .shared,
        coldTimeout: Duration = .milliseconds(80)
    ) async -> ChatStore {
        let cached: ChatStore.Snapshot?
        if messageId == nil, cachesSnapshot, let hit = cache.snapshot(accountId: accountId, chatId: chatId) {
            // Only reuse a warm snapshot when the chat list confirms there are no newer or unread messages.
            let isFresh: Bool
            if let listItem {
                isFresh = listItem.freshMessageCounter == 0 && listItem.lastMessageId == hit.newestId
            } else {
                isFresh = true
            }
            if isFresh, hasWarmVisibleCards(hit) {
                cached = hit
            } else {
                cache.invalidate(accountId: accountId, chatId: chatId)
                cached = nil
            }
        } else {
            cached = nil
        }
        let store = ChatStore(
            client: client, accountId: accountId, chatId: chatId, including: messageId,
            seedSnapshot: cached, snapshotCache: cachesSnapshot ? cache : nil)
        store.opensAtFirstUnread = messageId == nil
        store.reload()
        if cached == nil, coldTimeout > .zero {
            await run({ await store.waitForFirstPaint() }, timeout: coldTimeout)
        }
        return store
    }

    /// Verifies that every recent/visible interactive WebXDC card, HTML card, or poll in the newest landing window
    /// still has its cached resolution and reduced snapshot warm in memory; otherwise the cached snapshot is treated
    /// as stale so Frame 0 never renders a missing card or generic bubble that would pop in on background reload.
    static func hasWarmVisibleCards(_ snapshot: ChatStore.Snapshot) -> Bool {
        let accountId = snapshot.accountId
        let isBotDirect = snapshot.isOneToOneBotChat
        var checked = 0
        for message in snapshot.messages.reversed() {
            if ChatStore.isSilentNativeWebxdc(
                message, accountId: accountId, isSingle: isBotDirect, isPeerBot: isBotDirect,
                pendingWebxdcIds: snapshot.pendingWebxdcIds)
            {
                continue
            }
            if message.systemMessageType == "WebxdcInfoMessage" {
                continue
            }
            checked += 1
            if !ChatStore.isNativeCardWarm(for: message, accountId: accountId, isOneToOneBotChat: isBotDirect) {
                return false
            }
            if checked >= ChatStore.preparedRows { break }
        }
        return true
    }

    /// Every route owns its store. After the time limit the same store keeps loading on screen.
    static func load(
        _ client: any CoreClient, accountId: Int, chatId: Int, including messageId: Int? = nil,
        timeout: Duration = .milliseconds(150)
    ) async -> ChatStore {
        let store = ChatStore(
            client: client, accountId: accountId, chatId: chatId, including: messageId, snapshotCache: nil)
        store.opensAtFirstUnread = messageId == nil
        await run(store.loadNow, timeout: timeout)
        return store
    }

    /// Desktop swaps a whole pane at once. Subscribe before loading and wait for its complete first frame.
    static func load(_ store: ChatStore) async {
        await store.loadNow()
    }

    /// Runs `work` and returns when it ends or `timeout` passed, whichever comes first; the work goes on after.
    static func run(_ work: @escaping @MainActor () async -> Void, timeout: Duration = .milliseconds(150)) async {
        let race = Race()
        await withCheckedContinuation { continuation in
            race.continuation = continuation
            race.timer = Task {
                await Self.sleepOffMain(timeout)
                race.finish()
            }
            Task {
                await work()
                race.finish()
            }
        }
    }

    @concurrent private nonisolated static func sleepOffMain(_ timeout: Duration) async {
        try? await Task.sleep(for: timeout)
    }

    /// Resumes the waiting tap once, for whichever of load and timeout ends first.
    @MainActor private final class Race {
        var continuation: CheckedContinuation<Void, Never>?
        var timer: Task<Void, Never>?
        func finish() {
            timer?.cancel()
            continuation?.resume()
            continuation = nil
        }
    }
}
