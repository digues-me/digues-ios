import Chatmail
import Foundation
import Network
import Observation
import os

/// Per-account cache of core's `download_limit` setting (0 = Any Size, > 0 = byte limit, nil = not yet loaded).
/// Populated lazily in `ChatStore.load()` so scroll/prefetch and history filtering make zero RPCs.
@MainActor @Observable
final class DownloadLimitCache {
    static let shared = DownloadLimitCache()

    private var limits: [Int: Int] = [:]
    @ObservationIgnored private var generations: [Int: Int] = [:]
    @ObservationIgnored private var observers: [Int: [UUID: @MainActor () -> Void]] = [:]

    func limit(for accountId: Int) -> Int? {
        limits[accountId]
    }

    func generation(for accountId: Int) -> Int {
        generations[accountId] ?? 0
    }

    func addObserver(for accountId: Int, _ handler: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        observers[accountId, default: [:]][token] = handler
        return token
    }

    func removeObserver(_ token: UUID, for accountId: Int) {
        observers[accountId]?.removeValue(forKey: token)
        if observers[accountId]?.isEmpty == true {
            observers.removeValue(forKey: accountId)
        }
    }

    @discardableResult
    func set(_ value: Int, for accountId: Int) -> Bool {
        generations[accountId, default: 0] &+= 1
        let clamped = max(0, value)
        guard limits[accountId] != clamped else { return false }
        limits[accountId] = clamped
        notifyObservers(for: accountId)
        return true
    }

    @discardableResult
    func setIfCurrent(_ limit: Int, for accountId: Int, generation: Int) -> Bool {
        guard (generations[accountId] ?? 0) == generation else { return false }
        return set(limit, for: accountId)
    }

    func forget(accountId: Int) {
        generations[accountId, default: 0] &+= 1
        let removed = limits.removeValue(forKey: accountId)
        if removed != nil {
            notifyObservers(for: accountId)
        }
    }

    private func notifyObservers(for accountId: Int) {
        guard let handlers = observers[accountId]?.values, !handlers.isEmpty else { return }
        for handler in Array(handlers) {
            handler()
        }
    }

    /// Parses core's `download_limit` config string: unset (`nil` or empty) or `"0"` maps to `0` (Any Size).
    nonisolated static func parse(_ raw: String?) -> Int? {
        guard let raw, !raw.isEmpty else { return 0 }
        guard let value = Int(raw), value >= 0 else { return nil }
        return value
    }
}

enum InChatNetworkKind: Sendable, Equatable {
    case wifi
    case cellular
    case unavailable
}

struct InChatNetworkState: Sendable, Equatable {
    let kind: InChatNetworkKind
    let isConstrained: Bool

    static let wifi = InChatNetworkState(kind: .wifi, isConstrained: false)
}

/// Tracks whether the device is on Wi-Fi, cellular, or Low Data Mode for in-chat media prefetch.
final class InChatNetworkMonitor: Sendable {
    static let shared = InChatNetworkMonitor()
    nonisolated static let didUpdateNotification = Notification.Name("DiguesInChatNetworkMonitorDidUpdate")

    private let state = OSAllocatedUnfairLock(initialState: InChatNetworkState(kind: .unavailable, isConstrained: false))
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.ondori.Digues.in-chat-network-monitor", qos: .utility)

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let kind: InChatNetworkKind
            if path.status != .satisfied {
                kind = .unavailable
            } else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                kind = .wifi
            } else {
                kind = .cellular
            }
            let next = InChatNetworkState(kind: kind, isConstrained: path.isConstrained)
            let changed = self?.state.withLock { current -> Bool in
                guard current != next else { return false }
                current = next
                return true
            }
            if changed == true {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
                }
            }
        }
        monitor.start(queue: queue)
    }

    var current: InChatNetworkState { state.withLock { $0 } }
}

/// Decides which undownloaded messages in an open chat should be fetched automatically (visible rows + next 3 media items).
enum InChatMediaPrefetch {
    nonisolated static let isEnabledKey = "autoDownloadInOpenChats"
    nonisolated static let wifiMediaLimitBytes = 10 * 1024 * 1024
    nonisolated static let cellularMediaLimitBytes = 3 * 1024 * 1024
    nonisolated static let wifiVideoLimitBytes = 10 * 1024 * 1024
    nonisolated static let wifiFileLimitBytes = 3 * 1024 * 1024
    nonisolated static let defaultAheadLimit = 3
    nonisolated static let maxQueueSize = 12

    nonisolated static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: isEnabledKey) as? Bool ?? true
    }

    nonisolated static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: isEnabledKey)
    }

    nonisolated static func isMediaViewType(_ viewType: String) -> Bool {
        switch viewType {
        case "Image", "Gif", "Sticker", "Video", "Voice", "Audio", "File": true
        default: false
        }
    }

    /// Whether core will auto-download a Post-Message of `fileBytes` under `downloadLimit`.
    /// Core compares the RFC822 MIME size (base64 + encryption adds ~33-38% over `fileBytes`) against `download_limit`,
    /// so a positive limit uses `fileBytes * 1.5 <= downloadLimit` (overflow-safe) so a message is never both hidden and
    /// skipped by core. Unknown (`nil`) returns `false` so failed reads never hide messages or assume auto-download.
    nonisolated static func coreWillAutoDownload(fileBytes: Int64, downloadLimit: Int?) -> Bool {
        guard let downloadLimit, downloadLimit >= 0 else { return false }
        if downloadLimit == 0 { return true }
        guard fileBytes >= 0 else { return false }
        let lhs = fileBytes.multipliedReportingOverflow(by: 3)
        let rhs = Int64(downloadLimit).multipliedReportingOverflow(by: 2)
        if lhs.overflow { return false }
        if rhs.overflow { return true }
        return lhs.partialValue <= rhs.partialValue
    }

    /// Photos, GIFs, stickers and voice/audio qualify up to 10 MB on Wi-Fi and 3 MB on cellular;
    /// videos (<= 10 MB) and files (<= 3 MB) qualify on Wi-Fi only. Never prefetches unaccepted chats,
    /// unknown file sizes, `Failure` items (manual tap only), or messages core is already auto-downloading.
    nonisolated static func shouldPrefetch(
        _ message: ChatMessage,
        network: InChatNetworkState,
        isEnabled: Bool,
        powerSavingAllows: Bool,
        isAcceptedChat: Bool = true,
        downloadLimit: Int?
    ) -> Bool {
        guard isAcceptedChat, isEnabled, powerSavingAllows, !network.isConstrained, network.kind != .unavailable else {
            return false
        }
        guard let downloadLimit else { return false }
        guard message.downloadState == "Available" else { return false }
        guard let bytes = message.fileBytes, bytes > 0 else { return false }
        guard !coreWillAutoDownload(fileBytes: bytes, downloadLimit: downloadLimit) else { return false }
        switch message.viewType {
        case "Image", "Gif", "Sticker", "Voice", "Audio":
            let limit = network.kind == .wifi ? wifiMediaLimitBytes : cellularMediaLimitBytes
            return bytes <= limit
        case "Video":
            return network.kind == .wifi && bytes <= wifiVideoLimitBytes
        case "File":
            return network.kind == .wifi && bytes <= wifiFileLimitBytes
        default:
            return false
        }
    }

    /// Picks qualifying `Available` messages from the visible rows plus up to `limitAhead` media items in the scroll direction.
    /// `items` is ordered newest-first (matching `ChatHistoryViewController.orderedIds`).
    nonisolated static func candidates(
        items: [HistoryItem],
        visibleIndices: [Int],
        scrollingToOlder: Bool,
        network: InChatNetworkState,
        isEnabled: Bool,
        powerSavingAllows: Bool,
        isAcceptedChat: Bool = true,
        downloadLimit: Int?,
        limitAhead: Int = defaultAheadLimit
    ) -> [ChatMessage] {
        guard isAcceptedChat, isEnabled, powerSavingAllows, !network.isConstrained, network.kind != .unavailable,
            let downloadLimit, downloadLimit > 0, !items.isEmpty
        else {
            return []
        }
        let validVisible = visibleIndices.filter(items.indices.contains).sorted()
        let activeVisible = validVisible.isEmpty ? Array(0..<min(items.count, 10)) : validVisible

        var result: [ChatMessage] = []
        var seen: Set<Int> = []
        for index in activeVisible {
            for message in messages(in: items[index]) where seen.insert(message.id).inserted {
                if shouldPrefetch(
                    message, network: network, isEnabled: isEnabled, powerSavingAllows: powerSavingAllows,
                    isAcceptedChat: isAcceptedChat, downloadLimit: downloadLimit)
                {
                    result.append(message)
                }
            }
        }

        guard limitAhead > 0, let firstVisible = activeVisible.first, let lastVisible = activeVisible.last else {
            return result
        }
        let aheadIndices: [Int] =
            scrollingToOlder
            ? Array((lastVisible + 1)..<items.count)
            : Array((0..<firstVisible).reversed())
        var mediaCount = 0
        for index in aheadIndices {
            for message in messages(in: items[index]) {
                guard isMediaViewType(message.viewType) else { continue }
                mediaCount += 1
                if seen.insert(message.id).inserted,
                    shouldPrefetch(
                        message, network: network, isEnabled: isEnabled, powerSavingAllows: powerSavingAllows,
                        isAcceptedChat: isAcceptedChat, downloadLimit: downloadLimit)
                {
                    result.append(message)
                }
                if mediaCount >= limitAhead { return result }
            }
        }
        return result
    }

    private nonisolated static func messages(in item: HistoryItem) -> [ChatMessage] {
        guard case let .message(message, _, _, _, _, _, album, _, _) = item else { return [] }
        return album.isEmpty ? [message] : album
    }
}
