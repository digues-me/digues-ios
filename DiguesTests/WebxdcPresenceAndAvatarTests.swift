import Chatmail
import Foundation
import Testing

@testable import Digues

@Suite("WebxdcNative presence v1 and bot-avatar v1")
struct WebxdcPresenceAndAvatarTests {
    @Test func nativeManifestParsesPresenceAndBotAvatar() {
        let presenceData = Data(#"{"schema":1,"type":"presence","version":1}"#.utf8)
        let presence = WebxdcNativeManifest.parse(presenceData)
        #expect(presence.flatMap(WebxdcNativeType.resolve) == .presenceV1)

        let avatarData = Data(#"{"schema":1,"type":"bot-avatar","version":1}"#.utf8)
        let avatar = WebxdcNativeManifest.parse(avatarData)
        #expect(avatar.flatMap(WebxdcNativeType.resolve) == .botAvatarV1)

        let badVersion = Data(#"{"schema":1,"type":"bot-avatar","version":2}"#.utf8)
        #expect(WebxdcNativeManifest.parse(badVersion).flatMap(WebxdcNativeType.resolve) == nil)
    }

    @Test func botAvatarTrustRequiresIncomingOneToOneBot() {
        #expect(
            WebxdcNativeTrust.allows(
                .botAvatarV1, in: .init(isOutgoing: false, isOneToOneChat: true, isPeerBot: true)))
        #expect(
            !WebxdcNativeTrust.allows(
                .botAvatarV1, in: .init(isOutgoing: true, isOneToOneChat: true, isPeerBot: true)))
        #expect(
            !WebxdcNativeTrust.allows(
                .botAvatarV1, in: .init(isOutgoing: false, isOneToOneChat: false, isPeerBot: true)))
        #expect(
            !WebxdcNativeTrust.allows(
                .botAvatarV1, in: .init(isOutgoing: false, isOneToOneChat: true, isPeerBot: false)))
    }

    @Test func presenceFrameRoundTripAndMonotonicSeq() throws {
        let sid = "0123456789abcdef0123456789abcdef"
        let body1 = Data(#"{"v":1,"t":"presence","kind":"thinking","label":"  Checking calendar…\u200E "}"#.utf8)
        let body2 = Data(#"{"v":1,"t":"presence","kind":"working","label":"Running tests","ttlMs":8000}"#.utf8)
        let bodyStale = Data(#"{"v":1,"t":"presence","kind":"error"}"#.utf8)

        let f1 = try #require(WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: 0, body: body1))
        let f2 = try #require(WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: 1, body: body2))
        let fDup = try #require(WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: 1, body: bodyStale))
        let fOld = try #require(WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: 0, body: bodyStale))

        var reducer = PresenceFrameReducer()
        let e1 = reducer.apply(f1, isBot: true, isGroup: false)
        #expect(e1?.kind == .thinking)
        #expect(e1?.label == "Checking calendar…")
        #expect(e1?.ttlMs == 6000)

        let e2 = reducer.apply(f2, isBot: true, isGroup: false)
        #expect(e2?.kind == .working)
        #expect(e2?.label == "Running tests")
        #expect(e2?.ttlMs == 8000)

        #expect(reducer.apply(fDup, isBot: true, isGroup: false) == nil)
        #expect(reducer.apply(fOld, isBot: true, isGroup: false) == nil)
        #expect(reducer.current?.kind == .working)
    }

    @Test func presenceEnforcesBotOnlyKindsAndLabels() {
        let humanTyping = Data(#"{"v":1,"t":"presence","kind":"typing","label":123,"ttlMs":4000}"#.utf8)
        let parsedHuman = PresenceEvent.parse(humanTyping, isBot: false, isGroup: false)
        #expect(parsedHuman?.kind == .typing)
        #expect(parsedHuman?.label == nil)

        let lineSep = Data(#"{"v":1,"t":"presence","kind":"thinking","label":"Line1\u2028Line2"}"#.utf8)
        #expect(PresenceEvent.parse(lineSep, isBot: true, isGroup: false)?.label == "Line1Line2")

        let humanThinking = Data(#"{"v":1,"t":"presence","kind":"thinking"}"#.utf8)
        #expect(PresenceEvent.parse(humanThinking, isBot: false, isGroup: false) == nil)

        let badTTL = Data(#"{"v":1,"t":"presence","kind":"thinking","ttlMs":500}"#.utf8)
        #expect(PresenceEvent.parse(badTTL, isBot: true, isGroup: false) == nil)
    }

    @Test @MainActor func presenceStoreAppliesAndClearsIdle() {
        let store = PresenceStore.shared
        let accountId = 9901
        let chatId = 42
        defer { store.forget(accountId: accountId) }

        store.apply(
            event: PresenceEvent(kind: .thinking, actor: nil, label: "Checking…", ttlMs: 5000),
            accountId: accountId,
            chatId: chatId
        )
        #expect(store.active(accountId: accountId, chatId: chatId)?.kind == .thinking)
        #expect(store.active(accountId: accountId, chatId: chatId)?.displayText == "Checking…")

        store.apply(
            event: PresenceEvent(kind: .idle, actor: nil, label: nil, ttlMs: 5000),
            accountId: accountId,
            chatId: chatId
        )
        #expect(store.active(accountId: accountId, chatId: chatId) == nil)
    }

    @Test func botAvatarManifestValidation() {
        let valid = Data(
            #"{"v":1,"rev":2,"poster":"idle.png","states":{"idle":{"file":"idle.tgs","loop":true},"thinking":{"file":"think.json","loop":true},"working":{"file":"work.webp","loop":true}}}"#
                .utf8)
        let parsed = BotAvatarManifest.parse(valid)
        #expect(parsed?.rev == 2)
        #expect(parsed?.poster == "idle.png")
        #expect(parsed?.states.count == 3)

        let badTraversal = Data(
            #"{"v":1,"rev":1,"poster":"../idle.png","states":{"idle":{"file":"idle.tgs","loop":true}}}"#.utf8)
        #expect(BotAvatarManifest.parse(badTraversal) == nil)

        let badExt = Data(
            #"{"v":1,"rev":1,"poster":"idle.png","states":{"idle":{"file":"idle.gif","loop":true}}}"#.utf8)
        #expect(BotAvatarManifest.parse(badExt) == nil)
    }

    @Test @MainActor func downloadPendingNativePacksDedupesAndCapsNewestFour() async throws {
        let core = FakeChatCore(singleContactId: 5, isBotPeer: true)
        let events = EventDispatcher(client: core)
        let store = PresenceStore.shared
        let accountId = 9902
        let chatId = 10
        store.attach(client: core, events: events)
        defer { store.forget(accountId: accountId) }

        core.hold("download_full_message#4")
        store.downloadPendingNativePacks(accountId: accountId, chatId: chatId, messageIds: [1, 2, 3, 4, 5, 6])
        // Overlapping call while the batch is in flight must not double-request ids 6..3.
        store.downloadPendingNativePacks(accountId: accountId, chatId: chatId, messageIds: [3, 4, 5, 6])
        try await core.waitUntilHeld("download_full_message#4")
        #expect(core.calls("download_full_message") == 4)
        core.release("download_full_message#4")

        // Next batch after 6..3 succeed must filter out already-requested ids first, then fetch 2 and 1.
        core.hold("download_full_message#6")
        store.downloadPendingNativePacks(accountId: accountId, chatId: chatId, messageIds: [1, 2, 3, 4, 5, 6])
        try await core.waitUntilHeld("download_full_message#6")
        #expect(core.calls("download_full_message") == 6)
        core.release("download_full_message#6")
    }
}
