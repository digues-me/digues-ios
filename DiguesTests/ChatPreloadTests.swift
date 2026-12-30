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
}
