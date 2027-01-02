import Foundation
import Testing

@testable import Digues

@MainActor
struct ChatPreloadTests {
    @Test func readyStoreIncludesHeaderAndHistory() async {
        let store = await ChatPreload.load(FakeChatCore(), accountId: 1, chatId: 10, timeout: .seconds(10))
        #expect(store.chat?.id == 10)
        #expect(store.messages.map(\.id) == [1])
    }

    // Holding the first read past the timeout proves the waiting route returns while that load is still running.
    @Test(.timeLimit(.minutes(1))) func cancelledOpenAndReopenOfSameChatKeepTheirOwnStores() async throws {
        let core = FakeChatCore()
        core.hold("get_full_chat_by_id#1")
        let first = Task { await ChatPreload.load(core, accountId: 1, chatId: 10) }
        try await core.waitUntilHeld("get_full_chat_by_id#1")
        first.cancel()

        let reopened = await ChatPreload.load(core, accountId: 1, chatId: 10, timeout: .seconds(10))
        let slow = await first.value
        #expect(reopened !== slow)
        #expect(reopened.chat?.id == 10)
        #expect(slow.chat == nil)

        core.hold("get_messages#2")  // the reopened load made the first call
        core.release("get_full_chat_by_id#1")
        try await core.waitUntilHeld("get_messages#2")
        #expect(slow.chat?.id == 10)
        #expect(reopened.messages.map(\.id) == [1])
        core.release("get_messages#2")
    }

    @Test func openSeedsImmediatelyFromSnapshotCacheAndRespectsLockedAndForget() async {
        let cache = ChatSnapshotCache(maxEntries: 2)
        let core = FakeChatCore()
        let first = ChatStore(client: core, accountId: 1, chatId: 10, snapshotCache: cache)
        await first.loadNow()
        #expect(first.messages.map(\.id) == [1])
        #expect(cache.snapshot(accountId: 1, chatId: 10) != nil)

        // Warm open seeds header and messages synchronously before any RPC finishes (0 ms wait).
        core.hold("get_full_chat_by_id#2")
        let warm = await ChatPreload.open(core, accountId: 1, chatId: 10, cachesSnapshot: true, cache: cache)
        #expect(warm.chat?.id == 10)
        #expect(warm.messages.map(\.id) == [1])
        #expect(warm.hasLoadedHistory == true)

        // Locked chats (`cachesSnapshot: false`) never seed from cache.
        let locked = await ChatPreload.open(
            core, accountId: 1, chatId: 10, cachesSnapshot: false, cache: cache, coldTimeout: .zero)
        #expect(locked.chat == nil)
        #expect(locked.messages.isEmpty)

        // Forgetting an account drops its cached snapshots.
        cache.forget(accountId: 1)
        #expect(cache.snapshot(accountId: 1, chatId: 10) == nil)
        core.release("get_full_chat_by_id#2")
    }

    @Test func openDetectsEvictedNativeCardAndDoesNotServeSnapshotWithMissingCard() async throws {
        let accountId = 99_612
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "digues-preload-evict-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            BotRuntimeRegistry.shared.forget(accountId: accountId)
            WebxdcNativeStore.shared.forget(accountId: accountId)
            AskStore.shared.forget(accountId: accountId)
            PresenceStore.shared.forget(accountId: accountId)
            BotProfileIndex.shared.forget(accountId: accountId)
        }

        let askZip = StickerPackInstallTests.zip([
            StickerPackInstallTests.File(
                name: "native.json", data: Data(#"{"schema":1,"type":"ask","version":1}"#.utf8))
        ])
        let askURL = dir.appendingPathComponent("confirm.ask.xdc")
        try askZip.write(to: askURL)

        let cache = ChatSnapshotCache(maxEntries: 4)
        let core = FakeChatCore()
        core.setGroupMembers([1, 7], bots: [7])
        core.setIds([1])
        core.setIncoming([1])
        core.setViewType(1, "Webxdc")
        core.setFileName(1, "confirm.ask.xdc")
        core.setApp(1, file: askURL.path)
        core.setDownloadState(1, "Done")
        core.setWebxdcStatusUpdates(
            1,
            #"[{"serial":1,"payload":{"v":1,"seq":1,"state":"open","prompt":"Confirm?","options":[{"id":"ok","label":"OK"}]}}]"#
        )

        let initial = ChatStore(client: core, accountId: accountId, chatId: 10, snapshotCache: cache)
        await initial.loadNow()
        #expect(cache.snapshot(accountId: accountId, chatId: 10) != nil)
        #expect(AskStore.shared.state(accountId: accountId, messageId: 1)?.snapshot != nil)

        // While AskStore is warm, ChatPreload.open reuses the snapshot synchronously (0 ms wait).
        core.hold("get_full_chat_by_id#2")
        let warm = await ChatPreload.open(
            core, accountId: accountId, chatId: 10, cachesSnapshot: true, cache: cache, coldTimeout: .zero)
        #expect(warm.hasLoadedHistory)
        #expect(warm.messages.map(\.id) == [1])
        try await core.waitUntilHeld("get_full_chat_by_id#2")
        core.release("get_full_chat_by_id#2")

        // Simulate LRU eviction of the AskStore entry while ChatSnapshotCache still holds the chat snapshot.
        AskStore.shared.forget(accountId: accountId)
        #expect(AskStore.shared.state(accountId: accountId, messageId: 1) == nil)
        #expect(cache.snapshot(accountId: accountId, chatId: 10) != nil)

        // ChatPreload.open must detect the evicted card, invalidate the stale snapshot, and refuse to serve
        // Frame 0 with a missing card.
        core.hold("get_full_chat_by_id#3")
        let stale = await ChatPreload.open(
            core, accountId: accountId, chatId: 10, cachesSnapshot: true, cache: cache, coldTimeout: .zero)
        #expect(!stale.hasLoadedHistory)
        #expect(stale.messages.isEmpty)
        #expect(cache.snapshot(accountId: accountId, chatId: 10) == nil)
        try await core.waitUntilHeld("get_full_chat_by_id#3")
        core.release("get_full_chat_by_id#3")
    }
}
