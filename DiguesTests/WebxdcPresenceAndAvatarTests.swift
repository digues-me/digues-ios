import Chatmail
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers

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

    @Test @MainActor func downloadPendingNativeAppsDedupesAndCapsNewestFour() async throws {
        let core = FakeChatCore(singleContactId: 5, isBotPeer: true)
        let events = EventDispatcher(client: core)
        let store = PresenceStore.shared
        let accountId = 9902
        let chatId = 10
        store.attach(client: core, events: events)
        defer { store.forget(accountId: accountId) }

        core.hold("download_full_message#4")
        store.downloadPendingNativeApps(accountId: accountId, chatId: chatId, messageIds: [1, 2, 3, 4, 5, 6])
        // Overlapping call while the batch is in flight must not double-request ids 6..3.
        store.downloadPendingNativeApps(accountId: accountId, chatId: chatId, messageIds: [3, 4, 5, 6])
        try await core.waitUntilHeld("download_full_message#4")
        #expect(core.calls("download_full_message") == 4)
        core.release("download_full_message#4")

        // Next batch after 6..3 succeed must filter out already-requested ids first, then fetch 2 and 1.
        core.hold("download_full_message#6")
        store.downloadPendingNativeApps(accountId: accountId, chatId: chatId, messageIds: [1, 2, 3, 4, 5, 6])
        try await core.waitUntilHeld("download_full_message#6")
        #expect(core.calls("download_full_message") == 6)
        core.release("download_full_message#6")
    }

    @Test @MainActor func clearHistoryPreservesSilentBotPacksAndMarksNoticed() async throws {
        let core = BotClearHistoryCore(isBot: true)
        let peerInfo = PeerInfoStore(client: core, accountId: 1, chatId: 10)
        await peerInfo.clearHistory()

        // Keeps 2 (.presence.xdc), 3 (.avatar.xdc), 4 (.config.xdc), 5 (pending pre-message).
        // Deletes 1 (normal text), 6 (ordinary Mini App), 7 (outgoing .avatar.xdc).
        #expect(core.deletedIds == [1, 6, 7])
        #expect(core.noticedChats == [10])
    }

    @Test @MainActor func chatListClearHistoryPreservesSilentBotPacks() async throws {
        let core = BotClearHistoryCore(isBot: true)
        let list = ChatListStore(client: core, accountId: 1)
        try await list.clearHistory(10)

        #expect(core.deletedIds == [1, 6, 7])
        #expect(core.noticedChats == [10])
    }

    @Test @MainActor func clearHistoryDeletesNothingOnIncompleteRead() async {
        let core = BotClearHistoryCore(isBot: true, omitMessageId: 2)
        let peerInfo = PeerInfoStore(client: core, accountId: 1, chatId: 10)
        await peerInfo.clearHistory()

        #expect(core.deletedIds.isEmpty)
        #expect(core.noticedChats.isEmpty)
    }

    @Test @MainActor func clearHistoryDeletesEverythingInHumanSingleChat() async {
        let core = BotClearHistoryCore(isBot: false)
        let peerInfo = PeerInfoStore(client: core, accountId: 1, chatId: 10)
        await peerInfo.clearHistory()

        #expect(core.deletedIds == [1, 2, 3, 4, 5, 6, 7])
        #expect(core.noticedChats.isEmpty)
    }

    @Test @MainActor func clearHistoryDeletesNothingWhenPeerContactMissing() async {
        let core = BotClearHistoryCore(isBot: true, chatContacts: [1])
        let peerInfo = PeerInfoStore(client: core, accountId: 1, chatId: 10)
        await peerInfo.clearHistory()

        #expect(core.deletedIds.isEmpty)
        #expect(core.noticedChats.isEmpty)
    }

    @Test @MainActor func peerInfoAppsPaneHidesSilentBotPacks() async {
        let core = BotClearHistoryCore(isBot: true)
        let peerInfo = PeerInfoStore(client: core, accountId: 1, chatId: 10)
        await peerInfo.loadNow(isGroup: false, peerId: 5)

        // Only ordinary Mini App (6) and outgoing .avatar.xdc (7) appear in Apps; incoming silent packs are hidden.
        #expect(peerInfo.media[.apps]?.map(\.id) == [7, 6])
    }

    @Test func sevenMegabyteAvatarPreMessageIsHiddenWhileGeneralMiniAppIsNot() throws {
        let avatarJSON = """
            {"id":20,"chatId":10,"fromId":5,"text":" [Mini App – 7.0 MiB]","state":10,
             "timestamp":20,"sortTimestamp":20,"receivedTimestamp":20,"downloadState":"Available",
             "fileBytes":7340032,"fileName":"Bot Avatar",
             "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
             "viewType":"Text","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
            """
        let generalJSON = """
            {"id":21,"chatId":10,"fromId":5,"text":" [Mini App – 7.0 MiB]","state":10,
             "timestamp":21,"sortTimestamp":21,"receivedTimestamp":21,"downloadState":"Available",
             "fileBytes":7340032,"fileName":"Chess Game",
             "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
             "viewType":"Text","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
            """
        let avatarMsg = try JSONDecoder().decode(ChatMessage.self, from: Data(avatarJSON.utf8))
        let generalMsg = try JSONDecoder().decode(ChatMessage.self, from: Data(generalJSON.utf8))

        #expect(avatarMsg.isPendingWebxdcPreMessage)
        #expect(avatarMsg.isSilentNativeWebxdcCandidate)
        #expect(!generalMsg.isPendingWebxdcPreMessage)
        #expect(!generalMsg.isSilentNativeWebxdcCandidate)
    }

    @Test func botAvatarManifestParsesFloatingVideoAndDefaultsCircle() throws {
        let floatingJSON = """
            {
              "v": 1,
              "rev": 3,
              "poster": "poster.png",
              "flat": "flat.png",
              "presentation": "floating",
              "states": {
                "idle": { "file": "idle.mov", "fallback": "idle.webm", "loop": true }
              }
            }
            """
        let parsed = try #require(BotAvatarManifest.parse(Data(floatingJSON.utf8)))
        #expect(parsed.presentation == .floating)
        #expect(parsed.flat == "flat.png")
        #expect(parsed.hasVideoStates)
        #expect(parsed.effectiveMaxArchiveBytes == BotAvatarManifest.maxVideoArchiveBytes)
        #expect(parsed.states[.idle]?.fallback == "idle.webm")

        let legacyJSON = """
            {
              "v": 1,
              "rev": 1,
              "poster": "idle.png",
              "states": { "idle": { "file": "idle.tgs", "loop": true } }
            }
            """
        let legacy = try #require(BotAvatarManifest.parse(Data(legacyJSON.utf8)))
        #expect(legacy.presentation == .circle)
        #expect(!legacy.hasVideoStates)
        #expect(legacy.effectiveMaxArchiveBytes == BotAvatarManifest.maxArchiveBytes)
    }

    @Test @MainActor func botAvatarStoreHydratesFromDiskAndCleansUpOnForget() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("digues-bot-avatar-store-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let folder = tempRoot.appendingPathComponent("7/42-100-rev2", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.appendingPathComponent("poster.png"))
        let meta = PersistedBotAvatarMeta(rev: 2, presentation: .floating, idleVideoFile: "idle.mov")
        try JSONEncoder().encode(meta).write(to: folder.appendingPathComponent("meta.json"))
        try Data([0x00]).write(to: folder.appendingPathComponent("idle.mov"))

        let store = BotAvatarStore(cacheRoot: tempRoot)
        let beforeRev = store.revision
        store.hydrateFromDisk(accountId: 7)
        #expect(store.revision > beforeRev)
        let cached = try #require(store.chatListAvatar(accountId: 7, chatId: 42))
        #expect(cached.rev == 2)
        #expect(cached.presentation == .floating)
        #expect(cached.idleVideoURL?.lastPathComponent == "idle.mov")

        let afterHydrateRev = store.revision
        store.forget(accountId: 7)
        #expect(store.revision > afterHydrateRev)
        #expect(store.chatListAvatar(accountId: 7, chatId: 42) == nil)
        #expect(!FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("7").path))
    }

    @Test @MainActor func botAvatarStoreInvalidatesStalePersistedEntryOnlyForMatchingPosterURL() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("digues-bot-avatar-invalidate-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let folder = tempRoot.appendingPathComponent("9/42-100-rev2", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let posterURL = folder.appendingPathComponent("poster.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: posterURL)
        let meta = PersistedBotAvatarMeta(rev: 2, presentation: .floating, idleVideoFile: nil)
        try JSONEncoder().encode(meta).write(to: folder.appendingPathComponent("meta.json"))

        let store = BotAvatarStore(cacheRoot: tempRoot)
        store.hydrateFromDisk(accountId: 9)
        let hydratedRev = store.revision
        #expect(store.chatListAvatar(accountId: 9, chatId: 42)?.posterURL == posterURL)

        // A stale read failure for an older URL must not clear a newer entry.
        store.invalidatePersistedAvatar(
            accountId: 9, chatId: 42, posterURL: tempRoot.appendingPathComponent("9/42-99-rev1/poster.png"))
        #expect(store.revision == hydratedRev)
        #expect(store.chatListAvatar(accountId: 9, chatId: 42) != nil)

        // Invalidating the matching URL clears the stale entry and bumps revision.
        store.invalidatePersistedAvatar(accountId: 9, chatId: 42, posterURL: posterURL)
        #expect(store.revision > hydratedRev)
        #expect(store.chatListAvatar(accountId: 9, chatId: 42) == nil)
    }

    @Test @MainActor func botAvatarScanSkipsContactRequests() async {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("digues-bot-avatar-request-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let core = BotClearHistoryCore(isBot: true, isContactRequest: true)
        let store = BotAvatarStore(cacheRoot: tempRoot)
        await store.scanDownloadedBotAvatars(accountId: 7, chatIds: [10], client: core)
        #expect(!core.requestedChatMedia)
        #expect(store.chatListAvatar(accountId: 7, chatId: 10) == nil)
    }

    @Test @MainActor func botAvatarStoreHydratesIdleLottieAndLegacyMeta() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("digues-bot-avatar-lottie-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let lottieFolder = tempRoot.appendingPathComponent("8/50-200-rev1", isDirectory: true)
        try FileManager.default.createDirectory(at: lottieFolder, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: lottieFolder.appendingPathComponent("poster.png"))
        try Data([0x1f, 0x8b]).write(to: lottieFolder.appendingPathComponent("idle.tgs"))
        let lottieMeta = PersistedBotAvatarMeta(
            rev: 1, presentation: .floating, idleVideoFile: nil, idleWebPFile: nil, idleLottieFile: "idle.tgs")
        try JSONEncoder().encode(lottieMeta).write(to: lottieFolder.appendingPathComponent("meta.json"))

        // Legacy meta.json without `idleLottieFile` must still decode and hydrate `idleWebPURL`.
        let legacyFolder = tempRoot.appendingPathComponent("8/51-201-rev2", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: legacyFolder.appendingPathComponent("poster.png"))
        try Data([0x52, 0x49, 0x46, 0x46]).write(to: legacyFolder.appendingPathComponent("idle.webp"))
        let legacyJSON = #"{"rev":2,"presentation":"circle","idleWebPFile":"idle.webp"}"#
        try Data(legacyJSON.utf8).write(to: legacyFolder.appendingPathComponent("meta.json"))

        let store = BotAvatarStore(cacheRoot: tempRoot)
        store.hydrateFromDisk(accountId: 8)

        let lottieCached = try #require(store.chatListAvatar(accountId: 8, chatId: 50))
        #expect(lottieCached.idleLottieURL?.lastPathComponent == "idle.tgs")
        #expect(lottieCached.idleWebPURL == nil)
        #expect(lottieCached.idleVideoURL == nil)

        let legacyCached = try #require(store.chatListAvatar(accountId: 8, chatId: 51))
        #expect(legacyCached.idleWebPURL?.lastPathComponent == "idle.webp")
        #expect(legacyCached.idleLottieURL == nil)
    }

    @Test @MainActor func botAvatarLoaderPersistsIdleLottieTGS() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("digues-bot-avatar-parse-lottie-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Minimal 1x1 PNG for poster.png
        let ctx = try #require(
            CGContext(
                data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let cgImage = try #require(ctx.makeImage())
        let pngData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))

        let manifestJSON = #"{"schema":1,"type":"bot-avatar","version":1}"#
        let avatarJSON =
            #"{"v":1,"rev":3,"poster":"poster.png","presentation":"floating","states":{"idle":{"file":"idle.tgs","loop":true}}}"#
        let zipData = StickerPackInstallTests.zip([
            .init(name: "native.json", data: Data(manifestJSON.utf8)),
            .init(name: "avatar.json", data: Data(avatarJSON.utf8)),
            .init(name: "poster.png", data: pngData as Data),
            .init(name: "idle.tgs", data: LottieStickerTests.redSquare),
        ])

        let avatar = try #require(
            await BotAvatarLoader.parseAsync(archiveData: zipData, keyPrefix: "test-lottie", cacheDirectory: tempDir))
        #expect(avatar.rev == 3)
        #expect(avatar.presentation == .floating)
        let idleLottieURL = try #require(avatar.idleLottieURL)
        #expect(idleLottieURL.lastPathComponent == "idle.tgs")
        #expect(FileManager.default.fileExists(atPath: idleLottieURL.path))
        let metaData = try Data(contentsOf: tempDir.appendingPathComponent("meta.json"))
        let meta = try JSONDecoder().decode(PersistedBotAvatarMeta.self, from: metaData)
        #expect(meta.idleLottieFile == "idle.tgs")
    }

    @Test func webpFrameDelaySupportsSixtyFPSFloor() {
        let sixtyProps: [CFString: Any] = [
            kCGImagePropertyWebPDictionary: [
                kCGImagePropertyWebPUnclampedDelayTime: 0.016
            ]
        ]
        let delay = BotAvatarLoader.frameDelay(from: sixtyProps)
        #expect(abs(delay - (1.0 / 60.0)) < 0.0001)

        let thirtyProps: [CFString: Any] = [
            kCGImagePropertyWebPDictionary: [
                kCGImagePropertyWebPDelayTime: 0.033
            ]
        ]
        #expect(abs(BotAvatarLoader.frameDelay(from: thirtyProps) - 0.033) < 0.0001)
    }

    @Test func webpPlaybackTimelineAccumulatesElapsedTimeWithoutDrift() {
        let timeline = WebPPlaybackTimeline(durations: [1.0 / 60.0, 1.0 / 60.0, 0.05])
        #expect(timeline.frameIndex(elapsed: 0.0, loop: true) == (0, false))
        #expect(timeline.frameIndex(elapsed: 0.02, loop: true) == (1, false))
        #expect(timeline.frameIndex(elapsed: 0.04, loop: true) == (2, false))
        // Wraps cleanly modulo totalDuration (~0.08333s) when looping.
        #expect(timeline.frameIndex(elapsed: timeline.totalDuration + 0.02, loop: true) == (1, false))
        // Non-looping finishes at last frame once elapsed >= totalDuration.
        #expect(timeline.frameIndex(elapsed: timeline.totalDuration, loop: false) == (2, true))
    }

    @Test @MainActor func presenceStoreEnforcesElapsedTTLOnReadAndSuspendAll() {
        final class TestClock: @unchecked Sendable {
            var now = Date(timeIntervalSince1970: 1_700_000_000)
        }
        let clock = TestClock()
        let suiteName = "digues.test.presenceTTL.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PresenceStore(
            livePresence: LivePresence(defaults: defaults), defaults: defaults, now: { clock.now },
            idleHysteresisMs: 0)
        let accountId = 9931
        let chatId = 44
        defer { store.forget(accountId: accountId) }

        store.apply(
            event: PresenceEvent(kind: .waitingForUser, actor: nil, label: "Needs approval", ttlMs: 5_000),
            accountId: accountId,
            chatId: chatId,
            sid: "11111111111111111111111111111111"
        )
        #expect(store.active(accountId: accountId, chatId: chatId)?.kind == .waitingForUser)

        clock.now = clock.now.addingTimeInterval(4.9)
        #expect(store.active(accountId: accountId, chatId: chatId)?.kind == .waitingForUser)

        // Advance past the 5s TTL before the scheduled expiry task runs: active() must return nil immediately.
        clock.now = clock.now.addingTimeInterval(0.2)
        #expect(store.active(accountId: accountId, chatId: chatId) == nil)

        // Calling suspendAll() prunes the expired bot session while leaving a fresh non-expired session intact.
        store.apply(
            event: PresenceEvent(kind: .thinking, actor: nil, label: "Thinking…", ttlMs: 10_000),
            accountId: accountId,
            chatId: chatId,
            sid: "22222222222222222222222222222222"
        )
        store.suspendAll()
        #expect(store.active(accountId: accountId, chatId: chatId)?.kind == .thinking)

        // Once the second session also elapses, suspendAll() prunes it cleanly.
        clock.now = clock.now.addingTimeInterval(11.0)
        store.suspendAll()
        #expect(store.active(accountId: accountId, chatId: chatId) == nil)
    }

    @Test @MainActor func presenceStoreDiscardsObsoleteBotSessionsOnAnchorRotation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("digues-bot-anchor-rotation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let anchorData = StickerPackInstallTests.zip([
            .init(name: "native.json", data: Data(#"{"schema":1,"type":"presence","version":1}"#.utf8)),
            .init(name: "index.html", data: Data("<html></html>".utf8)),
        ])
        let anchorURL = tempDir.appendingPathComponent("live.presence.xdc")
        try anchorData.write(to: anchorURL)

        let suiteName = "digues.test.botAnchorRotate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let accountId = 9932
        let chatId = 10
        let core = BotAnchorRotationCore(anchorPath: anchorURL.path)
        let events = EventDispatcher(client: core)
        let store = PresenceStore(
            livePresence: LivePresence(defaults: defaults), defaults: defaults, idleHysteresisMs: 0)
        store.attach(client: core, events: events)
        defer {
            store.forget(accountId: accountId)
            WebxdcNativeStore.shared.forget(accountId: accountId)
        }

        // Bind to initial anchor msgId = 2.
        store.syncBotChat(accountId: accountId, chatId: chatId, isBot: true, isGroup: false)
        await core.waitForAdvertisement(msgId: 2)

        let sid = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let waitingBody = Data(#"{"v":1,"t":"presence","kind":"waiting_for_user","label":"Approve?","ttlMs":15000}"#.utf8)
        let waitingFrame = try #require(WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: 5, body: waitingBody))
        store.handle(try Self.realtimeDataEvent(accountId: accountId, msgId: 2, data: waitingFrame))
        #expect(store.active(accountId: accountId, chatId: chatId)?.kind == .waitingForUser)

        // Rotate to newer anchor msgId = 3; obsolete waiting_for_user session must be discarded immediately.
        core.addAnchor(msgId: 3)
        store.syncBotChat(accountId: accountId, chatId: chatId, isBot: true, isGroup: false)
        await core.waitForAdvertisement(msgId: 3)
        #expect(core.leftAnchorIds.contains(2))
        #expect(store.active(accountId: accountId, chatId: chatId) == nil)

        // Late frame on obsolete anchor msgId = 2 must be ignored.
        let lateBody = Data(#"{"v":1,"t":"presence","kind":"thinking","ttlMs":10000}"#.utf8)
        let lateFrame = try #require(WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: 6, body: lateBody))
        store.handle(try Self.realtimeDataEvent(accountId: accountId, msgId: 2, data: lateFrame))
        #expect(store.active(accountId: accountId, chatId: chatId) == nil)

        // Fresh frame on new anchor msgId = 3 (even with seq 0 on the same sid) must be accepted.
        let freshBody = Data(#"{"v":1,"t":"presence","kind":"working","label":"Working…","ttlMs":10000}"#.utf8)
        let freshFrame = try #require(WebxdcRealtimeFrame.encodeControl(sidHex: sid, seq: 0, body: freshBody))
        store.handle(try Self.realtimeDataEvent(accountId: accountId, msgId: 3, data: freshFrame))
        #expect(store.active(accountId: accountId, chatId: chatId)?.kind == .working)
    }

    @Test @MainActor func playbackPoolPromotesWaitingPlayerWhenSlotReleases() {
        final class Token {}
        let t1 = Token()
        let t2 = Token()
        let t3 = Token()
        let t4 = Token()
        let id1 = ObjectIdentifier(t1)
        let id2 = ObjectIdentifier(t2)
        let id3 = ObjectIdentifier(t3)
        let id4 = ObjectIdentifier(t4)
        let pool = BotAvatarListPlaybackPool.shared
        defer {
            pool.release(id: id1)
            pool.release(id: id2)
            pool.release(id: id3)
            pool.release(id: id4)
        }

        #expect(pool.acquire(id: id1))
        #expect(pool.acquire(id: id2))
        #expect(pool.acquire(id: id3))

        var promoted = false
        #expect(
            !pool.acquire(id: id4) {
                promoted = true
                _ = pool.acquire(id: id4)
            })
        #expect(!promoted)

        pool.release(id: id1)
        #expect(promoted)
        #expect(pool.acquire(id: id4))
    }

    @Test @MainActor func floatingIdleAvatarDoesNotSetEllipticalShadowPath() {
        let view = BotAvatarListIdleUIView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        view.configure(posterImage: nil, videoURL: nil, idleWebPURL: nil, idleLottieURL: nil, floating: true)
        view.layer.shadowOpacity = 0.14
        view.layoutSubviews()
        #expect(view.layer.shadowPath == nil)
    }

    @Test @MainActor func playbackPoolBatchUpdatesSkipsWaiterInvalidatedMidSuspension() {
        final class Token {}
        let t1 = Token()
        let t2 = Token()
        let t3 = Token()
        let t4 = Token()
        let t5 = Token()
        let id1 = ObjectIdentifier(t1)
        let id2 = ObjectIdentifier(t2)
        let id3 = ObjectIdentifier(t3)
        let id4 = ObjectIdentifier(t4)
        let id5 = ObjectIdentifier(t5)
        let pool = BotAvatarListPlaybackPool()

        #expect(pool.acquire(id: id1))
        #expect(pool.acquire(id: id2))
        #expect(pool.acquire(id: id3))

        var outgoingEligible = true
        var promotedOutgoing = false
        var promotedIncoming = false
        #expect(
            !pool.acquire(
                id: id4,
                onAvailable: {
                    promotedOutgoing = true
                    _ = pool.acquire(id: id4)
                },
                isEligible: { outgoingEligible }
            ))
        #expect(
            !pool.acquire(
                id: id5,
                onAvailable: {
                    promotedIncoming = true
                    _ = pool.acquire(id: id5)
                },
                isEligible: { true }
            ))

        pool.performBatchUpdates {
            pool.release(id: id1)
            outgoingEligible = false
        }

        #expect(!promotedOutgoing)
        #expect(promotedIncoming)
    }

    @Test @MainActor func idleAvatarSuspensionPausesWithoutTeardownAndDisablesShadowWhileAnimated() async throws {
        try #require(BotAvatarPlaybackPolicy.allowsVideoPlayback)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("digues-idle-pause-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vp8lPayload = try #require(Data(base64Encoded: "L//BfwAHUMDK1Lz/AYFAsr/3DEX0P+M///nPf/7zn//8Hw=="))
        func appendLE24(_ value: Int, to data: inout Data) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
        }
        func appendLE32(_ value: UInt32, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        var body = Data("WEBP".utf8)
        body.append(contentsOf: "VP8X".utf8)
        appendLE32(10, to: &body)
        body.append(contentsOf: [0x12, 0x00, 0x00, 0x00])
        appendLE24(511, to: &body)
        appendLE24(511, to: &body)
        body.append(contentsOf: "ANIM".utf8)
        appendLE32(6, to: &body)
        body.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        var vp8lChunk = Data("VP8L".utf8)
        appendLE32(UInt32(vp8lPayload.count), to: &vp8lChunk)
        vp8lChunk.append(vp8lPayload)
        if vp8lPayload.count % 2 == 1 { vp8lChunk.append(0) }
        var anmfPayload = Data()
        appendLE24(0, to: &anmfPayload)
        appendLE24(0, to: &anmfPayload)
        appendLE24(511, to: &anmfPayload)
        appendLE24(511, to: &anmfPayload)
        appendLE24(50, to: &anmfPayload)
        anmfPayload.append(0x02)
        anmfPayload.append(vp8lChunk)
        for _ in 0..<2 {
            body.append(contentsOf: "ANMF".utf8)
            appendLE32(UInt32(anmfPayload.count), to: &body)
            body.append(anmfPayload)
            if anmfPayload.count % 2 == 1 { body.append(0) }
        }
        var riff = Data("RIFF".utf8)
        appendLE32(UInt32(body.count), to: &riff)
        riff.append(body)

        let webpURL = tempDir.appendingPathComponent("idle.webp")
        try riff.write(to: webpURL)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 120, height: 120)
        window.isHidden = false

        let view = BotAvatarListIdleUIView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        view.playbackPool = BotAvatarListPlaybackPool()
        view.preferredFloatingShadowOpacity = 0.14
        window.addSubview(view)
        defer {
            view.onWebPLoadCompletedForTesting = nil
            view.tearDownForEndDisplay()
            view.removeFromSuperview()
            window.isHidden = true
        }

        await withCheckedContinuation { continuation in
            var resumed = false
            view.onWebPLoadCompletedForTesting = {
                guard !resumed else { return }
                resumed = true
                view.onWebPLoadCompletedForTesting = nil
                continuation.resume()
            }
            view.configure(posterImage: nil, videoURL: nil, idleWebPURL: webpURL, idleLottieURL: nil, floating: true)
            // Dynamic shadow is suppressed as soon as animated media is configured, before decode finishes.
            #expect(view.layer.shadowOpacity == 0)
            #expect(view.layer.shadowPath == nil)
        }
        try #require(view.isWebPActiveForTesting)

        #expect(view.layer.shadowOpacity == 0)
        #expect(view.layer.shadowPath == nil)

        let tearDownsBeforeSuspend = view.tearDownCountForTesting
        view.isPlaybackSuspended = true
        #expect(view.tearDownCountForTesting == tearDownsBeforeSuspend)
        #expect(view.isWebPActiveForTesting)
        #expect(view.isWebPPausedForTesting)
        #expect(view.layer.shadowOpacity == 0)

        view.isPlaybackSuspended = false
        #expect(view.tearDownCountForTesting == tearDownsBeforeSuspend)
        #expect(view.isWebPActiveForTesting)
        #expect(!view.isWebPPausedForTesting)

        // End-display explicitly tears down the player.
        view.tearDownForEndDisplay()
        #expect(view.tearDownCountForTesting == tearDownsBeforeSuspend + 1)
        #expect(!view.isWebPActiveForTesting)
        #expect(view.layer.shadowPath == nil)

        // Clearing media and unsuspending atomically never restarts the old animated avatar.
        view.configure(
            posterImage: nil,
            videoURL: nil,
            idleWebPURL: nil,
            idleLottieURL: nil,
            floating: true,
            isPlaybackSuspended: false)
        #expect(!view.isPlaybackSuspended)
        #expect(!view.isWebPActiveForTesting)
        #expect(view.layer.shadowOpacity == 0.14)
    }

    @Test @MainActor func headerMediaViewCancelsPendingDwellOnABATransitionAndTracksLoopMode() async throws {
        let ctx = try #require(
            CGContext(
                data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let poster = try #require(ctx.makeImage())
        let frame = BotAvatar.AnimatedFrame(image: poster, duration: 0.1)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 120, height: 120)
        window.isHidden = false

        let view = BotAvatarHeaderMediaUIView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        view.minimumDwellDuration = .milliseconds(80)
        window.addSubview(view)
        defer {
            view.tearDown()
            view.removeFromSuperview()
            window.isHidden = true
        }

        let clipA = BotAvatar.StateClip(media: .frames([frame]), loop: true, cacheKey: "clip-a")
        let clipB = BotAvatar.StateClip(media: .frames([frame]), loop: true, cacheKey: "clip-b")
        let clipANonLoop = BotAvatar.StateClip(media: .frames([frame]), loop: false, cacheKey: "clip-a")

        view.configure(clip: clipA, posterImage: poster, shouldAnimate: true, floating: true) {}
        #expect(view.currentClipCacheKeyForTesting == "clip-a")
        #expect(view.currentClipLoopForTesting == true)
        #expect(!view.hasPendingDwellForTesting)

        // Rapid A -> B within minimumDwellDuration queues B.
        view.configure(clip: clipB, posterImage: poster, shouldAnimate: true, floating: true) {}
        #expect(view.currentClipCacheKeyForTesting == "clip-a")
        #expect(view.hasPendingDwellForTesting)

        // Returning B -> A before dwell expires must cancel the pending B transition.
        view.configure(clip: clipA, posterImage: poster, shouldAnimate: true, floating: true) {}
        #expect(view.currentClipCacheKeyForTesting == "clip-a")
        #expect(!view.hasPendingDwellForTesting)

        try await Task.sleep(for: .milliseconds(120))
        #expect(view.currentClipCacheKeyForTesting == "clip-a")

        // Same cacheKey with different loop mode must not be ignored as a no-op.
        view.configure(clip: clipANonLoop, posterImage: poster, shouldAnimate: true, floating: true) {}
        #expect(view.currentClipCacheKeyForTesting == "clip-a")
        #expect(view.currentClipLoopForTesting == false)
    }

    @Test func multiState32FrameWebPPackStaysUnder16MiBBudget() throws {
        let side = 512
        let ctx = try #require(
            CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let cgImage = try #require(ctx.makeImage())

        let posterData = NSMutableData()
        let posterDest = try #require(
            CGImageDestinationCreateWithData(posterData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(posterDest, cgImage, nil)
        #expect(CGImageDestinationFinalize(posterDest))

        // Minimal 512x512 solid-color lossless VP8L bitstream (34 bytes) wrapped into a 32-frame animated WebP.
        let vp8lPayload = try #require(Data(base64Encoded: "L//BfwAHUMDK1Lz/AYFAsr/3DEX0P+M///nPf/7zn//8Hw=="))
        func appendLE24(_ value: Int, to data: inout Data) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
        }
        func appendLE32(_ value: UInt32, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func makeAnimatedWebP(frameCount: Int) -> Data {
            var body = Data("WEBP".utf8)
            // VP8X: animation (0x02) + alpha (0x10), 512x512 canvas.
            body.append(contentsOf: "VP8X".utf8)
            appendLE32(10, to: &body)
            body.append(contentsOf: [0x12, 0x00, 0x00, 0x00])
            appendLE24(side - 1, to: &body)
            appendLE24(side - 1, to: &body)
            // ANIM: transparent background, infinite loop.
            body.append(contentsOf: "ANIM".utf8)
            appendLE32(6, to: &body)
            body.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00])

            var vp8lChunk = Data("VP8L".utf8)
            appendLE32(UInt32(vp8lPayload.count), to: &vp8lChunk)
            vp8lChunk.append(vp8lPayload)
            if vp8lPayload.count % 2 == 1 { vp8lChunk.append(0) }

            var anmfPayload = Data()
            appendLE24(0, to: &anmfPayload)
            appendLE24(0, to: &anmfPayload)
            appendLE24(side - 1, to: &anmfPayload)
            appendLE24(side - 1, to: &anmfPayload)
            appendLE24(50, to: &anmfPayload)
            anmfPayload.append(0x02)
            anmfPayload.append(vp8lChunk)

            for _ in 0..<frameCount {
                body.append(contentsOf: "ANMF".utf8)
                appendLE32(UInt32(anmfPayload.count), to: &body)
                body.append(anmfPayload)
                if anmfPayload.count % 2 == 1 { body.append(0) }
            }

            var riff = Data("RIFF".utf8)
            appendLE32(UInt32(body.count), to: &riff)
            riff.append(body)
            return riff
        }

        let idleWebP = makeAnimatedWebP(frameCount: BotAvatarManifest.maxStateFrames)
        let thinkingWebP = makeAnimatedWebP(frameCount: BotAvatarManifest.maxStateFrames)
        let manifestJSON = #"{"schema":1,"type":"bot-avatar","version":1}"#
        let avatarJSON =
            #"{"v":1,"rev":1,"poster":"poster.png","states":{"idle":{"file":"idle.webp","loop":true},"thinking":{"file":"thinking.webp","loop":true}}}"#

        let zipData = StickerPackInstallTests.zip([
            .init(name: "native.json", data: Data(manifestJSON.utf8)),
            .init(name: "avatar.json", data: Data(avatarJSON.utf8)),
            .init(name: "poster.png", data: posterData as Data),
            .init(name: "idle.webp", data: idleWebP),
            .init(name: "thinking.webp", data: thinkingWebP),
        ])

        let avatar = try #require(BotAvatarLoader.parse(archiveData: zipData, keyPrefix: "test-webp-budget"))
        #expect(avatar.estimatedDecodedBytes <= 16 * 1024 * 1024)
        if case .frames(let idleFrames) = avatar.states[.idle]?.media {
            #expect(idleFrames.count == BotAvatarManifest.maxStateFrames)
            #expect(idleFrames.allSatisfy { $0.image.width <= 224 && $0.image.height <= 224 })
        } else {
            Issue.record("Expected idle WebP frames")
        }
        if case .frames(let thinkingFrames) = avatar.states[.thinking]?.media {
            #expect(thinkingFrames.count == BotAvatarManifest.maxStateFrames)
        } else {
            Issue.record("Expected thinking WebP frames")
        }
    }

    private static func realtimeDataEvent(accountId: Int, msgId: Int, data: Data) throws -> CoreEvent {
        let bytes = data.map(String.init).joined(separator: ",")
        let json = """
            {"contextId":\(accountId),"event":{"kind":"WebxdcRealtimeData","msgId":\(msgId),"data":[\(bytes)]}}
            """
        return try JSONDecoder().decode(CoreEvent.self, from: Data(json.utf8))
    }
}

private final class BotAnchorRotationCore: CoreClient, @unchecked Sendable {
    let anchorPath: String
    private let lock = NSLock()
    private var mediaIds: [Int] = [2]
    private var advertisedIds: [Int] = []
    private var leftIds: [Int] = []
    private var waiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    var leftAnchorIds: [Int] { lock.withLock { leftIds } }

    init(anchorPath: String) {
        self.anchorPath = anchorPath
    }

    func addAnchor(msgId: Int) {
        lock.withLock { mediaIds.append(msgId) }
    }

    func waitForAdvertisement(msgId: Int) async {
        let already = lock.withLock { advertisedIds.contains(msgId) }
        if already { return }
        await withCheckedContinuation { cont in
            lock.withLock {
                if advertisedIds.contains(msgId) {
                    cont.resume()
                } else {
                    waiters[msgId, default: []].append(cont)
                }
            }
        }
    }

    func request<R: Decodable & Sendable>(
        _ method: String, _ params: [any Encodable & Sendable], as: R.Type
    ) async throws -> R {
        let json: String
        switch method {
        case "get_chat_contacts":
            json = "[1,5]"
        case "get_contact":
            let id = params[1] as? Int ?? 5
            json = """
                {"id":\(id),"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE",
                 "status":"","isBlocked":false,"isBot":\(id == 5),"lastSeen":0}
                """
        case "get_chat_media":
            let ids = lock.withLock { mediaIds }
            json = "[\(ids.map(String.init).joined(separator: ","))]"
        case "get_messages":
            let requested = params[1] as? [Int] ?? []
            let entries = requested.map { id in
                """
                "\(id)":{"kind":"message","id":\(id),"chatId":10,"fromId":5,"text":"","state":10,
                 "timestamp":\(id),"sortTimestamp":\(id),"receivedTimestamp":\(id),"downloadState":"Done",
                 "file":"\(anchorPath)","fileName":"live.presence.xdc",
                 "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
                 "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """
            }.joined(separator: ",")
            json = "{\(entries)}"
        case "send_webxdc_realtime_advertisement":
            if let msgId = params[1] as? Int {
                let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
                    advertisedIds.append(msgId)
                    return waiters.removeValue(forKey: msgId) ?? []
                }
                for cont in toResume { cont.resume() }
            }
            json = "null"
        case "leave_webxdc_realtime":
            if let msgId = params[1] as? Int {
                lock.withLock { leftIds.append(msgId) }
            }
            json = "null"
        default:
            json = "null"
        }
        return try JSONDecoder().decode(R.self, from: Data(json.utf8))
    }
}

private final class BotClearHistoryCore: CoreClient, @unchecked Sendable {
    let isBot: Bool
    let isContactRequest: Bool
    let omitMessageId: Int?
    let chatContacts: [Int]
    private(set) var deletedIds: [Int] = []
    private(set) var noticedChats: [Int] = []
    private(set) var requestedChatMedia = false

    init(isBot: Bool, isContactRequest: Bool = false, omitMessageId: Int? = nil, chatContacts: [Int] = [1, 5]) {
        self.isBot = isBot
        self.isContactRequest = isContactRequest
        self.omitMessageId = omitMessageId
        self.chatContacts = chatContacts
    }

    func request<R: Decodable & Sendable>(
        _ method: String, _ params: [any Encodable & Sendable], as: R.Type
    ) async throws -> R {
        let json: String
        switch method {
        case "get_basic_chat_info":
            json = """
                {"id":10,"name":"Minai","color":"#5A8DEE","chatType":"Single","isEncrypted":true,
                 "isContactRequest":\(isContactRequest),"isDeviceChat":false,"isSelfTalk":false,"isMuted":false,
                 "archived":false,"pinned":false,"canSend":true}
                """
        case "get_chat_contacts":
            json = "[\(chatContacts.map(String.init).joined(separator: ","))]"
        case "get_contact":
            let id = params[1] as? Int ?? 5
            json = """
                {"id":\(id),"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE",
                 "status":"","isBlocked":false,"isBot":\(id == 5 ? isBot : false),"lastSeen":0}
                """
        case "get_message_ids":
            json = "[1,2,3,4,5,6,7]"
        case "get_chat_media":
            requestedChatMedia = true
            let viewType = params[2] as? String
            json = viewType == "Webxdc" ? "[2,3,4,6,7]" : "[]"
        case "get_messages":
            let requested = params[1] as? [Int] ?? []
            let specs: [Int: String] = [
                1: """
                {"kind":"message","id":1,"chatId":10,"fromId":5,"text":"Hello","state":10,
                 "timestamp":1,"sortTimestamp":1,"receivedTimestamp":1,"downloadState":"Done",
                 "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
                 "viewType":"Text","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """,
                2: """
                {"kind":"message","id":2,"chatId":10,"fromId":5,"text":"","state":10,
                 "timestamp":2,"sortTimestamp":2,"receivedTimestamp":2,"downloadState":"Done",
                 "fileName":"live.presence.xdc",
                 "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
                 "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """,
                3: """
                {"kind":"message","id":3,"chatId":10,"fromId":5,"text":"","state":10,
                 "timestamp":3,"sortTimestamp":3,"receivedTimestamp":3,"downloadState":"Done",
                 "fileName":"mascot.avatar.xdc",
                 "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
                 "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """,
                4: """
                {"kind":"message","id":4,"chatId":10,"fromId":5,"text":"","state":10,
                 "timestamp":4,"sortTimestamp":4,"receivedTimestamp":4,"downloadState":"Done",
                 "fileName":"settings.config.xdc",
                 "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
                 "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """,
                5: """
                {"kind":"message","id":5,"chatId":10,"fromId":5,"text":" [Mini App – 247 KiB]","state":10,
                 "timestamp":5,"sortTimestamp":5,"receivedTimestamp":5,"downloadState":"Available",
                 "fileBytes":253000,"fileName":"Custom Mascot",
                 "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
                 "viewType":"Text","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """,
                6: """
                {"kind":"message","id":6,"chatId":10,"fromId":5,"text":"","state":10,
                 "timestamp":6,"sortTimestamp":6,"receivedTimestamp":6,"downloadState":"Done",
                 "fileName":"chess.xdc",
                 "sender":{"id":5,"displayName":"Minai","address":"minai@example.org","color":"#5A8DEE"},
                 "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """,
                7: """
                {"kind":"message","id":7,"chatId":10,"fromId":1,"text":"","state":26,
                 "timestamp":7,"sortTimestamp":7,"receivedTimestamp":7,"downloadState":"Done",
                 "fileName":"mascot.avatar.xdc",
                 "sender":{"id":1,"displayName":"Me","address":"me@example.org","color":"#5A8DEE"},
                 "viewType":"Webxdc","dimensionsWidth":0,"dimensionsHeight":0,"isInfo":false,"systemMessageType":"Unknown"}
                """,
            ]
            let entries = requested.compactMap { id -> String? in
                guard id != omitMessageId, let body = specs[id] else { return nil }
                return "\"\(id)\":\(body)"
            }.joined(separator: ",")
            json = "{\(entries)}"
        case "delete_messages":
            deletedIds = params[1] as? [Int] ?? []
            json = "null"
        case "marknoticed_chat":
            if let chatId = params[1] as? Int { noticedChats.append(chatId) }
            json = "null"
        case "get_chatlist_entries":
            json = "[]"
        case "get_chat_ephemeral_timer":
            json = "0"
        case "get_chat_description":
            json = "\"\""
        default:
            json = "null"
        }
        return try JSONDecoder().decode(R.self, from: Data(json.utf8))
    }
}
