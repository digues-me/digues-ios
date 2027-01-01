import Chatmail
import CryptoKit
import Foundation
import Observation

/// Per-chat lock state with a last-modified timestamp and explicit tombstone (`locked == false`) so concurrent edits
/// across devices merge per chat without erasing unrelated locks or unlocking renamed groups.
struct ChatLockSyncEntry: Codable, Equatable, Sendable {
    var locked: Bool
    var overrideLevel: LockedChatNotificationLevel?
    var updatedAt: Date
}

/// Per-group invite decision with timestamp for conflict-free cross-device merge. Remote `.declined` only hides locally
/// and never executes a group leave automatically.
struct GroupRequestSyncEntry: Codable, Equatable, Sendable {
    var decision: GroupRequestDecision
    var updatedAt: Date
}

/// Serializable snapshot of privacy settings (locked chats, notification levels, group invite policy and per-group
/// decisions) for one profile, using SHA-256 hashes of stable cross-device chat keys so neither contact addresses nor
/// chat names appear in plaintext in iCloud Drive.
struct ChatLockSyncSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 3
    var version: Int = currentVersion
    var updatedAt: Date
    var entries: [String: ChatLockSyncEntry]
    var defaultNotificationLevel: LockedChatNotificationLevel
    var defaultNotificationUpdatedAt: Date
    var groupInvitePolicy: GroupInvitePolicy
    var groupInvitePolicyUpdatedAt: Date
    var groupRequests: [String: GroupRequestSyncEntry]

    static let empty = ChatLockSyncSnapshot(
        updatedAt: .distantPast,
        entries: [:],
        defaultNotificationLevel: .name,
        defaultNotificationUpdatedAt: .distantPast,
        groupInvitePolicy: .askConfirmation,
        groupInvitePolicyUpdatedAt: .distantPast,
        groupRequests: [:]
    )

    init(
        version: Int = currentVersion,
        updatedAt: Date,
        entries: [String: ChatLockSyncEntry],
        defaultNotificationLevel: LockedChatNotificationLevel,
        defaultNotificationUpdatedAt: Date,
        groupInvitePolicy: GroupInvitePolicy = .askConfirmation,
        groupInvitePolicyUpdatedAt: Date = .distantPast,
        groupRequests: [String: GroupRequestSyncEntry] = [:]
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.entries = entries
        self.defaultNotificationLevel = defaultNotificationLevel
        self.defaultNotificationUpdatedAt = defaultNotificationUpdatedAt
        self.groupInvitePolicy = groupInvitePolicy
        self.groupInvitePolicyUpdatedAt = groupInvitePolicyUpdatedAt
        self.groupRequests = groupRequests
    }

    private enum CodingKeys: String, CodingKey {
        case version, updatedAt, entries, defaultNotificationLevel, defaultNotificationUpdatedAt
        case groupInvitePolicy, groupInvitePolicyUpdatedAt, groupRequests
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        entries = try c.decode([String: ChatLockSyncEntry].self, forKey: .entries)
        defaultNotificationLevel = try c.decode(LockedChatNotificationLevel.self, forKey: .defaultNotificationLevel)
        defaultNotificationUpdatedAt = try c.decode(Date.self, forKey: .defaultNotificationUpdatedAt)
        groupInvitePolicy = try c.decodeIfPresent(GroupInvitePolicy.self, forKey: .groupInvitePolicy) ?? .askConfirmation
        groupInvitePolicyUpdatedAt =
            try c.decodeIfPresent(Date.self, forKey: .groupInvitePolicyUpdatedAt) ?? .distantPast
        groupRequests = try c.decodeIfPresent([String: GroupRequestSyncEntry].self, forKey: .groupRequests) ?? [:]
    }

    var hasLockedChats: Bool {
        entries.values.contains { $0.locked }
    }
}

/// Per-profile store for opt-in iCloud Drive synchronization of locked chats, per-chat notification overrides, and the
/// default locked-chat notification level. Mirrors `ChatFolderStore`'s file coordination and auto-adoption model.
@MainActor
@Observable
final class ChatLockSyncStore {
    enum CloudStatus: Equatable, Sendable {
        case idle
        case syncing
        case synced(Date)
        case unavailable
        case failed(String)
    }

    let accountId: Int
    private(set) var profileAddress: String?
    private(set) var cloudStatus: CloudStatus = .idle
    private(set) var updatedAt: Date = .distantPast
    /// Latest synced snapshot (persisted locally so chats loaded later still inherit their lock state).
    private(set) var lastSnapshot: ChatLockSyncSnapshot = .empty

    /// Opt-in iCloud Drive synchronization for this profile's locked chats.
    var syncWithICloud: Bool {
        didSet {
            guard syncWithICloud != oldValue else { return }
            defaults.set(syncWithICloud, forKey: Self.iCloudSyncKey(accountId))
            if syncWithICloud {
                startCloudSync(showProgress: true)
            } else {
                stopCloudQuery()
                cloudStatus = .idle
            }
        }
    }

    /// Called when a remote pull locks one or more chats so the host can clear delivered banners or re-lock open chats.
    @ObservationIgnored var onRemoteChatsLocked: (([Int]) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let lockDefaults: UserDefaults
    @ObservationIgnored private let localDirectory: URL
    @ObservationIgnored private let cloudDirectoryProvider: @Sendable () -> URL?
    @ObservationIgnored private var client: (any CoreClient)?
    @ObservationIgnored private var metadataQuery: NSMetadataQuery?
    @ObservationIgnored private var queryObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastObservedCloudSignature: CloudFileSignature?
    @ObservationIgnored private var consecutiveCloudFailures = 0
    @ObservationIgnored private var cloudDiscoveryTask: Task<Void, Never>?
    @ObservationIgnored private let localWrites = Coalescer()
    @ObservationIgnored private let cloudWork = Coalescer()
    /// True whenever local `ChatLockPreferences` changed and must be folded into `lastSnapshot` before reconciling.
    @ObservationIgnored private var localDirty = false
    /// Timestamp of the last local default-notification-level edit, so remote pulls don't clobber a newer local choice.
    @ObservationIgnored private var pendingDefaultLevelDate: Date?
    /// Timestamp of the last local group-invite policy edit, so remote pulls don't clobber a newer local choice.
    @ObservationIgnored private var pendingGroupPolicyDate: Date?

    init(
        accountId: Int,
        profileAddress: String? = nil,
        client: (any CoreClient)? = nil,
        defaults: UserDefaults = .standard,
        lockDefaults: UserDefaults = ChatLockPreferences.store,
        localDirectory: URL = ChatLockSyncStore.defaultLocalDirectory(),
        cloudDirectoryProvider: @escaping @Sendable () -> URL? = ChatLockSyncStore.defaultCloudDirectory
    ) {
        self.accountId = accountId
        self.profileAddress = profileAddress
        self.client = client
        self.defaults = defaults
        self.lockDefaults = lockDefaults
        self.localDirectory = localDirectory
        self.cloudDirectoryProvider = cloudDirectoryProvider
        self.syncWithICloud = defaults.bool(forKey: Self.iCloudSyncKey(accountId))
        loadLocalSync()
    }

    isolated deinit {
        cloudDiscoveryTask?.cancel()
        cloudWork.cancel()
        queryObservers.forEach(NotificationCenter.default.removeObserver)
        metadataQuery?.stop()
    }

    static func iCloudSyncKey(_ accountId: Int) -> String { "chatLock.iCloudSync.\(accountId)" }

    static func forget(
        accountId: Int, in defaults: UserDefaults = .standard, localDirectory: URL = defaultLocalDirectory()
    ) {
        defaults.removeObject(forKey: iCloudSyncKey(accountId))
        let file = localDirectory.appendingPathComponent("locks-\(accountId).json")
        try? FileManager.default.removeItem(at: file)
    }

    nonisolated static func defaultLocalDirectory() -> URL {
        let base =
            (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LockedChats", isDirectory: true)
    }

    nonisolated static func defaultCloudDirectory() -> URL? {
        let container =
            FileManager.default.url(forUbiquityContainerIdentifier: "iCloud.dev.ondori.Digues")
            ?? FileManager.default.url(forUbiquityContainerIdentifier: nil)
        return container?
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("LockedChats", isDirectory: true)
    }

    // MARK: Stable Cross-Device Chat Keys (SHA-256)

    nonisolated static func stableChatKey(
        chatType: String, name: String, isSelfTalk: Bool, isDeviceTalk: Bool, peerAddress: String?
    ) -> String {
        if isSelfTalk { return "self" }
        if isDeviceTalk { return "device" }
        if chatType == "Single", let addr = peerAddress?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !addr.isEmpty
        {
            return "single:\(addr)"
        }
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(chatType.lowercased()):\(normalized)"
    }

    nonisolated static func hashedChatKey(profileAddress: String, rawChatKey: String) -> String {
        let normalizedProfile = profileAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let payload = "\(normalizedProfile)|\(rawChatKey)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func cloudFileName(for profileAddress: String?) -> String? {
        guard let address = profileAddress?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !address.isEmpty
        else { return nil }
        let digest = SHA256.hash(data: Data(address.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "profile-\(hex).json"
    }

    func updateProfileAddress(_ address: String?, client: (any CoreClient)? = nil) {
        if let client { self.client = client }
        guard address != profileAddress else { return }
        stopCloudQuery()
        profileAddress = address
        if let address, !address.isEmpty {
            syncNow()
        }
    }

    func attachClient(_ client: (any CoreClient)?) {
        self.client = client
    }

    // MARK: Local Change Recording & Remote Application

    /// Marks local privacy state dirty and schedules a coalesced snapshot update + iCloud reconcile.
    func recordLocalChange(defaultLevelChanged: Bool = false, groupPolicyChanged: Bool = false) {
        localDirty = true
        if defaultLevelChanged { pendingDefaultLevelDate = Date() }
        if groupPolicyChanged { pendingGroupPolicyDate = Date() }
        scheduleStep()
    }

    /// Folds current local `ChatLockPreferences` and `GroupRequestPreferences` into `lastSnapshot` with per-entry
    /// timestamps and explicit tombstones. Entries for chats not present in `chatHashes` are preserved untouched.
    func foldLocalPreferences(
        chatHashes: [Int: String],
        defaultLevelChangedAt: Date? = nil,
        groupPolicyChangedAt: Date? = nil,
        now: Date = Date()
    ) -> ChatLockSyncSnapshot {
        var entries = lastSnapshot.entries
        var changed = false

        for (chatId, hash) in chatHashes {
            let isLocked = ChatLockPreferences.isLocked(accountId: accountId, chatId: chatId, in: lockDefaults)
            let overrideLevel =
                isLocked
                ? ChatLockPreferences.notificationOverride(accountId: accountId, chatId: chatId, in: lockDefaults)
                : nil
            if let existing = entries[hash] {
                if existing.locked != isLocked || existing.overrideLevel != overrideLevel {
                    entries[hash] = ChatLockSyncEntry(locked: isLocked, overrideLevel: overrideLevel, updatedAt: now)
                    changed = true
                }
            } else if isLocked {
                entries[hash] = ChatLockSyncEntry(locked: true, overrideLevel: overrideLevel, updatedAt: now)
                changed = true
            }
        }

        var defaultLevel = lastSnapshot.defaultNotificationLevel
        var defaultLevelUpdatedAt = lastSnapshot.defaultNotificationUpdatedAt
        let localDefault = ChatLockPreferences.defaultNotificationLevel(in: lockDefaults)
        if let defaultLevelChangedAt {
            defaultLevel = localDefault
            defaultLevelUpdatedAt = max(defaultLevelUpdatedAt, defaultLevelChangedAt)
            changed = true
        } else if defaultLevelUpdatedAt == .distantPast, entries.values.contains(where: \.locked) {
            defaultLevel = localDefault
            defaultLevelUpdatedAt = now
            changed = true
        }

        var groupPolicy = lastSnapshot.groupInvitePolicy
        var groupPolicyUpdatedAt = lastSnapshot.groupInvitePolicyUpdatedAt
        let localGroupPolicy = GroupRequestPreferences.policy(accountId: accountId, in: lockDefaults)
        if let groupPolicyChangedAt {
            groupPolicy = localGroupPolicy
            groupPolicyUpdatedAt = max(groupPolicyUpdatedAt, groupPolicyChangedAt)
            changed = true
        } else if groupPolicyUpdatedAt == .distantPast,
            GroupRequestPreferences.hasExplicitPolicy(accountId: accountId, in: lockDefaults)
        {
            groupPolicy = localGroupPolicy
            groupPolicyUpdatedAt = now
            changed = true
        }

        var groupRequests = lastSnapshot.groupRequests
        let localGroupStates = GroupRequestPreferences.states(accountId: accountId, in: lockDefaults)
        for (chatId, hash) in chatHashes {
            guard let decision = localGroupStates[chatId] else { continue }
            if let existing = groupRequests[hash] {
                if existing.decision != decision {
                    groupRequests[hash] = GroupRequestSyncEntry(decision: decision, updatedAt: now)
                    changed = true
                }
            } else {
                groupRequests[hash] = GroupRequestSyncEntry(decision: decision, updatedAt: now)
                changed = true
            }
        }

        let updatedAt = changed ? max(now, lastSnapshot.updatedAt) : lastSnapshot.updatedAt
        return ChatLockSyncSnapshot(
            updatedAt: updatedAt,
            entries: entries,
            defaultNotificationLevel: defaultLevel,
            defaultNotificationUpdatedAt: defaultLevelUpdatedAt,
            groupInvitePolicy: groupPolicy,
            groupInvitePolicyUpdatedAt: groupPolicyUpdatedAt,
            groupRequests: groupRequests
        )
    }

    /// Applies `snapshot` to local `ChatLockPreferences` only for chats whose hash is explicitly present in
    /// `snapshot.entries`, so renamed groups or unmatched chats are never silently unlocked.
    /// Returns chat IDs that transitioned from unlocked to locked.
    @discardableResult
    func applySnapshot(_ snapshot: ChatLockSyncSnapshot, chatHashes: [Int: String], applyDefaultLevel: Bool = true)
        -> [Int]
    {
        var newlyLocked: [Int] = []
        for (chatId, hash) in chatHashes {
            guard let entry = snapshot.entries[hash] else { continue }
            let wasLocked = ChatLockPreferences.isLocked(accountId: accountId, chatId: chatId, in: lockDefaults)
            if entry.locked != wasLocked {
                ChatLockPreferences.setLocked(entry.locked, accountId: accountId, chatId: chatId, in: lockDefaults)
                if entry.locked { newlyLocked.append(chatId) }
            }
            if entry.locked {
                let currentOverride = ChatLockPreferences.notificationOverride(
                    accountId: accountId, chatId: chatId, in: lockDefaults)
                if entry.overrideLevel != currentOverride {
                    ChatLockPreferences.setNotificationOverride(
                        entry.overrideLevel, accountId: accountId, chatId: chatId, in: lockDefaults)
                }
            }
        }
        if applyDefaultLevel,
            snapshot.defaultNotificationUpdatedAt > lastSnapshot.defaultNotificationUpdatedAt
                || (lastSnapshot.defaultNotificationUpdatedAt == .distantPast
                    && snapshot.defaultNotificationUpdatedAt > .distantPast),
            ChatLockPreferences.defaultNotificationLevel(in: lockDefaults) != snapshot.defaultNotificationLevel
        {
            ChatLockPreferences.setDefaultNotificationLevel(snapshot.defaultNotificationLevel, in: lockDefaults)
        }
        if applyDefaultLevel,
            snapshot.groupInvitePolicyUpdatedAt > lastSnapshot.groupInvitePolicyUpdatedAt
                || (lastSnapshot.groupInvitePolicyUpdatedAt == .distantPast
                    && snapshot.groupInvitePolicyUpdatedAt > .distantPast),
            GroupRequestPreferences.policy(accountId: accountId, in: lockDefaults) != snapshot.groupInvitePolicy
        {
            GroupRequestPreferences.setPolicy(snapshot.groupInvitePolicy, accountId: accountId, in: lockDefaults)
        }
        // Apply per-group decisions safely: remote `.declined` only updates local state and never triggers a core leave.
        for (chatId, hash) in chatHashes {
            guard let entry = snapshot.groupRequests[hash] else { continue }
            let localState = GroupRequestPreferences.state(accountId: accountId, chatId: chatId, in: lockDefaults)
            if localState != entry.decision {
                GroupRequestPreferences.setState(entry.decision, accountId: accountId, chatId: chatId, in: lockDefaults)
            }
        }
        lastSnapshot = snapshot
        updatedAt = snapshot.updatedAt
        saveLocal()
        return newlyLocked
    }

    // MARK: Opt-in iCloud Drive Sync

    private var cloudFileName: String? { Self.cloudFileName(for: profileAddress) }

    private var hasLocalLockedChats: Bool {
        ChatLockPreferences.allLockedChats(in: lockDefaults).contains { $0.accountId == accountId }
    }

    func syncNow() {
        if syncWithICloud {
            startCloudSync(showProgress: false)
            return
        }
        // If the user never explicitly opted out and has no local locked chats yet, adopt an existing iCloud copy.
        guard defaults.object(forKey: Self.iCloudSyncKey(accountId)) == nil,
            !hasLocalLockedChats,
            let fileName = cloudFileName,
            cloudDiscoveryTask == nil
        else { return }
        cloudDiscoveryTask = Task { [weak self] in
            guard let self else { return }
            let found = await Self.cloudCopyExists(fileName: fileName, provider: cloudDirectoryProvider)
            self.cloudDiscoveryTask = nil
            guard !Task.isCancelled, found, !syncWithICloud,
                defaults.object(forKey: Self.iCloudSyncKey(accountId)) == nil,
                !hasLocalLockedChats
            else { return }
            syncWithICloud = true
        }
    }

    private func startCloudSync(showProgress: Bool) {
        guard cloudFileName != nil else { return }
        if showProgress {
            cloudStatus = .syncing
        }
        scheduleStep()
    }

    /// Always runs the single `cloudStep()` entry point so coalesced runs never lose a pending local edit.
    private func scheduleStep() {
        cloudWork.run { [weak self] in await self?.cloudStep() }
    }

    private func cloudStep() async {
        guard let address = profileAddress, !address.isEmpty else { return }
        let hashes: [Int: String]
        if let client {
            hashes = await Self.resolveChatHashes(client: client, accountId: accountId, profileAddress: address)
        } else {
            hashes = [:]
        }
        guard !Task.isCancelled else { return }

        if localDirty
            || (lastSnapshot.updatedAt == .distantPast
                && (hasLocalLockedChats || GroupRequestPreferences.hasExplicitPolicy(accountId: accountId, in: lockDefaults)))
        {
            let defaultDate = pendingDefaultLevelDate
            let groupPolicyDate = pendingGroupPolicyDate
            localDirty = false
            pendingDefaultLevelDate = nil
            pendingGroupPolicyDate = nil
            let folded = foldLocalPreferences(
                chatHashes: hashes, defaultLevelChangedAt: defaultDate, groupPolicyChangedAt: groupPolicyDate)
            lastSnapshot = folded
            updatedAt = folded.updatedAt
            saveLocal()
        }

        guard syncWithICloud, let fileName = cloudFileName else { return }

        let localBefore = lastSnapshot
        let outcome = await Self.reconcileWithCloud(
            local: localBefore, fileName: fileName, provider: cloudDirectoryProvider)
        guard !Task.isCancelled, syncWithICloud else { return }

        switch outcome {
        case .unavailable:
            consecutiveCloudFailures = 0
            cloudStatus = .unavailable
        case .idle:
            consecutiveCloudFailures = 0
            cloudStatus = .idle
            startCloudQuery()
        case .synced(let merged, let remoteHadNewer):
            consecutiveCloudFailures = 0
            let newlyLocked = applySnapshot(merged, chatHashes: hashes, applyDefaultLevel: remoteHadNewer)
            cloudStatus = merged.updatedAt == .distantPast ? .idle : .synced(merged.updatedAt)
            if !newlyLocked.isEmpty { onRemoteChatsLocked?(newlyLocked) }
            startCloudQuery()
        case .downloading:
            startCloudQuery()
        case .failed(let message):
            consecutiveCloudFailures += 1
            cloudStatus = .failed(message)
            startCloudQuery()
        }

        // If another local edit landed while iCloud I/O was in flight, run one more pass immediately.
        if localDirty { scheduleStep() }
    }

    private func startCloudQuery() {
        guard metadataQuery == nil, let fileName = cloudFileName else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, fileName)
        queryObservers = [Notification.Name.NSMetadataQueryDidUpdate, .NSMetadataQueryDidFinishGathering].map { name in
            NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleMetadataQueryUpdate()
                }
            }
        }
        query.start()
        metadataQuery = query
    }

    /// Reconciles only when the ubiquitous file appears, changes, disappears, or needs a bounded retry after failure.
    private func handleMetadataQueryUpdate() {
        guard syncWithICloud, let query = metadataQuery else { return }
        let signature = CloudFileSignature.read(from: query)
        let previous = lastObservedCloudSignature
        guard
            CloudFileSignature.shouldReconcile(
                previous: previous, current: signature, failedRetries: consecutiveCloudFailures)
        else { return }
        if previous != signature {
            lastObservedCloudSignature = signature
            consecutiveCloudFailures = 0
        }
        startCloudSync(showProgress: false)
    }

    private func stopCloudQuery() {
        cloudDiscoveryTask?.cancel()
        cloudDiscoveryTask = nil
        queryObservers.forEach(NotificationCenter.default.removeObserver)
        queryObservers = []
        metadataQuery?.stop()
        metadataQuery = nil
        lastObservedCloudSignature = nil
        consecutiveCloudFailures = 0
    }

    // MARK: Local Cache Persistence

    private var localFileURL: URL {
        localDirectory.appendingPathComponent("locks-\(accountId).json")
    }

    private func loadLocalSync() {
        guard let data = try? Data(contentsOf: localFileURL),
            let decoded = try? JSONDecoder().decode(ChatLockSyncSnapshot.self, from: data)
        else { return }
        lastSnapshot = decoded
        updatedAt = decoded.updatedAt
    }

    private func saveLocal() {
        let url = localFileURL
        localWrites.run { [weak self] in
            guard let self else { return }
            let latest = self.lastSnapshot
            await Self.writeLocal(latest, to: url)
        }
    }

    // MARK: Chat Hash Resolution

    private struct RawChatListItem: Decodable, Sendable {
        let kind: String
        let id: Int?
        let name: String?
        let chatType: String?
        let isSelfTalk: Bool?
        let isDeviceTalk: Bool?
        let dmChatContact: Int?
    }

    /// Resolves every active and archived chat in `accountId` to its SHA-256 sync hash.
    static func resolveChatHashes(
        client: any CoreClient, accountId: Int, profileAddress: String
    ) async -> [Int: String] {
        // DC_GCL_ARCHIVED_ONLY = 1; nil returns non-archived chats.
        let activeIds = (try? await client.getChatlistEntries(accountId: accountId, listFlags: nil)) ?? []
        let archivedIds = (try? await client.getChatlistEntries(accountId: accountId, listFlags: 1)) ?? []
        let allIds = Array(Set(activeIds + archivedIds))
        guard !allIds.isEmpty else { return [:] }

        guard
            let items = try? await client.request(
                "get_chatlist_items_by_entries", [accountId, allIds], as: [String: RawChatListItem].self)
        else { return [:] }

        let dmContactIds = Array(Set(items.values.compactMap(\.dmChatContact))).sorted()
        var addressByContactId: [Int: String] = [:]
        if !dmContactIds.isEmpty,
            let contacts = try? await client.request(
                "get_contacts_by_ids", [accountId, dmContactIds], as: [String: ContactInfo].self)
        {
            for contact in contacts.values {
                addressByContactId[contact.id] = contact.address
            }
        }

        var result: [Int: String] = [:]
        result.reserveCapacity(items.count)
        for item in items.values {
            guard item.kind == "ChatListItem", let chatId = item.id else { continue }
            let peerAddress = item.dmChatContact.flatMap { addressByContactId[$0] }
            let rawKey = stableChatKey(
                chatType: item.chatType ?? "Single",
                name: item.name ?? "",
                isSelfTalk: item.isSelfTalk ?? false,
                isDeviceTalk: item.isDeviceTalk ?? false,
                peerAddress: peerAddress)
            result[chatId] = hashedChatKey(profileAddress: profileAddress, rawChatKey: rawKey)
        }
        return result
    }

    // MARK: Cloud File Coordination & Per-Entry Merge

    struct MergeResult: Equatable, Sendable {
        let merged: ChatLockSyncSnapshot
        let needsPush: Bool
        let remoteHadNewer: Bool
    }

    /// Merges two snapshots per chat hash using each entry's `updatedAt`, preserving tombstones and concurrent edits.
    nonisolated static func merge(local: ChatLockSyncSnapshot, remote: ChatLockSyncSnapshot?) -> MergeResult {
        guard let remote else {
            return MergeResult(merged: local, needsPush: local.updatedAt > .distantPast, remoteHadNewer: false)
        }
        var mergedEntries: [String: ChatLockSyncEntry] = [:]
        let allKeys = Set(local.entries.keys).union(remote.entries.keys)
        var needsPush = false
        var remoteHadNewer = false

        for key in allKeys {
            switch (local.entries[key], remote.entries[key]) {
            case (let l?, nil):
                mergedEntries[key] = l
                needsPush = true
            case (nil, let r?):
                mergedEntries[key] = r
                remoteHadNewer = true
            case (let l?, let r?):
                if l.updatedAt > r.updatedAt {
                    mergedEntries[key] = l
                    needsPush = true
                } else if r.updatedAt > l.updatedAt {
                    mergedEntries[key] = r
                    remoteHadNewer = true
                } else {
                    mergedEntries[key] = r
                    if l != r { remoteHadNewer = true }
                }
            case (nil, nil):
                break
            }
        }

        let defaultLevel: LockedChatNotificationLevel
        let defaultUpdatedAt: Date
        if local.defaultNotificationUpdatedAt > remote.defaultNotificationUpdatedAt {
            defaultLevel = local.defaultNotificationLevel
            defaultUpdatedAt = local.defaultNotificationUpdatedAt
            needsPush = true
        } else if remote.defaultNotificationUpdatedAt > local.defaultNotificationUpdatedAt {
            defaultLevel = remote.defaultNotificationLevel
            defaultUpdatedAt = remote.defaultNotificationUpdatedAt
            remoteHadNewer = true
        } else {
            defaultLevel = remote.defaultNotificationLevel
            defaultUpdatedAt = remote.defaultNotificationUpdatedAt
        }

        let groupPolicy: GroupInvitePolicy
        let groupPolicyUpdatedAt: Date
        if local.groupInvitePolicyUpdatedAt > remote.groupInvitePolicyUpdatedAt {
            groupPolicy = local.groupInvitePolicy
            groupPolicyUpdatedAt = local.groupInvitePolicyUpdatedAt
            needsPush = true
        } else if remote.groupInvitePolicyUpdatedAt > local.groupInvitePolicyUpdatedAt {
            groupPolicy = remote.groupInvitePolicy
            groupPolicyUpdatedAt = remote.groupInvitePolicyUpdatedAt
            remoteHadNewer = true
        } else {
            groupPolicy = remote.groupInvitePolicy
            groupPolicyUpdatedAt = remote.groupInvitePolicyUpdatedAt
        }

        var mergedGroupRequests: [String: GroupRequestSyncEntry] = [:]
        let allGroupKeys = Set(local.groupRequests.keys).union(remote.groupRequests.keys)
        for key in allGroupKeys {
            switch (local.groupRequests[key], remote.groupRequests[key]) {
            case (let l?, nil):
                mergedGroupRequests[key] = l
                needsPush = true
            case (nil, let r?):
                mergedGroupRequests[key] = r
                remoteHadNewer = true
            case (let l?, let r?):
                if l.updatedAt > r.updatedAt {
                    mergedGroupRequests[key] = l
                    needsPush = true
                } else if r.updatedAt > l.updatedAt {
                    mergedGroupRequests[key] = r
                    remoteHadNewer = true
                } else {
                    mergedGroupRequests[key] = r
                    if l != r { remoteHadNewer = true }
                }
            case (nil, nil):
                break
            }
        }

        let merged = ChatLockSyncSnapshot(
            updatedAt: max(local.updatedAt, remote.updatedAt),
            entries: mergedEntries,
            defaultNotificationLevel: defaultLevel,
            defaultNotificationUpdatedAt: defaultUpdatedAt,
            groupInvitePolicy: groupPolicy,
            groupInvitePolicyUpdatedAt: groupPolicyUpdatedAt,
            groupRequests: mergedGroupRequests
        )
        return MergeResult(merged: merged, needsPush: needsPush, remoteHadNewer: remoteHadNewer)
    }

    private enum CloudOutcome: Sendable {
        case unavailable
        case idle
        case synced(ChatLockSyncSnapshot, remoteHadNewer: Bool)
        case downloading
        case failed(String)
    }

    @concurrent private static func writeLocal(_ snap: ChatLockSyncSnapshot, to url: URL) async {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snap)
            try data.write(to: url, options: .atomic)
        } catch {
            // Local cache write failed; in-memory state stays intact for this session.
        }
    }

    @concurrent private static func writeCloud(
        _ snap: ChatLockSyncSnapshot, fileName: String, provider: @Sendable () -> URL?
    ) async -> String? {
        guard let directory = provider() else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent(fileName)
            let data = try JSONEncoder().encode(snap)
            var coordinatorError: NSError?
            var writeError: (any Error)?
            nonisolated(unsafe) let coordinator = NSFileCoordinator()
            await withTaskCancellationHandler {
                coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: &coordinatorError) { url in
                    do { try data.write(to: url, options: .atomic) } catch { writeError = error }
                }
            } onCancel: {
                coordinator.cancel()
            }
            return (writeError ?? coordinatorError)?.localizedDescription
        } catch {
            return error.localizedDescription
        }
    }

    @concurrent private static func cloudCopyExists(
        fileName: String, provider: @Sendable () -> URL?
    ) async -> Bool {
        guard let directory = provider() else { return false }
        let fileManager = FileManager.default
        let target = directory.appendingPathComponent(fileName)
        let placeholder = directory.appendingPathComponent(".\(fileName).icloud")
        if fileManager.fileExists(atPath: target.path) || fileManager.fileExists(atPath: placeholder.path) {
            return true
        }
        if (try? fileManager.startDownloadingUbiquitousItem(at: target)) != nil {
            return true
        }
        return false
    }

    @concurrent private static func reconcileWithCloud(
        local: ChatLockSyncSnapshot, fileName: String, provider: @Sendable () -> URL?
    ) async -> CloudOutcome {
        guard let directory = provider() else { return .unavailable }
        let target = directory.appendingPathComponent(fileName)
        let placeholder = directory.appendingPathComponent(".\(fileName).icloud")
        let fileManager = FileManager.default
        var remote: ChatLockSyncSnapshot?
        if fileManager.fileExists(atPath: target.path) {
            var coordinatorError: NSError?
            var readError: (any Error)?
            var remoteData: Data?
            nonisolated(unsafe) let coordinator = NSFileCoordinator()
            await withTaskCancellationHandler {
                coordinator.coordinate(readingItemAt: target, options: [], error: &coordinatorError) { url in
                    do { remoteData = try Data(contentsOf: url) } catch { readError = error }
                }
            } onCancel: {
                coordinator.cancel()
            }
            if let error = readError ?? coordinatorError { return .failed(error.localizedDescription) }
            do {
                remote = try JSONDecoder().decode(ChatLockSyncSnapshot.self, from: remoteData ?? Data())
            } catch {
                return .failed(error.localizedDescription)
            }
        } else if fileManager.fileExists(atPath: placeholder.path) {
            do {
                try fileManager.startDownloadingUbiquitousItem(at: target)
            } catch {
                return .failed(error.localizedDescription)
            }
            return .downloading
        } else if local.entries.isEmpty && local.updatedAt == .distantPast {
            if (try? fileManager.startDownloadingUbiquitousItem(at: target)) != nil {
                return .downloading
            }
            return .idle
        }
        let result = merge(local: local, remote: remote)
        if result.needsPush {
            if let errorMessage = await writeCloud(result.merged, fileName: fileName, provider: provider) {
                return .failed(errorMessage)
            }
        }
        return .synced(result.merged, remoteHadNewer: result.remoteHadNewer)
    }
}
