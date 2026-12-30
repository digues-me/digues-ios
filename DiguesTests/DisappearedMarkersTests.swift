import Chatmail
import Foundation
import Testing
import UIKit

@testable import Digues

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DisappearedMarkersTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(
            path: "DisappearedMarkersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSnapshot(
        accountId: Int = 1,
        chatId: Int = 10,
        messageId: Int = 100,
        sentTimestamp: Int64 = 1_700_000_000,
        receivedTimestamp: Int64 = 1_700_000_000,
        isOutgoing: Bool = true,
        kind: DisappearedMarker.Kind = .photo,
        ephemeralDuration: Int64 = 300,
        ephemeralTimestamp: Int64 = 1_700_000_300
    ) -> EphemeralSnapshot {
        EphemeralSnapshot(
            accountId: accountId,
            chatId: chatId,
            messageId: messageId,
            sortTimestamp: sentTimestamp,
            sentTimestamp: sentTimestamp,
            receivedTimestamp: receivedTimestamp,
            fromId: isOutgoing ? 1 : 42,
            isOutgoing: isOutgoing,
            senderName: isOutgoing ? nil : "Marta",
            kind: kind,
            deliveryState: isOutgoing ? 28 : 16,
            ephemeralDuration: ephemeralDuration,
            ephemeralTimestamp: ephemeralTimestamp
        )
    }

    private func makeMessage(
        id: Int,
        chatId: Int = 10,
        fromId: Int = 1,
        timestamp: Int64,
        viewType: String = "Text",
        text: String = "Hello"
    ) throws -> ChatMessage {
        let json = """
            {
              "id": \(id),
              "chatId": \(chatId),
              "fromId": \(fromId),
              "text": "\(text)",
              "state": \(fromId == 1 ? 28 : 16),
              "timestamp": \(timestamp),
              "sortTimestamp": \(timestamp),
              "receivedTimestamp": \(timestamp),
              "sender": {"id": \(fromId), "displayName": "Peer", "address": "p@example.org", "color": "#4f8ef7"},
              "viewType": "\(viewType)",
              "dimensionsWidth": 0,
              "dimensionsHeight": 0,
              "isInfo": false,
              "systemMessageType": "Unknown"
            }
            """
        return try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
    }

    private func makeChatListItem(
        id: Int,
        name: String,
        lastUpdated: Int64?,
        summaryText2: String = "Old message",
        summaryStatus: Int = 28,
        isPinned: Bool = false,
        isGroup: Bool = false
    ) throws -> ChatListItem {
        let updatedJSON = lastUpdated.map(String.init) ?? "null"
        let json = """
            {
              "id": \(id),
              "name": "\(name)",
              "color": "#4f8ef7",
              "chatType": "\(isGroup ? "Group" : "Single")",
              "lastUpdated": \(updatedJSON),
              "summaryText1": "",
              "summaryText2": "\(summaryText2)",
              "summaryStatus": \(summaryStatus),
              "freshMessageCounter": 0,
              "isGroup": \(isGroup ? "true" : "false"),
              "isDeviceTalk": false,
              "isSelfTalk": false,
              "isArchived": false,
              "isPinned": \(isPinned ? "true" : "false"),
              "isMuted": false,
              "isContactRequest": false,
              "lastMessageId": 1
            }
            """
        return try JSONDecoder().decode(ChatListItem.self, from: Data(json.utf8))
    }

    @Test func classifiesKnownAndUnknownEphemeralExpiryAndIgnoresManualDeletes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var currentSeconds: Int64 = 1_700_000_299  // 1s before expiry (within 2s slack)
        let store = DisappearedMarkerStore(directory: dir) { Date(timeIntervalSince1970: TimeInterval(currentSeconds)) }

        let knownSnap = makeSnapshot(messageId: 101, ephemeralTimestamp: 1_700_000_300)
        let expiredMarker = store.classifyMissing(snapshot: knownSnap)
        #expect(expiredMarker?.cause == .ephemeral)
        #expect(expiredMarker?.messageId == 101)

        // Remote delete well before expiry must not produce a marker.
        currentSeconds = 1_700_000_100
        #expect(store.classifyMissing(snapshot: knownSnap) == nil)

        // App-initiated delete must not produce an ephemeral marker even past expiry.
        currentSeconds = 1_700_000_500
        store.markAppDeleted(accountId: 1, messageIds: [101])
        #expect(store.classifyMissing(snapshot: knownSnap) == nil)

        // Unstarted timer (ephemeralTimestamp == 0): lower bound = max(sent, received) + duration - 2.
        let unstarted = makeSnapshot(
            messageId: 102, sentTimestamp: 1_700_000_000, receivedTimestamp: 1_700_000_050,
            ephemeralDuration: 300, ephemeralTimestamp: 0)
        currentSeconds = 1_700_000_340  // before 1_700_000_348
        #expect(store.classifyMissing(snapshot: unstarted) == nil)
        currentSeconds = 1_700_000_349  // past lower bound
        #expect(store.classifyMissing(snapshot: unstarted)?.cause == .ephemeral)
    }

    @Test func firstCauseWinsAndProfilesStayIsolated() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DisappearedMarkerStore(directory: dir)

        let viewOnce = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 50, sortTimestamp: 1_700_000_000, sentTimestamp: 1_700_000_000,
            disappearedTimestamp: 1_700_000_010, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .viewOnceOpened)
        let ephemeral = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 50, sortTimestamp: 1_700_000_000, sentTimestamp: 1_700_000_000,
            disappearedTimestamp: 1_700_000_300, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .ephemeral)
        let otherAccount = DisappearedMarker(
            accountId: 2, chatId: 10, messageId: 50, sortTimestamp: 1_700_000_000, sentTimestamp: 1_700_000_000,
            disappearedTimestamp: 1_700_000_020, fromId: 1, isOutgoing: true, senderName: nil, kind: .video,
            deliveryState: 26, cause: .viewOnceExpired)

        store.record(viewOnce)
        store.record(ephemeral)
        store.record(otherAccount)

        #expect(store.markers(accountId: 1, chatId: 10).map(\.cause) == [.viewOnceOpened])
        #expect(store.markers(accountId: 2, chatId: 10).map(\.cause) == [.viewOnceExpired])

        store.clearChat(accountId: 1, chatId: 10)
        #expect(store.markers(accountId: 1, chatId: 10).isEmpty)
        #expect(store.markers(accountId: 2, chatId: 10).count == 1)
    }

    @Test func historyInterleavesMarkersPreservesRowKeyAndGroupsSameSideEphemeralRuns() throws {
        let m1 = try makeMessage(id: 1, fromId: 1, timestamp: 1_700_000_000, text: "First")
        let m2 = try makeMessage(id: 5, fromId: 2, timestamp: 1_700_000_400, text: "Middle")

        // Two consecutive outgoing ephemeral markers before m2 should collapse into one group,
        // while a View Once marker after m2 stays separate and keeps its original row key.
        let e1 = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 2, sortTimestamp: 1_700_000_100, sentTimestamp: 1_700_000_100,
            disappearedTimestamp: 1_700_000_200, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .ephemeral)
        let e2 = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 3, sortTimestamp: 1_700_000_105, sentTimestamp: 1_700_000_105,
            disappearedTimestamp: 1_700_000_205, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .ephemeral)
        let vo = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 6, sortTimestamp: 1_700_000_500, sentTimestamp: 1_700_000_500,
            disappearedTimestamp: 1_700_000_510, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .viewOnceOpened)
        // Marker for a still-live message id (1) must be ignored to prevent duplicates.
        let duplicateLive = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 1, sortTimestamp: 1_700_000_000, sentTimestamp: 1_700_000_000,
            disappearedTimestamp: 1_700_000_010, fromId: 1, isOutgoing: true, senderName: nil, kind: .text,
            deliveryState: 28, cause: .ephemeral)

        let items = HistoryItem.build(
            [m1, m2], isGroup: false, rowKeys: [6: -99], disappearedMarkers: [duplicateLive, e1, e2, vo],
            calendar: Calendar(identifier: .gregorian))

        let disappeared = items.compactMap { item -> (DisappearedMarkerGroup, String)? in
            guard case .disappeared(let group, _) = item else { return nil }
            return (group, item.id)
        }
        #expect(disappeared.count == 2)
        #expect(disappeared[0].0.count == 2)
        #expect(disappeared[0].0.iconName == "photo")
        #expect(disappeared[1].0.count == 1)
        #expect(disappeared[1].1 == "msg--99")
    }

    @Test func chatListOverridesSummaryAndReordersUnpinnedChatsWhileRespectingDrafts() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DisappearedMarkerStore(directory: dir)

        let pinnedChat = try makeChatListItem(id: 1, name: "Pinned", lastUpdated: 1_000_000, isPinned: true)
        let newerCoreChat = try makeChatListItem(id: 2, name: "Newer", lastUpdated: 2_000_000)
        let expiredChat = try makeChatListItem(id: 3, name: "Expired", lastUpdated: 1_500_000)
        let draftChat = try makeChatListItem(
            id: 4, name: "Draft", lastUpdated: 1_200_000, summaryText2: "My draft", summaryStatus: 19)

        store.record(
            DisappearedMarker(
                accountId: 1, chatId: 3, messageId: 30, sortTimestamp: 3_000, sentTimestamp: 3_000,
                disappearedTimestamp: 3_010, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
                deliveryState: 28, cause: .viewOnceOpened))
        store.record(
            DisappearedMarker(
                accountId: 1, chatId: 4, messageId: 40, sortTimestamp: 4_000, sentTimestamp: 4_000,
                disappearedTimestamp: 4_010, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
                deliveryState: 28, cause: .viewOnceOpened))

        let rows: [ChatListStore.Row] = [
            .chat(pinnedChat), .chat(newerCoreChat), .chat(expiredChat), .chat(draftChat),
        ]
        let result = ChatListStore.applyingDisappearedMarkers(rows, accountId: 1, markerStore: store)
        let ids = result.rows.compactMap { $0.chat?.id }
        // Pinned stays first; chat 3 moves above chat 2 because its marker is at 3_000_000 ms; draft chat 4 stays untouched.
        #expect(ids == [1, 3, 2, 4])
        #expect(result.clearedPreviewChatIds == [3])
        #expect(result.rows[1].chat?.lastUpdated == 3_000_000)
        #expect(result.rows[3].chat?.summaryText2 == "My draft")
    }

    @Test func disappearedViewHeightIsCompactAndScalesWithDynamicType() {
        let marker = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 77, sortTimestamp: 1_700_000_000, sentTimestamp: 1_700_000_000,
            disappearedTimestamp: 1_700_000_010, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .viewOnceOpened)
        let group = DisappearedMarkerGroup(markers: [marker])

        let regular = HistoryDisappearedView.height(
            for: group, width: 366, regularWidth: false, appearance: MessageAppearance(),
            traits: UITraitCollection(preferredContentSizeCategory: .large), scale: 3)
        let accessible = HistoryDisappearedView.height(
            for: group, width: 366, regularWidth: false, appearance: MessageAppearance(),
            traits: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge), scale: 3)

        #expect(regular >= DiguesMetrics.Bubble.minHeight)
        #expect(regular <= 60)
        #expect(accessible >= regular)
    }

    @Test func clearAccountDropsInFlightObserveWriteBack() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DisappearedMarkerStore(directory: dir)
        let client = GatedEphemeralCore()
        let msg = try makeMessage(id: 50, fromId: 2, timestamp: 1_700_000_000, text: "Secret")

        let observeTask = Task {
            await store.observeMessages([msg], chatId: 10, accountId: 1, client: client)
        }
        await client.waitUntilInfoSuspended()
        store.clearAccount(accountId: 1)
        client.resumeInfo()
        await observeTask.value

        #expect(!store.hasSnapshot(accountId: 1, messageId: 50))
        #expect(store.markers(accountId: 1, chatId: 10).isEmpty)
    }

    @Test func fallbackHistoryRowsKeepDisappearedMarkers() throws {
        let baseTs: Int64 = 1_700_000_000
        let msg1 = try makeMessage(id: 1, timestamp: baseTs + 100)
        let msg3 = try makeMessage(id: 3, timestamp: baseTs + 300)
        let recovered2 = RecoveredMessage(id: 2, text: "Fallback", author: nil, outgoing: false)

        let earlyMarker = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 10, sortTimestamp: baseTs + 50, sentTimestamp: baseTs + 50,
            disappearedTimestamp: baseTs + 60, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .viewOnceOpened)
        let trailingMarker = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 11, sortTimestamp: baseTs + 350, sentTimestamp: baseTs + 350,
            disappearedTimestamp: baseTs + 360, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .viewOnceOpened)
        let recoveredIdMarker = DisappearedMarker(
            accountId: 1, chatId: 10, messageId: 2, sortTimestamp: baseTs + 200, sentTimestamp: baseTs + 200,
            disappearedTimestamp: baseTs + 210, fromId: 1, isOutgoing: true, senderName: nil, kind: .photo,
            deliveryState: 28, cause: .viewOnceOpened)

        let items = ChatStore.buildFallbackHistoryItems(
            visibleMessages: [msg1, msg3],
            pageIds: [1, 2, 3],
            fallbackRows: [2: recovered2],
            isGroup: false,
            rowKeys: [:],
            unreadBoundary: nil,
            rawUnreadBoundary: nil,
            liveStatusAnchorIds: [],
            liveStatusPeerName: "",
            disappearedMarkers: [earlyMarker, trailingMarker, recoveredIdMarker])

        let ids = items.compactMap(\.messageId)
        #expect(ids == [10, 1, 2, 3, 11])
    }

    @Test func failedClearHistoryPreservesDisappearedMarkersUntilDeletionSucceeds() async throws {
        let accountId = 99_812
        let chatId = 77
        let marker = DisappearedMarker(
            accountId: accountId, chatId: chatId, messageId: 501, sortTimestamp: 1_700_000_000,
            sentTimestamp: 1_700_000_000, disappearedTimestamp: 1_700_000_010, fromId: 1, isOutgoing: true,
            senderName: nil, kind: .photo, deliveryState: 28, cause: .viewOnceOpened)
        DisappearedMarkerStore.shared.record(marker)
        defer {
            DisappearedMarkerStore.shared.clearAccount(accountId: accountId)
            ViewOnceReaper.shared.clearChat(accountId: accountId, chatId: chatId)
        }
        #expect(DisappearedMarkerStore.shared.markers(accountId: accountId, chatId: chatId).count == 1)

        let core = ClearHistoryFailingCore(shouldFailDelete: true)
        let store = ChatListStore(client: core, accountId: accountId)
        await #expect(throws: ClearHistoryFailingCore.SimulatedFailure.self) {
            try await store.clearHistory(chatId)
        }
        // Failed RPC must preserve markers rather than wiping them ahead of time.
        #expect(DisappearedMarkerStore.shared.markers(accountId: accountId, chatId: chatId).count == 1)

        // Once deletion succeeds, markers for the cleared chat are removed.
        core.shouldFailDelete = false
        try await store.clearHistory(chatId)
        #expect(DisappearedMarkerStore.shared.markers(accountId: accountId, chatId: chatId).isEmpty)
    }
}

private final class ClearHistoryFailingCore: CoreClient, @unchecked Sendable {
    var shouldFailDelete: Bool

    init(shouldFailDelete: Bool) {
        self.shouldFailDelete = shouldFailDelete
    }

    struct SimulatedFailure: Error {}

    func request<R: Decodable & Sendable>(
        _ method: String, _ params: [any Encodable & Sendable], as: R.Type
    ) async throws -> R {
        switch method {
        case "get_basic_chat_info":
            let json = """
                {"id":77,"name":"Test","color":"#4f8ef7","chatType":"Single","isEncrypted":true,
                 "isContactRequest":false,"isDeviceChat":false,"isSelfTalk":false,"isMuted":false,
                 "archived":false,"pinned":false,"canSend":true}
                """
            return try JSONDecoder().decode(R.self, from: Data(json.utf8))
        case "get_chat_contacts":
            return try JSONDecoder().decode(R.self, from: Data("[1,2]".utf8))
        case "get_contact":
            let json = """
                {"id":2,"displayName":"Peer","address":"p@example.org","color":"#4f8ef7",
                 "status":"","isBlocked":false,"isBot":false,"lastSeen":0}
                """
            return try JSONDecoder().decode(R.self, from: Data(json.utf8))
        case "get_chat_media":
            return try JSONDecoder().decode(R.self, from: Data("[]".utf8))
        case "get_message_ids":
            return try JSONDecoder().decode(R.self, from: Data("[501]".utf8))
        case "delete_messages":
            if shouldFailDelete { throw SimulatedFailure() }
            return try JSONDecoder().decode(R.self, from: Data("null".utf8))
        default:
            return try JSONDecoder().decode(R.self, from: Data("null".utf8))
        }
    }
}

@MainActor
private final class GatedEphemeralCore: CoreClient, @unchecked Sendable {
    private var infoContinuation: CheckedContinuation<Void, Never>?
    private var waitContinuation: CheckedContinuation<Void, Never>?
    private var infoSuspended = false

    func waitUntilInfoSuspended() async {
        if infoSuspended { return }
        await withCheckedContinuation { continuation in
            waitContinuation = continuation
        }
    }

    func resumeInfo() {
        infoContinuation?.resume()
        infoContinuation = nil
    }

    func request<R: Decodable & Sendable>(
        _ method: String, _ params: [any Encodable & Sendable], as: R.Type
    ) async throws -> R {
        let json: String
        switch method {
        case "get_chat_ephemeral_timer":
            json = "60"
        case "get_message_info_object":
            await withCheckedContinuation { continuation in
                infoContinuation = continuation
                infoSuspended = true
                waitContinuation?.resume()
                waitContinuation = nil
            }
            json = """
                {"ephemeralTimer":{"kind":"enabled","duration":60},"ephemeralTimestamp":1700000060}
                """
        default:
            json = "null"
        }
        return try JSONDecoder().decode(R.self, from: Data(json.utf8))
    }
}
