import Chatmail
import SwiftUI

@MainActor @Observable
final class ChatListStore {
    enum Row: Identifiable, Equatable {
        case chat(ChatListItem)
        /// "Archived Chats" row: unread count and the names of the newest archived chats.
        case archive(unread: Int, names: [String])
        /// "Requests" inbox row: total pending contact + group requests and the names of the newest ones.
        case requests(count: Int, names: [String])

        var id: String {
            switch self {
            case .chat(let item): "chat-\(item.id)"
            case .archive: "archive"
            case .requests: "requests"
            }
        }

        var chat: ChatListItem? { if case .chat(let item) = self { item } else { nil } }
        var isArchive: Bool { if case .archive = self { true } else { false } }

        static func == (a: Row, b: Row) -> Bool {
            switch (a, b) {
            case let (.chat(x), .chat(y)):
                x.id == y.id && x.lastUpdated == y.lastUpdated && x.summaryText2 == y.summaryText2
                    && x.summaryText1 == y.summaryText1 && x.freshMessageCounter == y.freshMessageCounter
                    && x.isPinned == y.isPinned && x.isMuted == y.isMuted && x.summaryStatus == y.summaryStatus
                    && x.name == y.name && x.color == y.color && x.avatarPath == y.avatarPath
                    && x.isContactRequest == y.isContactRequest
            case let (.archive(u1, n1), .archive(u2, n2)): u1 == u2 && n1 == n2
            case let (.requests(c1, n1), .requests(c2, n2)): c1 == c2 && n1 == n2
            default: false
            }
        }
    }

    let accountId: Int
    /// The Archived Chats screen lists only archived chats (DC_GCL_ARCHIVED_ONLY).
    let archived: Bool
    private(set) var rows: [Row] = [] {
        didSet {
            guard !archived else { return }
            let chats = rows.compactMap(\.chat).filter { !$0.isContactRequest }
            let people = chats.filter { $0.chatType == "Single" && !$0.isSelfTalk && !$0.isDeviceTalk && $0.lastUpdated != nil }
            searchSuggestions = Array(
                (people.isEmpty ? chats : people).sorted { ($0.lastUpdated ?? 0) > ($1.lastUpdated ?? 0) }.prefix(20))
        }
    }
    private(set) var directContacts: [Int: Int] = [:]
    /// Miniature media thumbnails (photo, video, GIF, image file) keyed by chat id for active and archived chats.
    private(set) var mediaPreviews: [Int: ChatListMediaPreview] = [:]
    /// Native WebXDC preview metadata (SF Symbol + localized text) keyed by chat id for active and archived chats.
    private(set) var nativePreviews: [Int: WebxdcNativePreview] = [:]
    private(set) var searchSuggestions: [ChatListItem] = []
    private(set) var isLoaded = false
    /// Unread messages in unmuted chats of the whole list, search or not (the Chats tab badge).
    private(set) var unread = 0
    private(set) var error: String?
    /// Shown in the header instead of "Chats" while core isn't connected; nil when online.
    private(set) var connection: Connection?
    private var connectivityTask: Task<Void, Never>?
    private var botAvatarScanTask: Task<Void, Never>?
    private var checkedDirectContactIds: Set<Int> = []
    private var connectionShownAt: ContinuousClock.Instant?
    let client: any CoreClient
    private let reloader = Coalescer()
    /// Newest archived chats, for the Archived Chats row and its long-press preview.
    private(set) var archivedTop: [ChatListItem] = []
    /// All archived chats for the active profile, so custom folders can show archived chats when not excluded.
    private(set) var archivedChats: [ChatListItem] = []
    /// Pending contact requests (`Blocked::Request`) and unconfirmed group requests shown in the Requests inbox.
    private(set) var requestRows: [Row] = []
    @ObservationIgnored private var groupRequestObserver: NSObjectProtocol?
    @ObservationIgnored private var mutePendingTask: Task<Void, Never>?

    /// All chats (active + archived), used by custom folders and the folder chat picker.
    var allChatsIncludingArchived: [ChatListItem] {
        let active = rows.compactMap(\.chat)
        let activeIds = Set(active.map(\.id))
        return active + archivedChats.filter { !activeIds.contains($0.id) }
    }
    /// Bumped by each local edit of `rows`; a load that started before it is stale and dropped.
    private var edits = 0
    /// Chats a running archive or delete is taking out; loads leave them out until core is done with all of them.
    private var leaving: Set<Int> = []
    /// In-flight pin/unpin counts per chat id so a racing reload does not undo the optimistic pinned order.
    private var pendingPins: [Int: Int] = [:]
    /// Replacement preview metadata from the newest visible message before a hidden silent bot pack.
    private struct SilentFallback {
        let summaryText1: String
        let summaryText2: String
        let summaryStatus: Int
        let lastUpdated: Int64?
        let mediaPreview: ChatListMediaPreview?
        let nativePreview: WebxdcNativePreview?
        let trackedWebxdcMessageId: Int?
        let isAnchorOnly: Bool
        /// Unseen fresh silent packs still counted by core when `markseen_msgs` was deferred or failed.
        let unacknowledgedFreshCount: Int
    }

    /// Cached enriched summaries (places, stickers, media thumbnails, and native WebXDC cards) keyed by `lastMessageId`.
    private struct CachedSummary {
        let coreSummary: String
        let text: String?
        let mediaPreview: ChatListMediaPreview?
        let nativePreview: WebxdcNativePreview?
        let trackedWebxdcMessageId: Int?
        let refusedCheckPath: String?
        let isAnchorOnly: Bool
        let silentFallback: SilentFallback?
    }
    private var summaryCache: [Int: CachedSummary] = [:]
    /// Maps chatId -> silent pack messageId cached in `summaryCache` so edits/deletions in that chat invalidate it.
    @ObservationIgnored private var silentFallbackByChat: [Int: Int] = [:]
    /// Maps visible native WebXDC messageId -> (chatId, cacheKeyMsgId) so `WebxdcStatusUpdate` invalidates stale previews.
    @ObservationIgnored private var webxdcSummaryDependencies: [Int: [(chatId: Int, cacheKey: Int)]] = [:]
    /// Monotonic revision bumped on every `WebxdcStatusUpdate` so updates arriving mid-resolve aren't lost.
    @ObservationIgnored private var webxdcStatusRevision: [Int: Int] = [:]
    @ObservationIgnored private var globalWebxdcStatusRevision = 0
    /// Core's last answer for each listed chat; asking it again for every chat costs about 0.35 ms per chat.
    @ObservationIgnored private var itemCache: [Int: ChatListSearch.SearchEntry] = [:]
    /// Chats whose cached item is out of date; nil when all of them are.
    @ObservationIgnored private var dirty: Set<Int>?
    @ObservationIgnored private let defaults: UserDefaults
    /// Shared App Group defaults in production; falls back to injected `defaults` when tests pass a fresh suite.
    @ObservationIgnored private let groupRequestDefaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    /// The Archived Chats row shows only while pulled down; remembered per profile.
    var archiveHidden: Bool {
        didSet { defaults.set(archiveHidden, forKey: Self.archiveHiddenKey(accountId)) }
    }

    /// Pinned chat ids in fixed display order, top first; seeded from core on first load and persisted per profile.
    private var pinnedOrder: [Int] {
        didSet { defaults.set(pinnedOrder, forKey: Self.pinnedOrderKey(accountId)) }
    }

    init(
        client: any CoreClient,
        accountId: Int,
        archived: Bool = false,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.client = client
        self.accountId = accountId
        self.archived = archived
        self.defaults = defaults
        self.groupRequestDefaults = defaults === UserDefaults.standard ? GroupRequestPreferences.store : defaults
        self.now = now
        archiveHidden = defaults.bool(forKey: Self.archiveHiddenKey(accountId))
        pinnedOrder = defaults.array(forKey: Self.pinnedOrderKey(accountId)) as? [Int] ?? []
        if !archived {
            groupRequestObserver = NotificationCenter.default.addObserver(
                forName: GroupRequestPreferences.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.dirty = nil
                    self?.refresh()
                }
            }
        }
    }

    isolated deinit {
        if let groupRequestObserver { NotificationCenter.default.removeObserver(groupRequestObserver) }
        mutePendingTask?.cancel()
    }

    private func muteNewlyPendingGroups(_ chatIds: [Int]) {
        guard !chatIds.isEmpty else { return }
        mutePendingTask?.cancel()
        let accountId = accountId
        let client = client
        mutePendingTask = Task {
            for chatId in chatIds {
                guard !Task.isCancelled else { return }
                // Failure leaves the group unmuted in core, while local/NSE suppression still silences banners.
                _ = try? await client.request(
                    "set_chat_mute_duration", [accountId, chatId, ["kind": "Forever"]], as: CoreNull.self)
            }
        }
    }

    static func archiveHiddenKey(_ accountId: Int) -> String { "archiveHidden.\(accountId)" }
    static func pinnedOrderKey(_ accountId: Int) -> String { "pinnedOrder.\(accountId)" }

    /// Drops what the chat list and its search remember about a removed profile.
    static func forget(accountId: Int, in defaults: UserDefaults) {
        defaults.removeObject(forKey: archiveHiddenKey(accountId))
        defaults.removeObject(forKey: pinnedOrderKey(accountId))
        defaults.removeObject(forKey: ChatListSearch.recentKey(accountId))
    }

    func handle(_ event: CoreEvent) {
        guard event.contextId == accountId || event.kind == .overflow else { return }
        switch event.kind {
        case .chatlistChanged, .incomingMsgBunch: break  // only which chats are listed, and in what order
        case .chatlistItemChanged, .msgsChanged, .incomingMsg, .msgsNoticed, .msgDelivered, .msgRead, .msgFailed,
            .reactionsChanged:
            if let id = event.chatId, id > 0 { dirty?.insert(id) } else { dirty = nil }
        case .chatModified:
            // Accepting a contact request changes trust for HTML/native cards without changing core's summary text.
            if let id = event.chatId, id > 0 {
                dirty?.insert(id)
                if let msgId = item(id)?.lastMessageId {
                    summaryCache.removeValue(forKey: msgId)
                }
            } else {
                dirty = nil
            }
        case .unknown("MsgDeleted"):
            dirty = nil
        case .unknown("WebxdcStatusUpdate"):
            if let msgId = event.msgId {
                webxdcStatusRevision[msgId, default: 0] += 1
                guard let deps = webxdcSummaryDependencies[msgId], !deps.isEmpty else { return }
                for dep in deps {
                    summaryCache.removeValue(forKey: dep.cacheKey)
                    dirty?.insert(dep.chatId)
                }
            } else {
                globalWebxdcStatusRevision += 1
                guard !webxdcSummaryDependencies.isEmpty else { return }
                for deps in webxdcSummaryDependencies.values {
                    for dep in deps {
                        summaryCache.removeValue(forKey: dep.cacheKey)
                        dirty?.insert(dep.chatId)
                    }
                }
            }
        case .unknown("ContactsChanged"):
            // Sent for nearly every incoming message, without saying who. Core names the one-to-one chat itself, but not
            // the groups that show a renamed sender or count a blocked one's messages.
            // shortcut: groups below the first 50 rows wait for the next full load, until CoreEvent carries the contact id
            let visibleGroups = (rows.prefix(50) + requestRows).compactMap(\.chat).filter { $0.chatType != "Single" }
            dirty?.formUnion(visibleGroups.map(\.id))
        case .overflow:
            dirty = nil
            refreshConnectivity()
        case .connectivityChanged:
            refreshConnectivity()
            return
        default: return
        }
        refresh()
    }

    enum Connection: Equatable, CaseIterable {
        case waitingForNetwork, connecting, updating

        /// Core's DC_CONNECTIVITY_* bands: 1000 not connected, 2000 connecting, 3000 working, 4000 connected.
        init?(connectivity: Int) {
            switch connectivity {
            case ..<2000: self = .waitingForNetwork
            case ..<3000: self = .connecting
            case ..<4000: self = .updating
            default: return nil
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .waitingForNetwork: "Waiting for network…"
            case .connecting: "Connecting…"
            case .updating: "Updating…"
            }
        }
    }

    func refreshConnectivity() {
        guard !archived else { return }
        connectivityTask?.cancel()
        connectivityTask = Task {
            let fetched = await CoreTimeout.run(timeout: .seconds(10)) {
                try? await self.client.getConnectivity(accountId: self.accountId)
            }
            guard !Task.isCancelled else { return }
            guard let value = fetched ?? nil else {
                if connection == .updating { connection = .connecting }
                return
            }
            let next = Connection(connectivity: value)
            let wait = Self.headerDelay(from: connection, to: next, shownFor: connectionShownAt.map { .now - $0 })
            if wait > .zero {
                do { try await Task.sleep(for: wait) } catch { return }
            }
            guard !Task.isCancelled else { return }
            if connection == nil, next != nil { connectionShownAt = .now }
            connection = next
        }
    }

    /// How long the header waits before showing `next`: core's routine fetches while online (a second or less of
    /// "working") never reach it, and a status it shows stays long enough to read. Moves between statuses are immediate.
    nonisolated static func headerDelay(from current: Connection?, to next: Connection?, shownFor: Duration?) -> Duration {
        let settle = Duration.seconds(1)
        switch (current, next) {
        case (nil, .some): return settle
        case (.some, nil): return max(.zero, settle - (shownFor ?? settle))
        default: return .zero
        }
    }

    /// Reads every chat again: extensions write to the same database without events reaching this process.
    @discardableResult
    func reload() -> Task<Void, Never> {
        dirty = nil
        return refresh()
    }

    /// Reads again only the chats that events named.
    @discardableResult
    func refresh() -> Task<Void, Never> { reloader.run { await self.load() } }

    func item(_ id: Int) -> ChatListItem? {
        rows.lazy.compactMap(\.chat).first { $0.id == id }
            ?? requestRows.lazy.compactMap(\.chat).first { $0.id == id }
    }

    func mediaPreview(for chatId: Int) -> ChatListMediaPreview? { mediaPreviews[chatId] }

    func nativePreview(for chatId: Int) -> WebxdcNativePreview? { nativePreviews[chatId]?.resolved(now: now()) }

    func load() async {
        let edit = edits
        let stale = dirty
        dirty = []  // events from here on mark chats for the next load
        if let stale {
            for chatId in stale {
                if let msgId = silentFallbackByChat.removeValue(forKey: chatId) {
                    summaryCache.removeValue(forKey: msgId)
                }
            }
        } else {
            for msgId in silentFallbackByChat.values { summaryCache.removeValue(forKey: msgId) }
            silentFallbackByChat.removeAll()
            // Full reload re-evaluates negative/untrusted WebXDC entries in case trust or downloads changed.
            summaryCache = summaryCache.filter { !($0.value.text == nil && $0.value.coreSummary.contains("📱 ")) }
        }
        var committed = false
        defer { if !committed { dirty = stale.flatMap { dirty?.union($0) } } }
        do {
            let cached = stale.map { stale in itemCache.filter { !stale.contains($0.key) } } ?? [:]
            let flags = archived ? 0x01 : nil  // DC_GCL_ARCHIVED_ONLY
            let entries = try await client.getChatlistEntries(accountId: accountId, listFlags: flags)
            let items = try await self.items(for: entries, cached: cached)
            var archivedEntries: [Int: ChatListSearch.SearchEntry] = [:]
            var archiveRow: Row?
            var allArchived: [ChatListItem] = []
            var archivedPreviews: [Int: ChatListMediaPreview] = [:]
            var archivedNativePreviews: [Int: WebxdcNativePreview] = [:]
            var top: [ChatListItem] = []
            var chats: [Row] = []
            var retained = Set(pendingPins.keys)
            for id in entries {
                switch items[id]?.entry {
                case .chat(let item):
                    if leaving.contains(item.id) {
                        retained.insert(item.id)
                    } else {
                        chats.append(.chat(item))
                    }
                case .archiveLink(let unread):
                    let loadedArchive = try await archivedItems(cached: cached)
                    archivedEntries = loadedArchive.entries
                    allArchived = loadedArchive.chats
                    archivedPreviews = loadedArchive.previews
                    archivedNativePreviews = loadedArchive.nativePreviews
                    top = Array(allArchived.prefix(4))
                    archiveRow = .archive(unread: unread, names: top.map(\.name))
                case .error, nil:
                    retained.insert(id)
                }
            }
            // Mid-batch core's archive row names only some of the chats: keep the local one until the batch settles.
            if !leaving.isEmpty, case .archive? = rows.first {
                archiveRow = rows.first
                top = archivedTop
                allArchived = archivedChats
                let archivedIds = Set(allArchived.map(\.id))
                archivedPreviews = mediaPreviews.filter { archivedIds.contains($0.key) }
                archivedNativePreviews = nativePreviews.filter { archivedIds.contains($0.key) }
            }
            let enriched = await enrichSummaries(in: chats, messageTypes: items.compactMapValues(\.lastMessageType))
            let marked = Self.applyingDisappearedMarkers(enriched.rows, accountId: accountId)
            chats = marked.rows
            var pendingRequests: [Row] = []
            var requestsRow: Row?
            if !archived {
                let activeGroupIds = chats.compactMap { row -> Int? in
                    guard let item = row.chat, item.chatType == "Group", !item.isContactRequest else { return nil }
                    return item.id
                }
                let outgoingGroupIds = Set(
                    chats.compactMap { row -> Int? in
                        guard let item = row.chat, item.chatType == "Group", !item.isContactRequest,
                            (20...28).contains(item.summaryStatus)
                        else { return nil }
                        return item.id
                    })
                let reconciled = GroupRequestPreferences.reconcileActiveGroups(
                    accountId: accountId, activeGroupIds: activeGroupIds, outgoingGroupIds: outgoingGroupIds,
                    in: groupRequestDefaults)
                if !reconciled.newlyPending.isEmpty {
                    muteNewlyPendingGroups(reconciled.newlyPending)
                }
                var regular: [Row] = []
                regular.reserveCapacity(chats.count)
                for row in chats {
                    guard let item = row.chat else { continue }
                    if item.isContactRequest || reconciled.pendingIds.contains(item.id) {
                        pendingRequests.append(row)
                    } else if item.chatType == "Group",
                        GroupRequestPreferences.isDeclined(
                            accountId: accountId, chatId: item.id, in: groupRequestDefaults)
                    {
                        // Remote iCloud `.declined` hides the group locally without issuing a core leave.
                        continue
                    } else {
                        regular.append(row)
                    }
                }
                chats = regular
                if !pendingRequests.isEmpty {
                    let previewNames = pendingRequests.compactMap { $0.chat?.displayName }.prefix(4)
                    requestsRow = .requests(count: pendingRequests.count, names: Array(previewNames))
                }
            }
            // Core appends the archive link; it goes on top of the list, followed by Requests when non-empty.
            let reconciledOrder: [Int]? =
                archived
                ? nil
                : Self.reconciledPinnedOrder(
                    pinnedOrder,
                    pinned: chats.compactMap { $0.chat?.isPinned == true ? $0.chat?.id : nil },
                    retaining: retained)
            let topRows = (archiveRow.map { [$0] } ?? []) + (requestsRow.map { [$0] } ?? [])
            let newRows = Self.ordering(topRows + chats, pinnedBy: reconciledOrder ?? pinnedOrder)
            guard edit == edits else { return }
            committed = true
            if let reconciledOrder, reconciledOrder != pinnedOrder { pinnedOrder = reconciledOrder }
            itemCache = items.merging(archivedEntries) { active, _ in active }
            let liveMessageIds = Set(
                chats.compactMap { $0.chat?.lastMessageId }
                    + pendingRequests.compactMap { $0.chat?.lastMessageId }
                    + allArchived.compactMap(\.lastMessageId))
            summaryCache = summaryCache.filter { liveMessageIds.contains($0.key) }
            webxdcSummaryDependencies = webxdcSummaryDependencies.compactMapValues { deps in
                let kept = deps.filter { liveMessageIds.contains($0.cacheKey) }
                return kept.isEmpty ? nil : kept
            }
            directContacts = items.compactMapValues(\.contactId)
            archivedTop = top
            archivedChats = allArchived
            requestRows = pendingRequests
            let activePreviews = enriched.previews.filter { !marked.clearedPreviewChatIds.contains($0.key) }
            let combinedPreviews = archivedPreviews.merging(activePreviews) { _, active in active }
            if combinedPreviews != mediaPreviews { mediaPreviews = combinedPreviews }
            let activeNative = enriched.nativePreviews.filter { !marked.clearedPreviewChatIds.contains($0.key) }
            let combinedNative = archivedNativePreviews.merging(activeNative) { _, active in active }
            if combinedNative != nativePreviews { nativePreviews = combinedNative }
            BotAvatarStore.shared.hydrateFromDisk(accountId: accountId)
            unread = Self.unread(chats)
            if newRows != rows {
                withAnimation(isLoaded ? DiguesMotion.standardSpring : nil) { rows = newRows }
            }
            isLoaded = true
            error = nil
            let singleDirectChats: [(chatId: Int, contactId: Int)] = chats.compactMap { row in
                guard let chat = row.chat,
                    chat.chatType == "Single", !chat.isSelfTalk, !chat.isDeviceTalk, !chat.isContactRequest,
                    let contactId = directContacts[chat.id],
                    !checkedDirectContactIds.contains(contactId)
                else { return nil }
                return (chat.id, contactId)
            }
            let knownSubbotGroupIds = chats.compactMap { row -> Int? in
                guard let chat = row.chat,
                    chat.chatType == "Group",
                    !chat.isContactRequest,
                    BotProfileIndex.shared.isKnownSubbotChat(accountId: accountId, chatId: chat.id)
                else { return nil }
                return chat.id
            }
            if !singleDirectChats.isEmpty || !knownSubbotGroupIds.isEmpty {
                botAvatarScanTask?.cancel()
                let acct = accountId
                let rpc = client
                let reloadEdit = edit
                let uncheckedIds = singleDirectChats.map(\.contactId)
                botAvatarScanTask = Task { @MainActor [weak self] in
                    let contacts = uncheckedIds.isEmpty ? [] : await rpc.peerContacts(accountId: acct, ids: uncheckedIds)
                    guard let self, !Task.isCancelled, reloadEdit == self.edits else { return }
                    for contact in contacts {
                        self.checkedDirectContactIds.insert(contact.id)
                    }
                    let botContactIds = Set(contacts.filter(\.isBot).map(\.id))
                    let directBotChatIds =
                        singleDirectChats
                        .filter { botContactIds.contains($0.contactId) }
                        .map(\.chatId)
                    var verifiedSubbotGroupIds: [Int] = []
                    for subbotChatId in knownSubbotGroupIds {
                        guard !Task.isCancelled, reloadEdit == self.edits else { return }
                        guard
                            let ids = try? await rpc.request("get_chat_contacts", [acct, subbotChatId], as: [Int].self)
                        else { continue }
                        let distinct = Set(ids)
                        if distinct.count > 2 || (distinct.count == 2 && !distinct.contains(1)) {
                            BotProfileIndex.shared.revokeSubbotChat(accountId: acct, chatId: subbotChatId)
                            continue
                        }
                        if distinct.count == 2, distinct.contains(1) {
                            verifiedSubbotGroupIds.append(subbotChatId)
                        }
                    }
                    let botChatIds = Array(Set(directBotChatIds + verifiedSubbotGroupIds))
                    guard !botChatIds.isEmpty else { return }
                    for chatId in botChatIds {
                        BotProfileIndex.shared.markBotChat(accountId: acct, chatId: chatId)
                    }
                    BotAvatarStore.shared.hydrateFromDisk(accountId: acct)
                    await BotAvatarStore.shared.scanDownloadedBotAvatars(
                        accountId: acct, knownBotChatIds: botChatIds, client: rpc)
                }
            }
        } catch {
            guard edit == edits else { return }
            self.error = error.localizedDescription
        }
    }

    /// Core summarizes a captionless place as nothing, `.tgs` stickers as `📎 <fileName>`, static stickers without
    /// emoji, and photos/videos/GIFs with emoji prefixes instead of miniature thumbnails.
    private func enrichSummaries(
        in rows: [Row], messageTypes: [Int: String]
    ) async -> (rows: [Row], previews: [Int: ChatListMediaPreview], nativePreviews: [Int: WebxdcNativePreview]) {
        let enriched = await enrichSummaries(
            for: rows.compactMap(\.chat), messageTypes: messageTypes, warmLimit: 15)
        guard
            !enriched.texts.isEmpty || !enriched.anchorOnlyChats.isEmpty
                || !enriched.silentFallbacks.isEmpty || !enriched.silentFreshCounts.isEmpty
        else { return (rows, enriched.previews, enriched.nativePreviews) }
        var reordered = false
        let updated = rows.map { row in
            guard let chat = row.chat else { return row }
            if let patched = Self.applyingEnrichedSummary(chat, enriched: enriched) {
                if patched.lastUpdated != chat.lastUpdated { reordered = true }
                return .chat(patched)
            }
            return row
        }
        return (reordered ? Self.reorderingUnpinned(updated) : updated, enriched.previews, enriched.nativePreviews)
    }

    /// Reorders unpinned chats stably by `lastUpdated` descending after a silent pack restores an older timestamp.
    private static func reorderingUnpinned(_ rows: [Row]) -> [Row] {
        var unpinned = rows.enumerated()
            .filter { $0.element.chat?.isPinned == false }
            .sorted { lhs, rhs in
                let lt = lhs.element.chat?.lastUpdated ?? 0
                let rt = rhs.element.chat?.lastUpdated ?? 0
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
            .makeIterator()
        return rows.map { row in
            if row.chat?.isPinned == false, let next = unpinned.next() { return next }
            return row
        }
    }

    private struct EnrichedSummaries {
        var texts: [Int: String]
        var previews: [Int: ChatListMediaPreview]
        var nativePreviews: [Int: WebxdcNativePreview]
        var anchorOnlyChats: Set<Int>
        var silentFallbacks: [Int: SilentFallback]
        var silentFreshCounts: [Int: Int]
    }

    private static func applyingEnrichedSummary(_ chat: ChatListItem, enriched: EnrichedSummaries) -> ChatListItem? {
        if enriched.anchorOnlyChats.contains(chat.id) {
            return Self.patched(
                chat,
                [
                    "summaryText1": "",
                    "summaryText2": "",
                    "summaryStatus": 0,
                    "lastUpdated": NSNull(),
                    "freshMessageCounter": 0,
                ])
        }
        if let fallback = enriched.silentFallbacks[chat.id] {
            var fields: [String: Any] = [
                "summaryText1": fallback.summaryText1,
                "summaryText2": fallback.summaryText2,
                "summaryStatus": fallback.summaryStatus,
            ]
            if let lastUpdated = fallback.lastUpdated {
                fields["lastUpdated"] = lastUpdated
            }
            let silentFresh = max(enriched.silentFreshCounts[chat.id] ?? 0, fallback.unacknowledgedFreshCount)
            if silentFresh > 0, chat.freshMessageCounter > 0 {
                fields["freshMessageCounter"] = max(0, chat.freshMessageCounter - silentFresh)
            }
            return Self.patched(chat, fields)
        }
        guard let text = enriched.texts[chat.id], text != chat.summaryText2 else { return nil }
        return Self.patched(chat, ["summaryText2": text])
    }

    private static func isSilentNativeSummaryCandidate(
        _ chat: ChatListItem, lastMessageType: String?, accountId: Int
    ) -> Bool {
        guard !chat.isSelfTalk, !chat.isDeviceTalk else { return false }
        let eligible =
            chat.chatType == "Single"
            || (chat.chatType == "Group" && BotProfileIndex.shared.isKnownSubbotChat(accountId: accountId, chatId: chat.id))
        guard eligible else { return false }
        if lastMessageType == "Webxdc" { return true }
        // Core formats pending and downloaded Webxdc summaries in the chat list as `"📱 <manifest name>"`.
        if chat.summaryText2.hasPrefix("📱 ") { return true }
        if chat.summaryText2.contains("[Mini App – ") { return true }
        let lower = chat.summaryText2.lowercased()
        return lower.hasSuffix(".avatar.xdc") || lower.hasSuffix(".presence.xdc") || lower.hasSuffix(".config.xdc")
    }

    /// Returns nil on RPC failure so a transient read error is never cached as an ordinary message preview.
    private func isSingleWebxdcNativeBotChat(chatId: Int) async -> Bool? {
        guard let chat = try? await client.getBasicChatInfo(accountId: accountId, chatId: chatId),
            let contactIds = try? await client.request("get_chat_contacts", [accountId, chatId], as: [Int].self)
        else { return nil }
        let distinct = Set(contactIds)
        // Core omits SELF (1) for Single chats; Group subbots must have strictly SELF + 1 bot.
        let eligibleMembership: Bool =
            if chat.chatType == "Group" {
                distinct.count == 2 && distinct.contains(1)
                    && !BotProfileIndex.shared.isRevokedSubbotChat(accountId: accountId, chatId: chatId)
            } else {
                chat.chatType == "Single"
                    && (distinct.count == 1 || (distinct.count == 2 && distinct.contains(1)))
            }
        guard eligibleMembership,
            let peerId = distinct.first(where: { $0 != 1 })
        else { return false }
        guard let peer = try? await client.peerContact(accountId: accountId, contactId: peerId) else {
            return nil
        }
        guard peer.isBot else { return false }
        return PresenceStore.shared.hasNativeSupport(accountId: accountId, chatId: chatId)
            || BotAvatarStore.shared.avatar(accountId: accountId, chatId: chatId) != nil
            || BotConfigStore.shared.latestMessageId(accountId: accountId, chatId: chatId) != nil
    }

    /// Finds the newest visible message before a silent bot pack so the chat list doesn't display "Bot Avatar" or "📱 Bot Avatar",
    /// and collects unseen verified silent packs in the recent window so they can be marked seen without clearing real unread messages.
    /// Returns nil on RPC failure so a transient read error is never cached as an empty preview.
    private func previousVisibleSummary(
        in chatId: Int, before tailMessage: ChatMessage, isAcceptedChat: Bool
    ) async -> (fallback: SilentFallback, verifiedUnseenSilentIds: [Int], freshSilentCount: Int)? {
        guard let ids = try? await client.getMessageIds(accountId: accountId, chatId: chatId) else {
            return nil
        }
        var verifiedUnseenSilentIds: [Int] = []
        var freshSilentCount = 0
        if !tailMessage.isOutgoing && tailMessage.state < 16 {  // 16: DC_STATE_IN_SEEN
            if !tailMessage.isPendingWebxdcPreMessage {
                verifiedUnseenSilentIds.append(tailMessage.id)
            }
            if tailMessage.state == 10 { freshSilentCount += 1 }  // 10: DC_STATE_IN_FRESH
        }
        let allEarlier: [Int]
        if let index = ids.firstIndex(of: tailMessage.id) {
            allEarlier = Array(ids[..<index])
        } else {
            allEarlier = ids.filter { $0 < tailMessage.id }
        }
        guard !allEarlier.isEmpty else {
            return (
                SilentFallback(
                    summaryText1: "", summaryText2: "", summaryStatus: 0, lastUpdated: nil,
                    mediaPreview: nil, nativePreview: nil, trackedWebxdcMessageId: nil,
                    isAnchorOnly: true, unacknowledgedFreshCount: freshSilentCount),
                verifiedUnseenSilentIds, freshSilentCount
            )
        }
        let earlier = Array(allEarlier.suffix(16))
        guard let byId = try? await client.getMessages(accountId: accountId, messageIds: earlier) else {
            return nil
        }

        var sawIncomplete = false
        var visibleMessage: ChatMessage?
        for id in earlier.reversed() {
            guard case .message(let message) = byId[id] else {
                sawIncomplete = true
                continue
            }
            if await WebxdcNativeStore.isSilentApp(message, client: client, accountId: accountId, knownBot: true) {
                if !message.isOutgoing && message.state < 16 {
                    if !message.isPendingWebxdcPreMessage {
                        verifiedUnseenSilentIds.append(message.id)
                    }
                    if message.state == 10 { freshSilentCount += 1 }
                }
                continue
            }
            if ChatStore.isHiddenAuxiliaryBotCommand(message, isSingle: true, isPeerBot: true) {
                continue
            }
            if visibleMessage == nil {
                visibleMessage = message
            }
        }
        guard let message = visibleMessage else {
            return (
                SilentFallback(
                    summaryText1: "", summaryText2: "", summaryStatus: 0, lastUpdated: nil,
                    mediaPreview: nil, nativePreview: nil, trackedWebxdcMessageId: nil,
                    isAnchorOnly: allEarlier.count <= 16 && !sawIncomplete,
                    unacknowledgedFreshCount: freshSilentCount),
                verifiedUnseenSilentIds, freshSilentCount
            )
        }
        let rawSummary =
            (try? await client.request("get_message_summary_text", [accountId, message.id, true, true, 160], as: String.self))
            ?? message.text
        let summary1 = message.isOutgoing ? String(localized: "Me") : ""
        let summaryStatus = message.isOutgoing ? message.state : 0
        let lastUpdated: Int64? = message.timestamp > 0 ? Int64(message.timestamp) * 1000 : nil
        let summary2: String
        let mediaPreview: ChatListMediaPreview?
        let nativePreview: WebxdcNativePreview?
        let trackedWebxdcMessageId: Int?
        if message.isLocation, rawSummary.isEmpty {
            summary2 = String(localized: "Location")
            mediaPreview = nil
            nativePreview = nil
            trackedWebxdcMessageId = nil
        } else if let sticker = message.stickerSummary() {
            summary2 = sticker
            mediaPreview = nil
            nativePreview = nil
            trackedWebxdcMessageId = nil
        } else if let media = ChatListMediaSummary.preview(for: message, coreSummary: rawSummary) {
            summary2 = media.text
            mediaPreview = media.media
            nativePreview = nil
            trackedWebxdcMessageId = nil
        } else if message.viewType == "Webxdc",
            let native = await WebxdcNativeSummary.resolve(
                message: message, coreSummary: rawSummary, accountId: accountId,
                isOneToOneChat: true, isAcceptedChat: isAcceptedChat, client: client, now: now())
        {
            summary2 = native.rowText
            mediaPreview = nil
            nativePreview = native
            trackedWebxdcMessageId = message.id
        } else {
            summary2 = rawSummary
            mediaPreview = nil
            nativePreview = nil
            trackedWebxdcMessageId = nil
        }
        return (
            SilentFallback(
                summaryText1: summary1, summaryText2: summary2, summaryStatus: summaryStatus,
                lastUpdated: lastUpdated, mediaPreview: mediaPreview, nativePreview: nativePreview,
                trackedWebxdcMessageId: trackedWebxdcMessageId, isAnchorOnly: false,
                unacknowledgedFreshCount: freshSilentCount),
            verifiedUnseenSilentIds, freshSilentCount
        )
    }

    private func enrichSummaries(
        for chats: [ChatListItem], messageTypes: [Int: String], warmLimit: Int = 0
    ) async -> EnrichedSummaries {
        var candidates: [(chatId: Int, messageId: Int, coreSummary: String, isEmpty: Bool, isSingle: Bool, isAccepted: Bool)] = []
        for chat in chats where chat.summaryStatus != 19 {  // not a draft
            guard let msgId = chat.lastMessageId else { continue }
            let isEmpty = chat.summaryText2.isEmpty
            let msgType = messageTypes[chat.id]
            let isSilentCandidate = Self.isSilentNativeSummaryCandidate(
                chat, lastMessageType: msgType, accountId: accountId)
            let trimmedSummary = chat.summaryText2.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isAuxCommandCandidate =
                chat.chatType == "Single"
                && (trimmedSummary == "/config" || trimmedSummary == "/settings" || trimmedSummary == "/sync")
            if isEmpty || isSilentCandidate || isAuxCommandCandidate
                || StickerSummary.isCandidate(chat.summaryText2, lastMessageType: msgType)
                || ChatListMediaSummary.isCandidate(chat.summaryText2, lastMessageType: msgType)
                || WebxdcNativeSummary.isCandidate(chat.summaryText2, lastMessageType: msgType)
            {
                let isOneToOneOrSubbot =
                    chat.chatType == "Single"
                    || (chat.chatType == "Group"
                        && BotProfileIndex.shared.isKnownSubbotChat(accountId: accountId, chatId: chat.id))
                candidates.append(
                    (chat.id, msgId, chat.summaryText2, isEmpty, isOneToOneOrSubbot, !chat.isContactRequest))
            }
        }
        guard !candidates.isEmpty else {
            return EnrichedSummaries(
                texts: [:], previews: [:], nativePreviews: [:], anchorOnlyChats: [],
                silentFallbacks: [:], silentFreshCounts: [:])
        }

        let currentDate = now()
        var missing: [Int] = []
        let coreSummaries = Dictionary(candidates.map { ($0.messageId, $0.coreSummary) }, uniquingKeysWith: { _, last in last })
        for candidate in candidates {
            if let cached = summaryCache[candidate.messageId], cached.coreSummary == candidate.coreSummary {
                if let path = cached.refusedCheckPath, LottieSticker.isRefused(path) {
                    summaryCache.removeValue(forKey: candidate.messageId)
                    missing.append(candidate.messageId)
                } else if cached.nativePreview?.isExpired(at: currentDate) == true
                    || cached.silentFallback?.nativePreview?.isExpired(at: currentDate) == true
                {
                    let resolvedNative = cached.nativePreview?.resolved(now: currentDate)
                    let resolvedFallback = cached.silentFallback.map { fallback -> SilentFallback in
                        guard let native = fallback.nativePreview, native.isExpired(at: currentDate) else {
                            return fallback
                        }
                        let expired = native.resolved(now: currentDate)
                        return SilentFallback(
                            summaryText1: fallback.summaryText1,
                            summaryText2: expired.rowText,
                            summaryStatus: fallback.summaryStatus,
                            lastUpdated: fallback.lastUpdated,
                            mediaPreview: fallback.mediaPreview,
                            nativePreview: expired,
                            trackedWebxdcMessageId: fallback.trackedWebxdcMessageId,
                            isAnchorOnly: fallback.isAnchorOnly,
                            unacknowledgedFreshCount: fallback.unacknowledgedFreshCount)
                    }
                    summaryCache[candidate.messageId] = CachedSummary(
                        coreSummary: cached.coreSummary,
                        text: resolvedNative?.rowText ?? cached.text,
                        mediaPreview: cached.mediaPreview,
                        nativePreview: resolvedNative,
                        trackedWebxdcMessageId: cached.trackedWebxdcMessageId,
                        refusedCheckPath: cached.refusedCheckPath,
                        isAnchorOnly: cached.isAnchorOnly,
                        silentFallback: resolvedFallback)
                }
            } else {
                summaryCache.removeValue(forKey: candidate.messageId)
                missing.append(candidate.messageId)
            }
        }

        var provisional: [Int: SilentFallback] = [:]
        var silentFreshCounts: [Int: Int] = [:]
        var needsFollowUpRefresh = false
        if !missing.isEmpty {
            let uniqueMissing = Array(Set(missing))
            // A failed read leaves those previews as core gave them without caching the failure.
            if let messages = try? await client.getMessages(accountId: accountId, messageIds: uniqueMissing) {
                let emptyIds = Set(candidates.filter(\.isEmpty).map(\.messageId))
                let singleIds = Set(candidates.filter(\.isSingle).map(\.messageId))
                let acceptedIds = Set(candidates.filter(\.isAccepted).map(\.messageId))
                let chatNames = Dictionary(chats.map { ($0.id, $0.name) }, uniquingKeysWith: { _, last in last })
                for (msgId, result) in messages {
                    guard case .message(let message) = result else { continue }
                    let coreSummary = coreSummaries[msgId] ?? ""
                    let isHiddenSilent: Bool
                    var failedBotCheck = false
                    if singleIds.contains(msgId) {
                        if await WebxdcNativeStore.isSilentApp(message, client: client, accountId: accountId) {
                            isHiddenSilent = true
                        } else if ChatStore.isHiddenAuxiliaryBotCommand(message, isSingle: true, isPeerBot: true) {
                            if let isNativeBot = await isSingleWebxdcNativeBotChat(chatId: message.chatId) {
                                isHiddenSilent = isNativeBot
                            } else {
                                isHiddenSilent = false
                                failedBotCheck = true
                            }
                        } else {
                            isHiddenSilent = false
                        }
                    } else {
                        isHiddenSilent = false
                    }
                    if failedBotCheck { continue }
                    if isHiddenSilent {
                        let startGlobalRev = globalWebxdcStatusRevision
                        if let resolved = await previousVisibleSummary(
                            in: message.chatId, before: message, isAcceptedChat: acceptedIds.contains(msgId))
                        {
                            if resolved.freshSilentCount > 0 {
                                silentFreshCounts[message.chatId, default: 0] += resolved.freshSilentCount
                            }
                            // Keep badge suppression display-only here: calling markseen_msgs from the chat list
                            // would send read receipts without viewing the chat and fire MsgsNoticed.
                            let storedFallback = SilentFallback(
                                summaryText1: resolved.fallback.summaryText1,
                                summaryText2: resolved.fallback.summaryText2,
                                summaryStatus: resolved.fallback.summaryStatus,
                                lastUpdated: resolved.fallback.lastUpdated,
                                mediaPreview: resolved.fallback.mediaPreview,
                                nativePreview: resolved.fallback.nativePreview,
                                trackedWebxdcMessageId: resolved.fallback.trackedWebxdcMessageId,
                                isAnchorOnly: resolved.fallback.isAnchorOnly,
                                unacknowledgedFreshCount: resolved.freshSilentCount)
                            if message.isPendingWebxdcPreMessage {
                                // Pending pre-message: keep provisional so completion re-evaluates the real archive.
                                provisional[msgId] = storedFallback
                            } else if let depId = storedFallback.trackedWebxdcMessageId,
                                globalWebxdcStatusRevision != startGlobalRev
                            {
                                // A status update landed mid-resolve: show this frame provisionally and re-resolve.
                                provisional[msgId] = storedFallback
                                registerWebxdcDependency(
                                    webxdcMessageId: depId, chatId: message.chatId, cacheKey: msgId)
                                needsFollowUpRefresh = true
                            } else {
                                summaryCache[msgId] = CachedSummary(
                                    coreSummary: coreSummary, text: storedFallback.summaryText2,
                                    mediaPreview: storedFallback.mediaPreview,
                                    nativePreview: storedFallback.nativePreview,
                                    trackedWebxdcMessageId: storedFallback.trackedWebxdcMessageId,
                                    refusedCheckPath: nil, isAnchorOnly: storedFallback.isAnchorOnly,
                                    silentFallback: storedFallback)
                                silentFallbackByChat[message.chatId] = msgId
                                if let depId = storedFallback.trackedWebxdcMessageId {
                                    registerWebxdcDependency(
                                        webxdcMessageId: depId, chatId: message.chatId, cacheKey: msgId)
                                }
                            }
                        }
                    } else if singleIds.contains(msgId),
                        await WebxdcNativeStore.isLiveStatusAnchor(
                            message, accountId: accountId, isSingle: true, isPeerBot: false)
                    {
                        let peerName =
                            !message.isOutgoing && !message.sender.displayName.isEmpty
                            ? message.sender.displayName : (chatNames[message.chatId] ?? "")
                        summaryCache[msgId] = CachedSummary(
                            coreSummary: coreSummary,
                            text: LivePresence.serviceText(isOutgoing: message.isOutgoing, peerName: peerName),
                            mediaPreview: nil, nativePreview: nil, trackedWebxdcMessageId: nil,
                            refusedCheckPath: nil, isAnchorOnly: false, silentFallback: nil)
                    } else if message.isLocation, emptyIds.contains(msgId) {
                        summaryCache[msgId] = CachedSummary(
                            coreSummary: coreSummary, text: String(localized: "Location"), mediaPreview: nil,
                            nativePreview: nil, trackedWebxdcMessageId: nil,
                            refusedCheckPath: nil, isAnchorOnly: false, silentFallback: nil)
                    } else if let sticker = message.stickerSummary() {
                        summaryCache[msgId] = CachedSummary(
                            coreSummary: coreSummary, text: sticker, mediaPreview: nil,
                            nativePreview: nil, trackedWebxdcMessageId: nil,
                            refusedCheckPath: message.isLottieSticker ? message.file : nil, isAnchorOnly: false,
                            silentFallback: nil)
                    } else if let media = ChatListMediaSummary.preview(for: message, coreSummary: coreSummary) {
                        summaryCache[msgId] = CachedSummary(
                            coreSummary: coreSummary, text: media.text, mediaPreview: media.media,
                            nativePreview: nil, trackedWebxdcMessageId: nil,
                            refusedCheckPath: nil, isAnchorOnly: false, silentFallback: nil)
                    } else if ChatListMediaSummary.isPendingDownload(message) {
                        // Must stay ahead of `WebxdcNativeSummary.resolve` so undownloaded `.xdc` files are never cached nil.
                    } else if message.viewType == "Webxdc" {
                        let startRev = webxdcStatusRevision[msgId] ?? 0
                        let startGlobalRev = globalWebxdcStatusRevision
                        registerWebxdcDependency(webxdcMessageId: msgId, chatId: message.chatId, cacheKey: msgId)
                        if let native = await WebxdcNativeSummary.resolve(
                            message: message, coreSummary: coreSummary, accountId: accountId,
                            isOneToOneChat: singleIds.contains(msgId), isAcceptedChat: acceptedIds.contains(msgId),
                            client: client, now: now())
                        {
                            let changedMidResolve =
                                (webxdcStatusRevision[msgId] ?? 0) != startRev
                                || globalWebxdcStatusRevision != startGlobalRev
                            if changedMidResolve {
                                dirty?.insert(message.chatId)
                                needsFollowUpRefresh = true
                            } else {
                                summaryCache[msgId] = CachedSummary(
                                    coreSummary: coreSummary, text: native.rowText, mediaPreview: nil,
                                    nativePreview: native, trackedWebxdcMessageId: msgId,
                                    refusedCheckPath: nil, isAnchorOnly: false, silentFallback: nil)
                            }
                        } else if WebxdcNativeStore.shared.resolution(accountId: accountId, messageId: msgId) != nil {
                            webxdcSummaryDependencies.removeValue(forKey: msgId)
                            summaryCache[msgId] = CachedSummary(
                                coreSummary: coreSummary, text: nil, mediaPreview: nil,
                                nativePreview: nil, trackedWebxdcMessageId: nil,
                                refusedCheckPath: nil, isAnchorOnly: false, silentFallback: nil)
                        }
                    } else {
                        summaryCache[msgId] = CachedSummary(
                            coreSummary: coreSummary, text: nil, mediaPreview: nil,
                            nativePreview: nil, trackedWebxdcMessageId: nil,
                            refusedCheckPath: nil, isAnchorOnly: false, silentFallback: nil)
                    }
                }
            }
        }

        var patches: [Int: String] = [:]
        var previews: [Int: ChatListMediaPreview] = [:]
        var nativePreviews: [Int: WebxdcNativePreview] = [:]
        var anchorOnlyChats: Set<Int> = []
        var silentFallbacks: [Int: SilentFallback] = [:]
        for candidate in candidates {
            if let pending = provisional[candidate.messageId] {
                patches[candidate.chatId] = pending.summaryText2
                silentFallbacks[candidate.chatId] = pending
                if let media = pending.mediaPreview { previews[candidate.chatId] = media }
                if let native = pending.nativePreview { nativePreviews[candidate.chatId] = native }
                if pending.isAnchorOnly { anchorOnlyChats.insert(candidate.chatId) }
                continue
            }
            guard let cached = summaryCache[candidate.messageId], cached.coreSummary == candidate.coreSummary else { continue }
            if let text = cached.text { patches[candidate.chatId] = text }
            if let fallback = cached.silentFallback { silentFallbacks[candidate.chatId] = fallback }
            if let media = cached.mediaPreview { previews[candidate.chatId] = media }
            if let native = cached.nativePreview { nativePreviews[candidate.chatId] = native }
            if cached.isAnchorOnly { anchorOnlyChats.insert(candidate.chatId) }
        }

        // Pre-warm only the first screenful of active rows into the tiny 96px thumbnail cache so frame 0 draws
        // without flicker while never holding back publish for offscreen rows, archived chats, or missing blobs.
        if warmLimit > 0 {
            let visiblePreviews = chats.prefix(warmLimit).compactMap { previews[$0.id] }
            let uncached = visiblePreviews.filter {
                ChatListThumbnailCache.cached($0.file) == nil && !ChatListThumbnailCache.hasFailed($0.file)
            }
            if !uncached.isEmpty {
                await Self.warmThumbnails(uncached)
            }
        }
        if needsFollowUpRefresh {
            Task { @MainActor [weak self] in self?.refresh() }
        }
        return EnrichedSummaries(
            texts: patches, previews: previews, nativePreviews: nativePreviews, anchorOnlyChats: anchorOnlyChats,
            silentFallbacks: silentFallbacks, silentFreshCounts: silentFreshCounts)
    }

    private func registerWebxdcDependency(webxdcMessageId: Int, chatId: Int, cacheKey: Int) {
        var list = webxdcSummaryDependencies[webxdcMessageId] ?? []
        if !list.contains(where: { $0.chatId == chatId && $0.cacheKey == cacheKey }) {
            list.append((chatId: chatId, cacheKey: cacheKey))
            webxdcSummaryDependencies[webxdcMessageId] = list
        }
    }

    private static func warmThumbnails(_ previews: [ChatListMediaPreview]) async {
        var seen = Set<String>()
        let unique = previews.filter { seen.insert($0.file).inserted }
        await withTaskGroup(of: Void.self) { group in
            var index = 0
            let limit = min(4, unique.count)
            while index < limit {
                let item = unique[index]
                index += 1
                group.addTask { _ = await ChatListThumbnailCache.load(item.file, isVideo: item.isVideo) }
            }
            while await group.next() != nil, index < unique.count {
                let item = unique[index]
                index += 1
                group.addTask { _ = await ChatListThumbnailCache.load(item.file, isVideo: item.isVideo) }
            }
        }
    }

    /// Unread messages in unmuted chats (the default badge).
    static func unread(_ rows: [Row]) -> Int {
        rows.reduce(0) { sum, row in
            guard let chat = row.chat, !chat.isMuted else { return sum }
            return sum + chat.freshMessageCounter
        }
    }

    /// The items of `ids`, asking core only for those not in `cached`. Ids up to 9 are core's own rows (the archive
    /// link), which change without an event, so they are always read.
    private func items(
        for ids: [Int], cached: [Int: ChatListSearch.SearchEntry]
    ) async throws -> [Int: ChatListSearch.SearchEntry] {
        var items = cached.filter { $0.key > 9 }
        let missing = ids.filter { items[$0] == nil }
        if !missing.isEmpty {
            let read = try await client.request(
                "get_chatlist_items_by_entries", [accountId, missing], as: [Int: ChatListSearch.SearchEntry].self)
            items.merge(read) { $1 }
        }
        let listed = Set(ids)
        return items.filter { id, item in
            if case .error = item.entry { return false }  // not cached, so the next load asks again
            return listed.contains(id)
        }
    }

    private func archivedItems(
        cached: [Int: ChatListSearch.SearchEntry]
    ) async throws -> (
        chats: [ChatListItem], previews: [Int: ChatListMediaPreview], nativePreviews: [Int: WebxdcNativePreview],
        entries: [Int: ChatListSearch.SearchEntry]
    ) {
        let ids = try await client.getChatlistEntries(accountId: accountId, listFlags: 0x01)
        guard !ids.isEmpty else { return ([], [:], [:], [:]) }
        let entries = try await items(for: ids, cached: cached)
        let chats = ids.compactMap { entries[$0]?.item }
        let enriched = await enrichSummaries(for: chats, messageTypes: entries.compactMapValues(\.lastMessageType))
        guard
            !enriched.texts.isEmpty || !enriched.anchorOnlyChats.isEmpty
                || !enriched.silentFallbacks.isEmpty || !enriched.silentFreshCounts.isEmpty
        else { return (chats, enriched.previews, enriched.nativePreviews, entries) }
        var reordered = false
        let updated = chats.map { chat in
            guard let patched = Self.applyingEnrichedSummary(chat, enriched: enriched) else { return chat }
            if patched.lastUpdated != chat.lastUpdated { reordered = true }
            return patched
        }
        let ordered =
            reordered
            ? updated.enumerated().sorted { lhs, rhs in
                let lt = lhs.element.lastUpdated ?? 0
                let rt = rhs.element.lastUpdated ?? 0
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }.map(\.element)
            : updated
        return (ordered, enriched.previews, enriched.nativePreviews, entries)
    }

    /// Takes a chat out of the list at once, so a full swipe doesn't snap the row back while core works.
    private func remove(_ chatId: Int, archiving: Bool) {
        guard let existing = rows.lazy.compactMap(\.chat).first(where: { $0.id == chatId }) else { return }
        edits += 1
        let (newRows, top) = Self.removing(
            chatId, from: rows, archivedTop: archivedTop,
            archiving: archiving)
        archivedTop = top
        if archiving, let archivedItem = Self.patched(existing, ["isArchived": true]) {
            archivedChats.removeAll { $0.id == chatId }
            archivedChats.insert(archivedItem, at: 0)
        } else if !archiving {
            archivedChats.removeAll { $0.id == chatId }
        }
        withAnimation(DiguesMotion.standardSpring) { rows = newRows }
        unread = Self.unread(newRows)
    }

    /// The list without `chatId`; archiving also puts the Archived Chats row on top the way core will draw it.
    static func removing(
        _ chatId: Int, from rows: [Row], archivedTop: [ChatListItem],
        archiving: Bool
    ) -> (rows: [Row], archivedTop: [ChatListItem]) {
        var newRows = rows.filter { $0.chat?.id != chatId }
        guard archiving, let chat = rows.lazy.compactMap(\.chat).first(where: { $0.id == chatId }) else {
            return (newRows, archivedTop)
        }
        let top = Array(([chat] + archivedTop).sorted { ($0.lastUpdated ?? 0) > ($1.lastUpdated ?? 0) }.prefix(4))
        var archiveUnread = 0
        if case .archive(let unread, _) = newRows.first { archiveUnread = unread; newRows.removeFirst() }
        // Archiving marks the chat's messages noticed, so the archive's unread count stays the same.
        newRows.insert(.archive(unread: archiveUnread, names: top.map(\.name)), at: 0)
        return (newRows, top)
    }

    /// Shows a flag change at once instead of after the core call and a full reload; that reload confirms it.
    private func show(_ newRows: [Row]?) {
        guard let newRows, newRows != rows else { return }
        edits += 1
        withAnimation(DiguesMotion.standardSpring) { rows = newRows }
        unread = Self.unread(newRows)
    }

    /// `rows` with `fields` set on the chats in `chatIds`.
    nonisolated static func patching(_ chatIds: Set<Int>, in rows: [Row], _ fields: [String: Any]) -> [Row] {
        rows.map { row in
            guard let chat = row.chat, chatIds.contains(chat.id), let changed = patched(chat, fields) else { return row }
            return .chat(changed)
        }
    }

    /// `rows` with the chat pinned or unpinned in core's default position; `setPinned` applies `pinnedOrder` afterward.
    nonisolated static func pinning(_ chatId: Int, _ pinned: Bool, in rows: [Row]) -> [Row]? {
        guard let chat = rows.lazy.compactMap(\.chat).first(where: { $0.id == chatId }),
            let changed = patched(chat, ["isPinned": pinned])
        else { return nil }
        var newRows = rows.filter { $0.chat?.id != chatId }
        let updated = changed.lastUpdated ?? 0
        let index =
            newRows.firstIndex { row in
                guard let other = row.chat else { return false }  // the archive row stays on top
                if other.isPinned != pinned { return !other.isPinned }
                return (other.lastUpdated ?? 0) < updated
            } ?? newRows.endIndex
        newRows.insert(.chat(changed), at: index)
        return newRows
    }

    /// Overrides chat-list previews with newer local disappeared markers (unless a draft is active) and reorders
    /// unpinned chats stably by `max(core.lastUpdated, marker.sortTimestamp * 1000)`.
    static func applyingDisappearedMarkers(
        _ rows: [Row], accountId: Int, markerStore: DisappearedMarkerStore = .shared
    ) -> (rows: [Row], clearedPreviewChatIds: Set<Int>) {
        var cleared: Set<Int> = []
        var anyChanged = false
        let updated: [Row] = rows.map { row in
            guard let chat = row.chat, chat.summaryStatus != 19 else { return row }
            guard let marker = markerStore.latestMarker(accountId: accountId, chatId: chat.id) else { return row }
            let markerUpdated = marker.sortTimestamp * 1000
            guard markerUpdated > (chat.lastUpdated ?? 0) else { return row }
            let summary1: String =
                if marker.isOutgoing {
                    String(localized: "Me")
                } else if chat.isGroup {
                    marker.senderName ?? ""
                } else {
                    ""
                }
            let fields: [String: Any] = [
                "summaryText1": summary1,
                "summaryText2": marker.chatListSummaryText,
                "summaryStatus": marker.isOutgoing ? marker.deliveryState : 0,
                "lastUpdated": markerUpdated,
            ]
            guard let patchedChat = Self.patched(chat, fields) else { return row }
            cleared.insert(chat.id)
            anyChanged = true
            return .chat(patchedChat)
        }
        guard anyChanged else { return (rows, []) }
        var unpinned = updated.enumerated()
            .filter { $0.element.chat?.isPinned == false }
            .sorted { lhs, rhs in
                let lt = lhs.element.chat?.lastUpdated ?? 0
                let rt = rhs.element.chat?.lastUpdated ?? 0
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
            .makeIterator()
        let reordered = updated.map { row in
            row.chat?.isPinned == false ? (unpinned.next() ?? row) : row
        }
        return (reordered, cleared)
    }

    /// Current pinned ids (core order) reconciled with the saved order: unknown ones go on top, stale ones are dropped
    /// unless listed in `preserved` (e.g. a failed read or in-flight edit whose pin state is not yet settled).
    nonisolated static func reconciledPinnedOrder(
        _ saved: [Int], pinned current: [Int], retaining preserved: Set<Int> = []
    ) -> [Int] {
        let keep = Set(current).union(preserved)
        let known = Set(saved)
        return current.filter { !known.contains($0) && !preserved.contains($0) } + saved.filter { keep.contains($0) }
    }

    /// Applies a reordered subset (e.g. a folder's pinned chats) into the global order, keeping other pinned chats in place.
    nonisolated static func merging(_ subset: [Int], into order: [Int]) -> [Int] {
        let known = Set(order)
        let full = subset.filter { !known.contains($0) } + order
        let moved = Set(subset)
        var next = subset.makeIterator()
        return full.map { moved.contains($0) ? next.next() ?? $0 : $0 }
    }

    /// `rows` with the pinned chats in `order`; pinned chats it doesn't list go first, in core order.
    nonisolated static func ordering(_ rows: [Row], pinnedBy order: [Int]) -> [Row] {
        guard !order.isEmpty else { return rows }
        let rank = Dictionary(order.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: min)
        var pinned = rows.filter { $0.chat?.isPinned == true }
            .enumerated().sorted {
                (rank[$0.element.chat?.id ?? 0] ?? 0, $0.offset) < (rank[$1.element.chat?.id ?? 0] ?? 0, $1.offset)
            }
            .map(\.element).makeIterator()
        return rows.map { $0.chat?.isPinned == true ? pinned.next() ?? $0 : $0 }
    }

    /// Keeps the pinned chats in the order the user dropped them; a folder subset only swaps its own slots.
    func reorderPinned(_ chatIds: [Int]) {
        guard !archived else { return }
        pinnedOrder = Self.merging(chatIds, into: pinnedOrder)
        show(Self.ordering(rows, pinnedBy: pinnedOrder))
        reload()  // show drops a load already running; this one brings in what it would have
    }

    /// ChatListItem has no public init, so fields are changed through its JSON form.
    nonisolated private static func patched(_ chat: ChatListItem, _ fields: [String: Any]) -> ChatListItem? {
        guard let data = try? JSONEncoder().encode(chat),
            var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        object.merge(fields) { $1 }
        guard let patched = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(ChatListItem.self, from: patched)
    }

    // MARK: Actions (core JSON-RPC; chatmail-swift has no typed wrappers for these yet)

    func setPinned(_ chat: ChatListItem, _ pinned: Bool) {
        if !archived {
            let currentPinned = rows.compactMap { $0.chat?.isPinned == true ? $0.chat?.id : nil }
            let retained = Set(pendingPins.keys).union(leaving)
            var next = Self.reconciledPinnedOrder(pinnedOrder, pinned: currentPinned, retaining: retained)
            next.removeAll { $0 == chat.id }
            if pinned { next.insert(chat.id, at: 0) }
            pinnedOrder = next
        }
        show(Self.pinning(chat.id, pinned, in: rows).map { Self.ordering($0, pinnedBy: pinnedOrder) })
        run("set_chat_visibility", [[accountId, chat.id, pinned ? "Pinned" : "Normal"]], pinning: archived ? nil : chat.id)
    }

    func setArchived(_ chatId: Int, _ archive: Bool) { setArchived([chatId], archive) }

    func setArchived(_ chatIds: [Int], _ archive: Bool) {
        for id in chatIds { remove(id, archiving: archive && !archived) }
        run("set_chat_visibility", chatIds.map { [accountId, $0, archive ? "Archived" : "Normal"] }, removing: chatIds)
    }

    struct MuteDuration: Encodable, Sendable {
        let kind: String
        var duration: Int64?

        /// nil seconds mutes forever; 0 unmutes; positive values mute for that duration.
        init(seconds: Int64?) {
            switch seconds {
            case .none: kind = "Forever"
            case .some(0): kind = "NotMuted"
            case .some(let value): (kind, duration) = ("Until", value)
            }
        }
    }

    func setMuted(_ chat: ChatListItem, _ muted: Bool) {
        setMuted(chat, seconds: muted ? nil : 0)
    }

    /// nil seconds mutes forever; 0 unmutes; positive values mute for that duration.
    func setMuted(_ chat: ChatListItem, seconds: Int64?) {
        show(Self.patching([chat.id], in: rows, ["isMuted": seconds != 0]))
        run("set_chat_mute_duration", [[accountId, chat.id, MuteDuration(seconds: seconds)]])
    }

    func acceptContactRequest(_ chatId: Int) {
        show(Self.patching([chatId], in: rows, ["isContactRequest": false]))
        run("accept_chat", [[accountId, chatId]])
    }

    func blockChat(_ chatId: Int) {
        remove(chatId, archiving: false)
        run("block_chat", [[accountId, chatId]], removing: [chatId])
    }

    func delete(_ chatId: Int) { delete([chatId]) }

    func delete(_ chatIds: [Int]) {
        for id in chatIds { remove(id, archiving: false) }
        run("delete_chat", chatIds.map { [accountId, $0] }, removing: chatIds) { [accountId] index in
            let id = chatIds[index]
            ViewOnceReaper.shared.clearChat(accountId: accountId, chatId: id)
            DisappearedMarkerStore.shared.clearChat(accountId: accountId, chatId: id)
        }
    }

    /// Deletes every clearable message of the chat and keeps the chat (and bot `webxdc-native` anchors).
    func clearHistory(_ chatId: Int) async throws {
        defer { reload() }
        let plan = try await WebxdcNativeStore.clearHistoryPlan(client: client, accountId: accountId, chatId: chatId)
        if !plan.deleteIds.isEmpty {
            try await DisappearedMarkerStore.shared.deleteMessages(
                client: client, accountId: accountId, messageIds: plan.deleteIds)
        }
        ViewOnceReaper.shared.clearChat(accountId: accountId, chatId: chatId)
        DisappearedMarkerStore.shared.clearChat(accountId: accountId, chatId: chatId)
        if plan.retainedSilentAnchors {
            _ = try? await client.request("marknoticed_chat", [accountId, chatId], as: CoreNull.self)
        }
    }

    func toggleRead(_ chat: ChatListItem) {
        if chat.freshMessageCounter > 0 {
            markRead([chat.id])
        } else {
            // Core marks the last message fresh again.
            show(Self.patching([chat.id], in: rows, ["freshMessageCounter": 1]))
            run("markfresh_chat", [[accountId, chat.id]])
        }
    }

    func markRead(_ chatIds: [Int]) {
        show(Self.patching(Set(chatIds), in: rows, ["freshMessageCounter": 0]))
        run("marknoticed_chat", chatIds.map { [accountId, $0] })
    }

    func markAllRead() {
        if archived {
            markRead(rows.compactMap(\.chat?.id))
        } else {
            show(Self.patching(Set(rows.compactMap(\.chat?.id)), in: rows, ["freshMessageCounter": 0]))
            run("marknoticed_all_chats", [[accountId]])
        }
    }

    func markArchiveRead() {
        let (client, accountId) = (client, accountId)
        Task {
            let ids = (try? await client.getChatlistEntries(accountId: accountId, listFlags: 0x01)) ?? []
            markRead(ids)
        }
    }

    /// One task makes the calls in order, then reloads once. The reload brings back whatever core kept of `removing`.
    private func run(
        _ method: String,
        _ calls: [[any Encodable & Sendable]],
        removing: [Int] = [],
        pinning: Int? = nil,
        onSuccess: (@MainActor (Int) -> Void)? = nil
    ) {
        leaving.formUnion(removing)
        if let pinning { pendingPins[pinning, default: 0] += 1 }
        let client = client
        Task {
            var failure: (any Error)?
            for (index, params) in calls.enumerated() {
                do {
                    _ = try await client.request(method, params, as: Int?.self)  // these return null
                    onSuccess?(index)
                } catch {
                    failure = error
                }
            }
            if !removing.isEmpty {
                leaving.subtract(removing)
                edits += 1  // a load that read core mid-batch is stale
            }
            if let pinning {
                let remaining = (pendingPins[pinning] ?? 1) - 1
                if remaining > 0 { pendingPins[pinning] = remaining } else { pendingPins.removeValue(forKey: pinning) }
                edits += 1  // a load that read core before set_chat_visibility landed is stale
            }
            if let failure { self.error = failure.localizedDescription }
            reload()
        }
    }
}

/// Runs at most one reload at a time; requests made meanwhile collapse into one more run.
@MainActor
final class Coalescer {
    private var running: Task<Void, Never>?
    private var pending = false
    private var generation = 0

    /// The returned task ends once this request, and any made while it runs, has been served.
    @discardableResult
    func run(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let running { pending = true; return running }
        let started = generation
        let task = Task {
            repeat {
                pending = false
                await work()
            } while pending && generation == started
            if generation == started { running = nil }
        }
        running = task
        return task
    }

    /// Cancels the running work and drops pending requests; the next `run` starts at once.
    func cancel() {
        generation &+= 1
        running?.cancel()
        running = nil
        pending = false
    }
}
