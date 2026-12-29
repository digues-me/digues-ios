import Chatmail
import Foundation
import Observation

/// Persistent local record for a message that disappeared (View Once or chat ephemeral timer).
/// Never stores message text or media paths.
struct DisappearedMarker: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Equatable, Sendable {
        case photo, video, gif, voice, audio, file, location, text
    }

    enum Cause: String, Codable, Equatable, Sendable {
        case viewOnceOpened
        case viewOnceExpired
        case viewOnceOpenedByAll
        case ephemeral
    }

    let accountId: Int
    let chatId: Int
    let messageId: Int
    let sortTimestamp: Int64
    let sentTimestamp: Int64
    let disappearedTimestamp: Int64
    let fromId: Int
    let isOutgoing: Bool
    let senderName: String?
    let kind: Kind
    let deliveryState: Int
    let cause: Cause

    var id: Int { messageId }

    var sortDate: Date { Date(timeIntervalSince1970: TimeInterval(sortTimestamp)) }
    var sentDate: Date { Date(timeIntervalSince1970: TimeInterval(sentTimestamp)) }
    var disappearedDate: Date { Date(timeIntervalSince1970: TimeInterval(disappearedTimestamp)) }

    static func kind(for message: ChatMessage) -> Kind {
        if message.isLocation { return .location }
        switch message.viewType {
        case "Image": return .photo
        case "Video": return .video
        case "Gif": return .gif
        case "Voice": return .voice
        case "Audio": return .audio
        case "File", "Webxdc", "Vcard": return .file
        default: return .text
        }
    }

    static func from(
        message: ChatMessage, accountId: Int, cause: Cause, disappearedAt: Date
    ) -> DisappearedMarker {
        let sortTs = message.sortTimestamp > 0 ? message.sortTimestamp : message.timestamp
        let sentTs = message.timestamp > 0 ? message.timestamp : sortTs
        let sender: String? =
            message.isOutgoing
            ? nil
            : (message.overrideSenderName?.isEmpty == false ? message.overrideSenderName : message.sender.displayName)
        return DisappearedMarker(
            accountId: accountId,
            chatId: message.chatId,
            messageId: message.id,
            sortTimestamp: sortTs,
            sentTimestamp: sentTs,
            disappearedTimestamp: Int64(disappearedAt.timeIntervalSince1970),
            fromId: message.fromId,
            isOutgoing: message.isOutgoing,
            senderName: sender,
            kind: Self.kind(for: message),
            deliveryState: message.state,
            cause: cause
        )
    }

    var chatListSummaryText: String {
        DisappearedMarkerGroup(markers: [self]).bubbleText
    }
}

/// One displayed disappeared-marker bubble: either a single marker (all View Once markers, or a single ephemeral
/// message) or a collapsed consecutive run of same-side ephemeral markers on the same day.
struct DisappearedMarkerGroup: Equatable, Sendable {
    let markers: [DisappearedMarker]

    var primary: DisappearedMarker {
        markers.last ?? markers[0]
    }

    var first: DisappearedMarker {
        markers[0]
    }

    var accountId: Int { primary.accountId }
    var chatId: Int { primary.chatId }
    var messageId: Int { primary.messageId }
    var messageIds: [Int] { markers.map(\.messageId) }
    var isOutgoing: Bool { primary.isOutgoing }
    var sortTimestamp: Int64 { primary.sortTimestamp }
    var sentTimestamp: Int64 { primary.sentTimestamp }
    var disappearedTimestamp: Int64 { primary.disappearedTimestamp }
    var sortDate: Date { primary.sortDate }
    var sentDate: Date { primary.sentDate }
    var disappearedDate: Date { primary.disappearedDate }
    var deliveryState: Int { primary.deliveryState }
    var count: Int { markers.count }

    var bubbleText: String {
        if markers.count > 1 {
            return String(localized: "\(markers.count) messages disappeared")
        }
        let marker = primary
        switch marker.cause {
        case .viewOnceOpened:
            if marker.isOutgoing {
                return switch marker.kind {
                case .photo: String(localized: "View-once photo opened")
                case .video: String(localized: "View-once video opened")
                case .gif: String(localized: "View-once GIF opened")
                default: String(localized: "View-once media opened")
                }
            }
            return switch marker.kind {
            case .photo: String(localized: "You opened a view-once photo")
            case .video: String(localized: "You opened a view-once video")
            case .gif: String(localized: "You opened a view-once GIF")
            default: String(localized: "You opened view-once media")
            }
        case .viewOnceExpired:
            return switch marker.kind {
            case .photo: String(localized: "View-once photo expired")
            case .video: String(localized: "View-once video expired")
            case .gif: String(localized: "View-once GIF expired")
            default: String(localized: "View-once media expired")
            }
        case .viewOnceOpenedByAll:
            return switch marker.kind {
            case .photo: String(localized: "View-once photo opened by everyone")
            case .video: String(localized: "View-once video opened by everyone")
            case .gif: String(localized: "View-once GIF opened by everyone")
            default: String(localized: "View-once media opened by everyone")
            }
        case .ephemeral:
            return String(localized: "Message disappeared")
        }
    }

    var iconName: String {
        if markers.count > 1 {
            let kinds = Set(markers.map(\.kind))
            if kinds.count == 1, let only = kinds.first {
                return Self.ephemeralIcon(for: only)
            }
            return "timer"
        }
        switch primary.cause {
        case .viewOnceOpened, .viewOnceOpenedByAll:
            return "1.circle"
        case .viewOnceExpired:
            return "clock.badge.xmark"
        case .ephemeral:
            return Self.ephemeralIcon(for: primary.kind)
        }
    }

    private static func ephemeralIcon(for kind: DisappearedMarker.Kind) -> String {
        switch kind {
        case .photo: "photo"
        case .video: "video"
        case .voice, .audio: "waveform"
        case .file: "doc"
        case .location: "mappin.and.ellipse"
        case .gif, .text: "timer"
        }
    }

    func menuTitle(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let disappeared = Self.formatTime(disappearedDate, now: now, calendar: calendar, locale: locale)
        if markers.count > 1 {
            return String(localized: "\(markers.count) messages disappeared · \(disappeared)")
        }
        let sent = Self.formatTime(sentDate, now: now, calendar: calendar, locale: locale)
        switch primary.cause {
        case .viewOnceOpened, .viewOnceOpenedByAll:
            if primary.isOutgoing {
                return String(localized: "Sent \(sent) · Opened \(disappeared)")
            }
            return String(localized: "Received \(sent) · Opened \(disappeared)")
        case .viewOnceExpired:
            return String(localized: "Sent \(sent) · Expired \(disappeared)")
        case .ephemeral:
            if primary.isOutgoing {
                return String(localized: "Sent \(sent) · Disappeared \(disappeared)")
            }
            return String(localized: "Received \(sent) · Disappeared \(disappeared)")
        }
    }

    private static func formatTime(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let base = Date.FormatStyle(
            date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(base.hour().minute())
        }
        let day = base.day().month(.abbreviated).hour().minute()
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? day : day.year())
    }

    /// Collapses consecutive same-side ephemeral markers on the same day into one group; View Once markers stay separate.
    static func groupRuns(_ markers: [DisappearedMarker], calendar: Calendar = .current) -> [DisappearedMarkerGroup] {
        var groups: [[DisappearedMarker]] = []
        for marker in markers {
            if marker.cause == .ephemeral,
                let previous = groups.last?.last,
                previous.cause == .ephemeral,
                previous.isOutgoing == marker.isOutgoing,
                calendar.isDate(previous.sortDate, inSameDayAs: marker.sortDate)
            {
                groups[groups.count - 1].append(marker)
            } else {
                groups.append([marker])
            }
        }
        return groups.map(DisappearedMarkerGroup.init(markers:))
    }
}

/// Metadata-only snapshot of an active ephemeral message so we can distinguish timer expiry from manual deletion
/// once core moves the row to TRASH. Never stores text or file paths.
struct EphemeralSnapshot: Codable, Equatable, Sendable {
    let accountId: Int
    let chatId: Int
    let messageId: Int
    let sortTimestamp: Int64
    let sentTimestamp: Int64
    let receivedTimestamp: Int64
    let fromId: Int
    let isOutgoing: Bool
    let senderName: String?
    let kind: DisappearedMarker.Kind
    var deliveryState: Int
    let ephemeralDuration: Int64
    var ephemeralTimestamp: Int64
}

/// Core's `get_message_info_object` ephemeral fields.
struct EphemeralMessageInfo: Decodable, Sendable {
    enum Timer: Decodable, Sendable {
        case disabled
        case enabled(duration: Int64)

        private enum CodingKeys: String, CodingKey { case kind, duration }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try container.decode(String.self, forKey: .kind)
            if kind == "enabled", let duration = try container.decodeIfPresent(Int64.self, forKey: .duration), duration > 0 {
                self = .enabled(duration: duration)
            } else {
                self = .disabled
            }
        }
    }

    let ephemeralTimer: Timer?
    let ephemeralTimestamp: Int64?

    var duration: Int64 {
        if case .enabled(let seconds) = ephemeralTimer { return seconds }
        return 0
    }
}

/// Stores disappeared-message markers and ephemeral snapshots per profile on disk (outside backups).
@MainActor @Observable
final class DisappearedMarkerStore {
    static let shared = DisappearedMarkerStore()

    nonisolated static let defaultDirectory = URL.applicationSupportDirectory.appending(
        path: "DisappearedMarkers", directoryHint: .isDirectory)

    private struct AccountData: Codable {
        var markers: [Int: DisappearedMarker] = [:]
        var snapshots: [Int: EphemeralSnapshot] = [:]
    }

    /// Bumps whenever markers change for any account/chat so `ChatStore` and `ChatListStore` refresh.
    private(set) var revision = 0

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var client: (any CoreClient)?
    @ObservationIgnored private var accounts: [Int: AccountData] = [:]
    @ObservationIgnored private var loadedAccounts: Set<Int> = []
    /// Message ids being deleted by Digues itself (manual delete, clear history, or View Once reaper).
    @ObservationIgnored private var appDeleted: [String: Date] = [:]
    /// Cached chat ephemeral timers (`accountId:chatId -> seconds`); refreshed on `chatModified` / `observeMessages`.
    @ObservationIgnored private var chatTimers: [String: Int] = [:]
    @ObservationIgnored private var accountGenerations: [Int: Int] = [:]
    @ObservationIgnored private var chatGenerations: [String: Int] = [:]
    @ObservationIgnored private var writeVersions: [Int: Int] = [:]
    @ObservationIgnored private var sweepTask: Task<Void, Never>?
    @ObservationIgnored private var writeTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var inFlightObserve: Set<String> = []
    @ObservationIgnored private var pendingEventMessages: [(accountId: Int, chatId: Int, msgId: Int)] = []
    @ObservationIgnored private var pendingEventMessageKeys: Set<String> = []
    @ObservationIgnored private var pendingNoticedChats: Set<String> = []
    @ObservationIgnored private var eventDrainTask: Task<Void, Never>?
    /// Clock slack when deciding if an ephemeral message has reached its expiry timestamp.
    private static let expirySlackSeconds: Int64 = 2
    /// Upper bound on concurrent `get_message_info_object` calls.
    private static let metadataConcurrencyLimit = 4

    init(directory: URL = defaultDirectory, now: @escaping () -> Date = { .now }) {
        self.directory = directory
        self.now = now
    }

    func attach(_ client: any CoreClient) {
        self.client = client
    }

    // MARK: - Queries

    func markers(accountId: Int, chatId: Int) -> [DisappearedMarker] {
        ensureLoaded(accountId: accountId)
        guard let map = accounts[accountId]?.markers, !map.isEmpty else { return [] }
        return map.values
            .filter { $0.chatId == chatId }
            .sorted { ($0.sortTimestamp, $0.messageId) < ($1.sortTimestamp, $1.messageId) }
    }

    func latestMarker(accountId: Int, chatId: Int) -> DisappearedMarker? {
        markers(accountId: accountId, chatId: chatId).last
    }

    func hasSnapshot(accountId: Int, messageId: Int) -> Bool {
        ensureLoaded(accountId: accountId)
        return accounts[accountId]?.snapshots[messageId] != nil
    }

    // MARK: - Mutations

    /// Records a disappeared marker if none exists for `(accountId, messageId)` yet (first cause wins).
    func record(_ marker: DisappearedMarker) {
        ensureLoaded(accountId: marker.accountId)
        var data = accounts[marker.accountId] ?? AccountData()
        guard data.markers[marker.messageId] == nil else {
            // Still clean up any stale ephemeral snapshot for this message.
            if data.snapshots.removeValue(forKey: marker.messageId) != nil {
                accounts[marker.accountId] = data
                schedulePersist(accountId: marker.accountId)
            }
            return
        }
        data.markers[marker.messageId] = marker
        data.snapshots.removeValue(forKey: marker.messageId)
        accounts[marker.accountId] = data
        revision += 1
        schedulePersist(accountId: marker.accountId)
    }

    /// Removes markers deleted by the user via "Delete for Me".
    func remove(accountId: Int, chatId: Int, messageIds: [Int]) {
        guard !messageIds.isEmpty else { return }
        ensureLoaded(accountId: accountId)
        guard var data = accounts[accountId] else { return }
        var changed = false
        for id in messageIds {
            if let existing = data.markers[id], existing.chatId == chatId {
                data.markers.removeValue(forKey: id)
                changed = true
            }
        }
        guard changed else { return }
        accounts[accountId] = data
        revision += 1
        schedulePersist(accountId: accountId)
    }

    /// Purges all markers and snapshots for a chat (when clearing history or deleting the chat).
    func clearChat(accountId: Int, chatId: Int) {
        ensureLoaded(accountId: accountId)
        let key = chatKey(accountId: accountId, chatId: chatId)
        chatGenerations[key, default: 0] += 1
        chatTimers.removeValue(forKey: key)
        pendingNoticedChats.remove(key)
        pendingEventMessages.removeAll { item in
            if item.accountId == accountId && item.chatId == chatId {
                pendingEventMessageKeys.remove(messageKey(accountId: item.accountId, messageId: item.msgId))
                return true
            }
            return false
        }
        guard var data = accounts[accountId] else { return }
        let beforeMarkers = data.markers.count
        let beforeSnapshots = data.snapshots.count
        data.markers = data.markers.filter { $0.value.chatId != chatId }
        data.snapshots = data.snapshots.filter { $0.value.chatId != chatId }
        guard data.markers.count != beforeMarkers || data.snapshots.count != beforeSnapshots else { return }
        accounts[accountId] = data
        if data.markers.count != beforeMarkers { revision += 1 }
        schedulePersist(accountId: accountId)
    }

    /// Purges all markers and snapshots for a removed profile.
    func clearAccount(accountId: Int) {
        accountGenerations[accountId, default: 0] += 1
        writeVersions[accountId, default: 0] += 1
        accounts.removeValue(forKey: accountId)
        loadedAccounts.remove(accountId)
        let prefix = "\(accountId):"
        chatTimers = chatTimers.filter { !$0.key.hasPrefix(prefix) }
        chatGenerations = chatGenerations.filter { !$0.key.hasPrefix(prefix) }
        appDeleted = appDeleted.filter { !$0.key.hasPrefix(prefix) }
        pendingNoticedChats = pendingNoticedChats.filter { !$0.hasPrefix(prefix) }
        pendingEventMessages.removeAll { item in
            if item.accountId == accountId {
                pendingEventMessageKeys.remove(messageKey(accountId: item.accountId, messageId: item.msgId))
                return true
            }
            return false
        }
        revision += 1
        let file = accountFile(accountId: accountId)
        let previous = writeTasks[accountId]
        let removal = Task { @MainActor in
            await previous?.value
            await Self.removeFile(file)
        }
        writeTasks[accountId] = removal
    }

    // MARK: - App-initiated deletion tracking

    /// Marks `messageIds` as being deleted by Digues so a subsequent `MsgDeleted` event is not misclassified as ephemeral expiry.
    func markAppDeleted(accountId: Int, messageIds: [Int]) {
        let timestamp = now()
        pruneAppDeleted(reference: timestamp)
        for id in messageIds where id > 0 {
            appDeleted[messageKey(accountId: accountId, messageId: id)] = timestamp
        }
    }

    func isAppDeleted(accountId: Int, messageId: Int) -> Bool {
        pruneAppDeleted(reference: now())
        return appDeleted[messageKey(accountId: accountId, messageId: messageId)] != nil
    }

    /// Single helper for app-initiated deletions: records the ids as app-deleted before asking core to delete them.
    func deleteMessages(
        client: any CoreClient, accountId: Int, messageIds: [Int], forAll: Bool = false
    ) async throws {
        let realIds = messageIds.filter { $0 > 0 }
        guard !realIds.isEmpty else { return }
        markAppDeleted(accountId: accountId, messageIds: realIds)
        if forAll {
            try await client.deleteMessagesForAll(accountId: accountId, messageIds: realIds)
        } else {
            try await client.deleteMessages(accountId: accountId, messageIds: realIds)
        }
    }

    // MARK: - Ephemeral tracking & classification

    /// Records or refreshes metadata-only ephemeral snapshots for eligible messages in a chat.
    func observeMessages(
        _ messages: [ChatMessage], chatId: Int, accountId: Int, client: any CoreClient
    ) async {
        ensureLoaded(accountId: accountId)
        let key = chatKey(accountId: accountId, chatId: chatId)
        let startedAccountGen = accountGenerations[accountId] ?? 0
        let startedChatGen = chatGenerations[key] ?? 0
        let timer: Int
        if let fetched = try? await client.request("get_chat_ephemeral_timer", [accountId, chatId], as: Int.self) {
            guard !Task.isCancelled,
                (accountGenerations[accountId] ?? 0) == startedAccountGen,
                (chatGenerations[key] ?? 0) == startedChatGen
            else { return }
            chatTimers[key] = fetched
            timer = fetched
        } else {
            guard !Task.isCancelled,
                (accountGenerations[accountId] ?? 0) == startedAccountGen,
                (chatGenerations[key] ?? 0) == startedChatGen
            else { return }
            timer = chatTimers[key] ?? 0
        }
        let existingSnapshots = accounts[accountId]?.snapshots ?? [:]
        let hasChatSnapshots = existingSnapshots.values.contains { $0.chatId == chatId }
        guard timer > 0 || hasChatSnapshots else { return }

        let candidates = messages.filter { message in
            guard Self.isTrackableEphemeralCandidate(message) else { return false }
            if let existing = existingSnapshots[message.id] {
                // Refresh only if countdown hasn't started yet or delivery state progressed.
                return existing.ephemeralTimestamp == 0 || existing.deliveryState != message.state
            }
            return timer > 0
        }
        guard !candidates.isEmpty else { return }

        // First update deliveryState synchronously for snapshots that already have a known expiry timestamp.
        var mutated = false
        var toFetch: [ChatMessage] = []
        var data = accounts[accountId] ?? AccountData()
        for message in candidates {
            if var existing = data.snapshots[message.id], existing.ephemeralTimestamp > 0 {
                if existing.deliveryState != message.state {
                    existing.deliveryState = message.state
                    data.snapshots[message.id] = existing
                    mutated = true
                }
            } else {
                let observeKey = messageKey(accountId: accountId, messageId: message.id)
                if inFlightObserve.insert(observeKey).inserted {
                    toFetch.append(message)
                }
            }
        }
        if mutated {
            accounts[accountId] = data
            schedulePersist(accountId: accountId)
        }
        guard !toFetch.isEmpty else { return }
        defer {
            for message in toFetch {
                inFlightObserve.remove(messageKey(accountId: accountId, messageId: message.id))
            }
        }

        var fetchedInfos: [(ChatMessage, EphemeralMessageInfo)] = []
        await withTaskGroup(of: (ChatMessage, EphemeralMessageInfo?).self) { group in
            var index = 0
            let limit = min(Self.metadataConcurrencyLimit, toFetch.count)
            while index < limit {
                let message = toFetch[index]
                index += 1
                group.addTask {
                    let info = try? await client.request(
                        "get_message_info_object", [accountId, message.id], as: EphemeralMessageInfo.self)
                    return (message, info)
                }
            }
            while let (message, info) = await group.next() {
                if let info { fetchedInfos.append((message, info)) }
                if index < toFetch.count, !Task.isCancelled {
                    let next = toFetch[index]
                    index += 1
                    group.addTask {
                        let info = try? await client.request(
                            "get_message_info_object", [accountId, next.id], as: EphemeralMessageInfo.self)
                        return (next, info)
                    }
                }
            }
        }
        guard !fetchedInfos.isEmpty,
            !Task.isCancelled,
            (accountGenerations[accountId] ?? 0) == startedAccountGen,
            (chatGenerations[key] ?? 0) == startedChatGen
        else { return }

        var latest = accounts[accountId] ?? AccountData()
        var changed = false
        for (message, info) in fetchedInfos {
            guard latest.markers[message.id] == nil else { continue }
            let duration = info.duration
            guard duration > 0 else { continue }
            let expiry = info.ephemeralTimestamp ?? 0
            let sortTs = message.sortTimestamp > 0 ? message.sortTimestamp : message.timestamp
            let sentTs = message.timestamp > 0 ? message.timestamp : sortTs
            let sender: String? =
                message.isOutgoing
                ? nil
                : (message.overrideSenderName?.isEmpty == false ? message.overrideSenderName : message.sender.displayName)
            let snapshot = EphemeralSnapshot(
                accountId: accountId,
                chatId: message.chatId,
                messageId: message.id,
                sortTimestamp: sortTs,
                sentTimestamp: sentTs,
                receivedTimestamp: message.receivedTimestamp,
                fromId: message.fromId,
                isOutgoing: message.isOutgoing,
                senderName: sender,
                kind: DisappearedMarker.kind(for: message),
                deliveryState: message.state,
                ephemeralDuration: duration,
                ephemeralTimestamp: expiry
            )
            if latest.snapshots[message.id] != snapshot {
                latest.snapshots[message.id] = snapshot
                changed = true
            }
        }
        if changed {
            accounts[accountId] = latest
            schedulePersist(accountId: accountId)
        }
    }

    func handle(_ event: CoreEvent) {
        guard client != nil else { return }
        switch event.kind {
        case .overflow:
            scheduleSweep(accountId: event.contextId == 0 ? nil : event.contextId)
        case .unknown("MsgDeleted"):
            scheduleSweep(accountId: event.contextId == 0 ? nil : event.contextId)
        case .chatModified:
            if let chatId = event.chatId, chatId > 0 {
                chatTimers.removeValue(forKey: chatKey(accountId: event.contextId, chatId: chatId))
            }
        case .incomingMsg, .msgsChanged:
            guard let chatId = event.chatId, chatId > 0 else { return }
            let accountId = event.contextId
            let msgId = event.msgId ?? 0
            if msgId == 0 {
                scheduleSweep(accountId: accountId)
                return
            }
            let key = chatKey(accountId: accountId, chatId: chatId)
            let hasChatSnapshots = accounts[accountId]?.snapshots.values.contains { $0.chatId == chatId } ?? false
            if chatTimers[key] == 0, !hasChatSnapshots {
                return
            }
            let msgKey = messageKey(accountId: accountId, messageId: msgId)
            if pendingEventMessageKeys.insert(msgKey).inserted {
                pendingEventMessages.append((accountId: accountId, chatId: chatId, msgId: msgId))
                scheduleEventDrain()
            }
        case .msgsNoticed:
            guard let chatId = event.chatId, chatId > 0 else { return }
            let accountId = event.contextId
            let hasUnstarted =
                accounts[accountId]?.snapshots.values.contains { $0.chatId == chatId && $0.ephemeralTimestamp == 0 }
                ?? false
            guard hasUnstarted else { return }
            if pendingNoticedChats.insert(chatKey(accountId: accountId, chatId: chatId)).inserted {
                scheduleEventDrain()
            }
        default:
            break
        }
    }

    private func scheduleEventDrain() {
        guard eventDrainTask == nil else { return }
        eventDrainTask = Task { [weak self] in
            guard let self else { return }
            defer { self.eventDrainTask = nil }
            await self.drainPendingEvents()
        }
    }

    private func drainPendingEvents() async {
        while !Task.isCancelled {
            guard let client else { return }
            if !pendingEventMessages.isEmpty {
                let item = pendingEventMessages.removeFirst()
                pendingEventMessageKeys.remove(messageKey(accountId: item.accountId, messageId: item.msgId))
                let startedGen = accountGenerations[item.accountId] ?? 0
                if let message = try? await client.getMessage(accountId: item.accountId, messageId: item.msgId),
                    !Task.isCancelled,
                    (accountGenerations[item.accountId] ?? 0) == startedGen
                {
                    await observeMessages([message], chatId: item.chatId, accountId: item.accountId, client: client)
                }
                continue
            }
            if let key = pendingNoticedChats.first {
                pendingNoticedChats.remove(key)
                let parts = key.split(separator: ":")
                if parts.count == 2, let accountId = Int(parts[0]), let chatId = Int(parts[1]) {
                    await refreshUnstartedSnapshots(accountId: accountId, chatId: chatId, client: client)
                }
                continue
            }
            break
        }
    }

    func scheduleSweep(accountId: Int? = nil) {
        guard let client else { return }
        sweepTask?.cancel()
        sweepTask = Task { [weak self] in
            guard let self else { return }
            await self.sweepAll(accountId: accountId, client: client)
        }
    }

    /// Reconciles tracked ephemeral snapshots against core via `get_existing_msg_ids` and records markers for expired ones.
    func sweepAll(accountId: Int? = nil, client: any CoreClient) async {
        let targetAccounts: [Int]
        if let accountId {
            ensureLoaded(accountId: accountId)
            targetAccounts = [accountId]
        } else {
            loadAllAccountFilesIfNeeded()
            targetAccounts = Array(accounts.keys)
        }

        for accId in targetAccounts {
            guard !Task.isCancelled else { return }
            ensureLoaded(accountId: accId)
            let startedAccountGen = accountGenerations[accId] ?? 0
            let snapshotIds = Array((accounts[accId]?.snapshots ?? [:]).keys)
            guard !snapshotIds.isEmpty else { continue }
            guard
                let existingList = try? await client.request(
                    "get_existing_msg_ids", [accId, snapshotIds], as: [Int].self)
            else { continue }
            guard !Task.isCancelled, (accountGenerations[accId] ?? 0) == startedAccountGen,
                var data = accounts[accId]
            else { continue }
            let existing = Set(existingList)
            let missing = snapshotIds.filter { !existing.contains($0) }
            guard !missing.isEmpty else { continue }
            var markersChanged = false
            var snapshotsChanged = false
            for msgId in missing {
                guard let snapshot = data.snapshots.removeValue(forKey: msgId) else { continue }
                snapshotsChanged = true
                if let marker = classifyMissing(snapshot: snapshot, existingMarker: data.markers[msgId]) {
                    data.markers[msgId] = marker
                    markersChanged = true
                }
            }
            if markersChanged || snapshotsChanged {
                accounts[accId] = data
                if markersChanged { revision += 1 }
                schedulePersist(accountId: accId)
            }
        }
    }

    /// Pure classification rule for a tracked ephemeral snapshot that is no longer in core.
    func classifyMissing(snapshot: EphemeralSnapshot, existingMarker: DisappearedMarker? = nil) -> DisappearedMarker? {
        let current = now()
        pruneAppDeleted(reference: current)
        let key = messageKey(accountId: snapshot.accountId, messageId: snapshot.messageId)
        if appDeleted.removeValue(forKey: key) != nil {
            return nil
        }
        if existingMarker != nil {
            return nil
        }
        let nowSeconds = Int64(current.timeIntervalSince1970)
        let expired: Bool
        if snapshot.ephemeralTimestamp > 0 {
            expired = nowSeconds >= snapshot.ephemeralTimestamp - Self.expirySlackSeconds
        } else {
            let earliestStart = max(snapshot.sentTimestamp, snapshot.receivedTimestamp)
            expired = earliestStart > 0 && nowSeconds >= earliestStart + snapshot.ephemeralDuration - Self.expirySlackSeconds
        }
        guard expired else { return nil }
        let disappearedAt = snapshot.ephemeralTimestamp > 0 ? min(nowSeconds, snapshot.ephemeralTimestamp) : nowSeconds
        return DisappearedMarker(
            accountId: snapshot.accountId,
            chatId: snapshot.chatId,
            messageId: snapshot.messageId,
            sortTimestamp: snapshot.sortTimestamp,
            sentTimestamp: snapshot.sentTimestamp,
            disappearedTimestamp: max(snapshot.sentTimestamp, disappearedAt),
            fromId: snapshot.fromId,
            isOutgoing: snapshot.isOutgoing,
            senderName: snapshot.senderName,
            kind: snapshot.kind,
            deliveryState: snapshot.deliveryState,
            cause: .ephemeral
        )
    }

    private func refreshUnstartedSnapshots(accountId: Int, chatId: Int, client: any CoreClient) async {
        ensureLoaded(accountId: accountId)
        let key = chatKey(accountId: accountId, chatId: chatId)
        let startedAccountGen = accountGenerations[accountId] ?? 0
        let startedChatGen = chatGenerations[key] ?? 0
        let unstarted = (accounts[accountId]?.snapshots.values ?? [Int: EphemeralSnapshot]().values)
            .filter { $0.chatId == chatId && $0.ephemeralTimestamp == 0 }
        guard !unstarted.isEmpty else { return }
        var updates: [(Int, Int64)] = []
        await withTaskGroup(of: (Int, Int64?).self) { group in
            var index = 0
            let list = Array(unstarted)
            let limit = min(Self.metadataConcurrencyLimit, list.count)
            while index < limit {
                let item = list[index]
                index += 1
                group.addTask {
                    let info = try? await client.request(
                        "get_message_info_object", [accountId, item.messageId], as: EphemeralMessageInfo.self)
                    return (item.messageId, info?.ephemeralTimestamp)
                }
            }
            while let (msgId, ts) = await group.next() {
                if let ts, ts > 0 { updates.append((msgId, ts)) }
                if index < list.count, !Task.isCancelled {
                    let next = list[index]
                    index += 1
                    group.addTask {
                        let info = try? await client.request(
                            "get_message_info_object", [accountId, next.messageId], as: EphemeralMessageInfo.self)
                        return (next.messageId, info?.ephemeralTimestamp)
                    }
                }
            }
        }
        guard !updates.isEmpty,
            !Task.isCancelled,
            (accountGenerations[accountId] ?? 0) == startedAccountGen,
            (chatGenerations[key] ?? 0) == startedChatGen,
            var data = accounts[accountId]
        else { return }
        var changed = false
        for (msgId, ts) in updates {
            if var snap = data.snapshots[msgId], snap.ephemeralTimestamp != ts {
                snap.ephemeralTimestamp = ts
                data.snapshots[msgId] = snap
                changed = true
            }
        }
        if changed {
            accounts[accountId] = data
            schedulePersist(accountId: accountId)
        }
    }

    private static func isTrackableEphemeralCandidate(_ message: ChatMessage) -> Bool {
        guard message.id > 0, !message.isInfo else { return false }
        if message.systemMessageType == "WebxdcInfoMessage" { return false }
        if message.viewType == "Webxdc", let lower = message.fileName?.lowercased(),
            lower.hasSuffix(".avatar.xdc") || lower.hasSuffix(".presence.xdc") || lower.hasSuffix(".config.xdc")
        {
            return false
        }
        return true
    }

    // MARK: - Persistence

    private func ensureLoaded(accountId: Int) {
        guard !loadedAccounts.contains(accountId) else { return }
        loadedAccounts.insert(accountId)
        let file = accountFile(accountId: accountId)
        guard let raw = try? Data(contentsOf: file),
            let decoded = try? JSONDecoder().decode(AccountData.self, from: raw)
        else { return }
        accounts[accountId] = decoded
    }

    private func loadAllAccountFilesIfNeeded() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("disappeared-"), name.hasSuffix(".json") else { continue }
            let idPart = name.dropFirst("disappeared-".count).dropLast(".json".count)
            if let accId = Int(idPart) {
                ensureLoaded(accountId: accId)
            }
        }
    }

    private func schedulePersist(accountId: Int) {
        guard let snapshot = accounts[accountId] else { return }
        let file = accountFile(accountId: accountId)
        let gen = accountGenerations[accountId] ?? 0
        let version = (writeVersions[accountId] ?? 0) + 1
        writeVersions[accountId] = version
        let previous = writeTasks[accountId]
        writeTasks[accountId] = Task { @MainActor [weak self] in
            await previous?.value
            guard let self,
                (self.accountGenerations[accountId] ?? 0) == gen,
                self.writeVersions[accountId] == version
            else { return }
            try? await Self.writeAccountData(snapshot, to: file)
        }
    }

    @concurrent private nonisolated static func writeAccountData(_ data: AccountData, to file: URL) async throws {
        var dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        let encoded = try JSONEncoder().encode(data)
        try encoded.write(to: file, options: .atomic)
    }

    @concurrent private nonisolated static func removeFile(_ file: URL) async {
        try? FileManager.default.removeItem(at: file)
    }

    private func accountFile(accountId: Int) -> URL {
        directory.appending(path: "disappeared-\(accountId).json")
    }

    private func messageKey(accountId: Int, messageId: Int) -> String {
        "\(accountId):\(messageId)"
    }

    private func chatKey(accountId: Int, chatId: Int) -> String {
        "\(accountId):\(chatId)"
    }

    private func pruneAppDeleted(reference: Date) {
        let cutoff = reference.addingTimeInterval(-60)
        appDeleted = appDeleted.filter { $0.value >= cutoff }
    }
}
